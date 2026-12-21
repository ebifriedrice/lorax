//! Subscriptions and event dispatch.
//!
//! Loro invokes subscriber callbacks synchronously inside the NIF that commits or imports,
//! where no environment suitable for `enif_send` is at hand. The callbacks therefore only
//! convert the event into an owned Rust value and push it onto a global channel; a single
//! dispatcher thread drains the channel and sends the encoded messages to the subscribers.
//! Callbacks never take a lock, so they cannot deadlock with the NIF that triggered them.

use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use crossbeam_channel::{unbounded, Sender};
use loro::awareness::{EphemeralEventTrigger, EphemeralStoreEvent};
use loro::event::{Diff, DiffEvent, MapDelta};
use loro::{ContainerID, ContainerTrait, EventTriggerKind, Index};
use rustler::{Atom, Encoder, Env, LocalPid, OwnedEnv, ResourceArc, Term};

use crate::atoms;
use crate::binary::{str_to_term, to_term_bytes};
use crate::diff::encode_diff;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{
    CounterResource, DocResource, EphemeralResource, ListResource, MapResource,
    MovableListResource, SubscriptionResource, TextResource, TreeResource,
};
use crate::tree::tree_id_to_term;

rustler::atoms! {
    by,
    current_target,
    events,
    target,
    path,
    diff,
    local,
    import,
    checkout,
    timeout,
    added,
    updated,
    removed,
    lorax_event = "Elixir.Lorax.Event",
    lorax_event_msg = "lorax_event",
    lorax_local_update = "lorax_local_update",
    lorax_jsonpath = "lorax_jsonpath",
    lorax_ephemeral = "lorax_ephemeral",
    lorax_ephemeral_update = "lorax_ephemeral_update",
}

struct OwnedContainerDiff {
    target: String,
    path: Vec<Index>,
    diff: Diff<'static>,
}

struct OwnedEvent {
    by: EventTriggerKind,
    origin: String,
    current_target: Option<String>,
    events: Vec<OwnedContainerDiff>,
}

struct OwnedEphemeralEvent {
    by: EphemeralEventTrigger,
    added: Vec<String>,
    updated: Vec<String>,
    removed: Vec<String>,
}

enum Message {
    Event(LocalPid, u64, OwnedEvent),
    LocalUpdate(LocalPid, u64, Vec<u8>),
    JsonPath(LocalPid, u64),
    Ephemeral(LocalPid, u64, OwnedEphemeralEvent),
    EphemeralUpdate(LocalPid, u64, Vec<u8>),
}

static NEXT_ID: AtomicU64 = AtomicU64::new(1);
static DISPATCHER: OnceLock<Sender<Message>> = OnceLock::new();

fn dispatcher() -> &'static Sender<Message> {
    DISPATCHER.get_or_init(|| {
        let (tx, rx) = unbounded::<Message>();
        std::thread::Builder::new()
            .name("lorax-events".into())
            .spawn(move || {
                let mut env = OwnedEnv::new();
                while let Ok(message) = rx.recv() {
                    match message {
                        Message::Event(pid, id, event) => {
                            let _ = env.send_and_clear(&pid, |env| {
                                (lorax_event_msg(), id, encode_event(env, &event)).encode(env)
                            });
                        }
                        Message::LocalUpdate(pid, id, bytes) => {
                            let _ = env.send_and_clear(&pid, |env| {
                                (lorax_local_update(), id, to_term_bytes(env, bytes)).encode(env)
                            });
                        }
                        Message::JsonPath(pid, id) => {
                            let _ =
                                env.send_and_clear(&pid, |env| (lorax_jsonpath(), id).encode(env));
                        }
                        Message::Ephemeral(pid, id, event) => {
                            let _ = env.send_and_clear(&pid, |env| {
                                (lorax_ephemeral(), id, encode_ephemeral(env, &event)).encode(env)
                            });
                        }
                        Message::EphemeralUpdate(pid, id, bytes) => {
                            let _ = env.send_and_clear(&pid, |env| {
                                (lorax_ephemeral_update(), id, to_term_bytes(env, bytes))
                                    .encode(env)
                            });
                        }
                    }
                }
            })
            .expect("spawn lorax event dispatcher");
        tx
    })
}

fn own_diff(diff: &Diff<'_>) -> Diff<'static> {
    match diff {
        Diff::Text(items) => Diff::Text(items.clone()),
        Diff::List(items) => Diff::List(items.clone()),
        Diff::Map(delta) => Diff::Map(MapDelta {
            updated: delta
                .updated
                .iter()
                .map(|(k, v)| (Cow::Owned(k.to_string()), v.clone()))
                .collect(),
        }),
        Diff::Tree(tree) => Diff::Tree(Cow::Owned(tree.as_ref().clone())),
        Diff::Counter(value) => Diff::Counter(*value),
        _ => Diff::Unknown,
    }
}

fn own_event(event: &DiffEvent<'_>) -> OwnedEvent {
    OwnedEvent {
        by: event.triggered_by,
        origin: event.origin.to_string(),
        current_target: event.current_target.as_ref().map(|id| id.to_string()),
        events: event
            .events
            .iter()
            .map(|e| OwnedContainerDiff {
                target: e.target.to_string(),
                path: e.path.iter().map(|(_, index)| index.clone()).collect(),
                diff: own_diff(&e.diff),
            })
            .collect(),
    }
}

fn atom_map<'a>(env: Env<'a>, pairs: &[(Atom, Term<'a>)]) -> Term<'a> {
    let keys: Vec<Term<'a>> = pairs.iter().map(|(k, _)| k.to_term(env)).collect();
    let values: Vec<Term<'a>> = pairs.iter().map(|(_, v)| *v).collect();
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct atom keys")
}

fn index_term<'a>(env: Env<'a>, index: &Index) -> Term<'a> {
    match index {
        Index::Key(key) => str_to_term(env, key),
        Index::Seq(i) => i.encode(env),
        Index::Node(id) => tree_id_to_term(env, *id),
    }
}

fn encode_ephemeral<'a>(env: Env<'a>, event: &OwnedEphemeralEvent) -> Term<'a> {
    let by_atom = match event.by {
        EphemeralEventTrigger::Local => local(),
        EphemeralEventTrigger::Import => import(),
        EphemeralEventTrigger::Timeout => timeout(),
    };
    let keys = |list: &[String]| -> Term<'a> {
        let terms: Vec<Term<'a>> = list.iter().map(|k| str_to_term(env, k)).collect();
        terms.encode(env)
    };
    atom_map(
        env,
        &[
            (by(), by_atom.to_term(env)),
            (added(), keys(&event.added)),
            (updated(), keys(&event.updated)),
            (removed(), keys(&event.removed)),
        ],
    )
}

fn encode_event<'a>(env: Env<'a>, event: &OwnedEvent) -> Term<'a> {
    let by_atom = match event.by {
        EventTriggerKind::Local => local(),
        EventTriggerKind::Import => import(),
        EventTriggerKind::Checkout => checkout(),
    };
    let current = match &event.current_target {
        Some(id) => str_to_term(env, id),
        None => atoms::nil().to_term(env),
    };
    let items: Vec<Term<'a>> = event
        .events
        .iter()
        .map(|e| {
            let path_terms: Vec<Term<'a>> = e.path.iter().map(|i| index_term(env, i)).collect();
            atom_map(
                env,
                &[
                    (target(), str_to_term(env, &e.target)),
                    (path(), path_terms.encode(env)),
                    (diff(), encode_diff(env, &e.diff)),
                ],
            )
        })
        .collect();
    let keys = [
        atoms::struct_().to_term(env),
        by().to_term(env),
        atoms::origin().to_term(env),
        current_target().to_term(env),
        events().to_term(env),
    ];
    let values = [
        lorax_event().to_term(env),
        by_atom.to_term(env),
        str_to_term(env, &event.origin),
        current,
        items.encode(env),
    ];
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct event keys")
}

type Doc = ResourceArc<DocResource>;
type SubReply = LoraxResult<(ResourceArc<SubscriptionResource>, u64)>;

/// Subscriptions that are currently active. The registry owns a strong reference to each
/// subscription resource, so a subscription outlives every Elixir copy of its handle and
/// ends only through `events_unsubscribe` or the exit of the receiving process. Event
/// callbacks never touch the registry.
static REGISTRY: Mutex<Option<HashMap<u64, ResourceArc<SubscriptionResource>>>> = Mutex::new(None);

fn with_registry<R>(
    f: impl FnOnce(&mut HashMap<u64, ResourceArc<SubscriptionResource>>) -> R,
) -> R {
    let mut guard = REGISTRY.lock().unwrap_or_else(|e| e.into_inner());
    f(guard.get_or_insert_with(HashMap::new))
}

/// Detaches a subscription from Loro and forgets it. Idempotent. The registry lock is
/// released before the Loro subscription is dropped, because dropping takes Loro's own
/// locks.
pub fn release(sub: &SubscriptionResource) {
    let entry = with_registry(|r| r.remove(&sub.id));
    let taken = sub
        .subscription
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .take();
    drop(taken);
    drop(entry);
}

fn wrap(env: Env, sub: loro::Subscription, id: u64, pid: LocalPid) -> SubReply {
    let resource = ResourceArc::new(SubscriptionResource {
        id,
        subscription: Mutex::new(Some(sub)),
        monitor: Mutex::new(None),
    });
    with_registry(|r| r.insert(id, resource.clone()));
    match env.monitor(&resource, &pid) {
        Some(monitor) => {
            *resource.monitor.lock().unwrap_or_else(|e| e.into_inner()) = Some(monitor);
            Ok((resource, id))
        }
        None => {
            release(&resource);
            Err(LoraxError::invalid_argument(
                "cannot subscribe: the receiving process is not alive",
            ))
        }
    }
}

fn event_callback(pid: LocalPid, id: u64) -> loro::event::Subscriber {
    let tx = dispatcher().clone();
    Arc::new(move |event: DiffEvent<'_>| {
        let _ = tx.send(Message::Event(pid, id, own_event(&event)));
    })
}

#[rustler::nif]
fn events_subscribe_root(env: Env, doc: Doc, pid: LocalPid) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    wrap(env, doc.0.subscribe_root(event_callback(pid, id)), id, pid)
}

#[rustler::nif]
fn events_subscribe_container(env: Env, doc: Doc, container_id: &str, pid: LocalPid) -> SubReply {
    let cid = ContainerID::try_from(container_id)
        .map_err(|_| LoraxError::invalid_argument("invalid container id"))?;
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    wrap(env, doc.0.subscribe(&cid, event_callback(pid, id)), id, pid)
}

/// Subscribe through a container handle (the `ref` of any container struct), using the
/// document the container is attached to.
#[rustler::nif]
fn events_subscribe_handle(env: Env, handle: Term, pid: LocalPid) -> SubReply {
    macro_rules! try_kinds {
        ($($res:ty),*) => {$(
            if let Ok(c) = handle.decode::<ResourceArc<$res>>() {
                let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
                let sub = c.0.subscribe(event_callback(pid, id)).ok_or_else(|| {
                    LoraxError::new("detached", "cannot subscribe to a detached container")
                })?;
                return wrap(env, sub, id, pid);
            }
        )*};
    }
    try_kinds!(
        MapResource,
        ListResource,
        MovableListResource,
        TextResource,
        TreeResource,
        CounterResource
    );
    Err(LoraxError::invalid_argument("not a container handle"))
}

#[rustler::nif]
fn events_subscribe_local_update(env: Env, doc: Doc, pid: LocalPid) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let tx = dispatcher().clone();
    let sub = doc.0.subscribe_local_update(Box::new(move |bytes| {
        let _ = tx.send(Message::LocalUpdate(pid, id, bytes.clone()));
        true
    }));
    wrap(env, sub, id, pid)
}

#[rustler::nif]
fn events_subscribe_jsonpath(env: Env, doc: Doc, path: &str, pid: LocalPid) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let tx = dispatcher().clone();
    let sub = doc.0.subscribe_jsonpath(
        path,
        Arc::new(move || {
            let _ = tx.send(Message::JsonPath(pid, id));
        }),
    )?;
    wrap(env, sub, id, pid)
}

#[rustler::nif]
fn events_subscribe_ephemeral(
    env: Env,
    store: ResourceArc<EphemeralResource>,
    pid: LocalPid,
) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let tx = dispatcher().clone();
    let sub = store.0.subscribe(Box::new(move |e: &EphemeralStoreEvent| {
        let owned = OwnedEphemeralEvent {
            by: e.by,
            added: e.added.to_vec(),
            updated: e.updated.to_vec(),
            removed: e.removed.to_vec(),
        };
        tx.send(Message::Ephemeral(pid, id, owned)).is_ok()
    }));
    wrap(env, sub, id, pid)
}

#[rustler::nif]
fn events_subscribe_ephemeral_local_update(
    env: Env,
    store: ResourceArc<EphemeralResource>,
    pid: LocalPid,
) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let tx = dispatcher().clone();
    let sub = store.0.subscribe_local_updates(Box::new(move |bytes| {
        tx.send(Message::EphemeralUpdate(pid, id, bytes.clone()))
            .is_ok()
    }));
    wrap(env, sub, id, pid)
}

#[rustler::nif]
fn events_unsubscribe(env: Env, sub: ResourceArc<SubscriptionResource>) -> LoraxResult<Atom> {
    let monitor = sub.monitor.lock().unwrap_or_else(|e| e.into_inner()).take();
    if let Some(monitor) = monitor {
        env.demonitor(&sub, &monitor);
    }
    release(&sub);
    Ok(atoms::ok())
}

#[rustler::nif]
fn events_alive(sub: ResourceArc<SubscriptionResource>) -> bool {
    with_registry(|r| r.contains_key(&sub.id))
}
