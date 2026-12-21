//! Subscriptions and event dispatch.
//!
//! Loro invokes subscriber callbacks synchronously inside the NIF that commits or imports,
//! where no environment suitable for `enif_send` is at hand. The callbacks therefore only
//! convert the event into an owned Rust value and push it onto a global channel; a single
//! dispatcher thread drains the channel and sends the encoded messages to the subscribers.
//! Callbacks never take a lock, so they cannot deadlock with the NIF that triggered them.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use crossbeam_channel::{unbounded, Sender};
use loro::event::{Diff, DiffEvent, ListDiffItem};
use loro::{
    ContainerID, ContainerTrait, EventTriggerKind, Index, LoroValue, TextDelta, TreeDiff,
    TreeExternalDiff, TreeID, TreeParentId, ValueOrContainer,
};
use rustler::{Atom, Encoder, Env, LocalPid, OwnedEnv, ResourceArc, Term};

use crate::atoms;
use crate::binary::{str_to_term, to_term_bytes};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{
    CounterResource, DocResource, ListResource, MapResource, MovableListResource,
    SubscriptionResource, TextResource, TreeResource,
};
use crate::value::{encode_value, encode_value_or_container};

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
    text,
    list,
    map,
    tree,
    counter,
    unknown,
    insert,
    retain,
    delete,
    attributes,
    action,
    create,
    move_ = "move",
    parent,
    index,
    old_parent,
    old_index,
    lorax_event = "Elixir.Lorax.Event",
    lorax_event_msg = "lorax_event",
    lorax_local_update = "lorax_local_update",
}

enum OwnedDiff {
    Text(Vec<TextDelta>),
    List(Vec<ListDiffItem>),
    Map(Vec<(String, Option<ValueOrContainer>)>),
    Tree(TreeDiff),
    Counter(f64),
    Unknown,
}

struct OwnedContainerDiff {
    target: String,
    path: Vec<Index>,
    diff: OwnedDiff,
}

struct OwnedEvent {
    by: EventTriggerKind,
    origin: String,
    current_target: Option<String>,
    events: Vec<OwnedContainerDiff>,
}

enum Message {
    Event(LocalPid, u64, OwnedEvent),
    LocalUpdate(LocalPid, u64, Vec<u8>),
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
                    }
                }
            })
            .expect("spawn lorax event dispatcher");
        tx
    })
}

fn own_diff(diff: &Diff<'_>) -> OwnedDiff {
    match diff {
        Diff::Text(items) => OwnedDiff::Text(items.clone()),
        Diff::List(items) => OwnedDiff::List(items.clone()),
        Diff::Map(delta) => OwnedDiff::Map(
            delta
                .updated
                .iter()
                .map(|(k, v)| (k.to_string(), v.clone()))
                .collect(),
        ),
        Diff::Tree(tree) => OwnedDiff::Tree(tree.as_ref().clone()),
        Diff::Counter(value) => OwnedDiff::Counter(*value),
        _ => OwnedDiff::Unknown,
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

fn tree_id_term<'a>(env: Env<'a>, id: &TreeID) -> Term<'a> {
    (id.peer, id.counter).encode(env)
}

fn parent_term<'a>(env: Env<'a>, parent: &TreeParentId) -> Term<'a> {
    match parent {
        TreeParentId::Node(id) => tree_id_term(env, id),
        TreeParentId::Deleted => atoms::deleted().to_term(env),
        TreeParentId::Root | TreeParentId::Unexist => atoms::nil().to_term(env),
    }
}

fn index_term<'a>(env: Env<'a>, index: &Index) -> Term<'a> {
    match index {
        Index::Key(key) => str_to_term(env, key),
        Index::Seq(i) => i.encode(env),
        Index::Node(id) => tree_id_term(env, id),
    }
}

fn attributes_term<'a>(
    env: Env<'a>,
    attrs: &std::collections::HashMap<String, LoroValue, impl std::hash::BuildHasher>,
) -> Term<'a> {
    let keys: Vec<Term<'a>> = attrs.keys().map(|k| str_to_term(env, k)).collect();
    let values: Vec<Term<'a>> = attrs.values().map(|v| encode_value(env, v)).collect();
    Term::map_from_term_arrays(env, &keys, &values).expect("unique attribute keys")
}

fn text_delta_term<'a>(env: Env<'a>, item: &TextDelta) -> Term<'a> {
    match item {
        TextDelta::Insert {
            insert: s,
            attributes: attrs,
        } => {
            let mut pairs = vec![(insert(), str_to_term(env, s))];
            if let Some(attrs) = attrs {
                pairs.push((attributes(), attributes_term(env, attrs)));
            }
            atom_map(env, &pairs)
        }
        TextDelta::Retain {
            retain: n,
            attributes: attrs,
        } => {
            let mut pairs = vec![(retain(), n.encode(env))];
            if let Some(attrs) = attrs {
                pairs.push((attributes(), attributes_term(env, attrs)));
            }
            atom_map(env, &pairs)
        }
        TextDelta::Delete { delete: n } => atom_map(env, &[(delete(), n.encode(env))]),
    }
}

fn list_item_term<'a>(env: Env<'a>, item: &ListDiffItem) -> Term<'a> {
    match item {
        ListDiffItem::Insert { insert: values, .. } => {
            let terms: Vec<Term<'a>> = values
                .iter()
                .map(|v| encode_value_or_container(env, v))
                .collect();
            atom_map(env, &[(insert(), terms.encode(env))])
        }
        ListDiffItem::Retain { retain: n } => atom_map(env, &[(retain(), n.encode(env))]),
        ListDiffItem::Delete { delete: n } => atom_map(env, &[(delete(), n.encode(env))]),
    }
}

fn tree_item_term<'a>(env: Env<'a>, item: &loro::TreeDiffItem) -> Term<'a> {
    let tgt = (target(), tree_id_term(env, &item.target));
    match &item.action {
        TreeExternalDiff::Create {
            parent: p,
            index: i,
            ..
        } => atom_map(
            env,
            &[
                (action(), create().to_term(env)),
                tgt,
                (parent(), parent_term(env, p)),
                (index(), i.encode(env)),
            ],
        ),
        TreeExternalDiff::Move {
            parent: p,
            index: i,
            old_parent: op,
            old_index: oi,
            ..
        } => atom_map(
            env,
            &[
                (action(), move_().to_term(env)),
                tgt,
                (parent(), parent_term(env, p)),
                (index(), i.encode(env)),
                (old_parent(), parent_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
        TreeExternalDiff::Delete {
            old_parent: op,
            old_index: oi,
        } => atom_map(
            env,
            &[
                (action(), delete().to_term(env)),
                tgt,
                (old_parent(), parent_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
    }
}

fn encode_diff<'a>(env: Env<'a>, d: &OwnedDiff) -> Term<'a> {
    match d {
        OwnedDiff::Text(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|i| text_delta_term(env, i)).collect();
            (text(), terms).encode(env)
        }
        OwnedDiff::List(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|i| list_item_term(env, i)).collect();
            (list(), terms).encode(env)
        }
        OwnedDiff::Map(entries) => {
            let keys: Vec<Term<'a>> = entries.iter().map(|(k, _)| str_to_term(env, k)).collect();
            let values: Vec<Term<'a>> = entries
                .iter()
                .map(|(_, v)| match v {
                    Some(v) => encode_value_or_container(env, v),
                    None => atoms::deleted().to_term(env),
                })
                .collect();
            let m = Term::map_from_term_arrays(env, &keys, &values).expect("unique map keys");
            (map(), m).encode(env)
        }
        OwnedDiff::Tree(t) => {
            let terms: Vec<Term<'a>> = t.diff.iter().map(|i| tree_item_term(env, i)).collect();
            (tree(), terms).encode(env)
        }
        OwnedDiff::Counter(v) => (counter(), *v).encode(env),
        OwnedDiff::Unknown => (unknown(), atoms::nil()).encode(env),
    }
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

fn wrap(sub: loro::Subscription, id: u64) -> SubReply {
    Ok((
        ResourceArc::new(SubscriptionResource(Mutex::new(Some(sub)))),
        id,
    ))
}

fn event_callback(pid: LocalPid, id: u64) -> loro::event::Subscriber {
    let tx = dispatcher().clone();
    Arc::new(move |event: DiffEvent<'_>| {
        let _ = tx.send(Message::Event(pid, id, own_event(&event)));
    })
}

#[rustler::nif]
fn events_subscribe_root(doc: Doc, pid: LocalPid) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    wrap(doc.0.subscribe_root(event_callback(pid, id)), id)
}

#[rustler::nif]
fn events_subscribe_container(doc: Doc, container_id: &str, pid: LocalPid) -> SubReply {
    let cid = ContainerID::try_from(container_id)
        .map_err(|_| LoraxError::invalid_argument("invalid container id"))?;
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    wrap(doc.0.subscribe(&cid, event_callback(pid, id)), id)
}

/// Subscribe through a container handle (the `ref` of any container struct), using the
/// document the container is attached to.
#[rustler::nif]
fn events_subscribe_handle(handle: Term, pid: LocalPid) -> SubReply {
    macro_rules! try_kinds {
        ($($res:ty),*) => {$(
            if let Ok(c) = handle.decode::<ResourceArc<$res>>() {
                let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
                let sub = c.0.subscribe(event_callback(pid, id)).ok_or_else(|| {
                    LoraxError::new("detached", "cannot subscribe to a detached container")
                })?;
                return wrap(sub, id);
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
fn events_subscribe_local_update(doc: Doc, pid: LocalPid) -> SubReply {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let tx = dispatcher().clone();
    let sub = doc.0.subscribe_local_update(Box::new(move |bytes| {
        let _ = tx.send(Message::LocalUpdate(pid, id, bytes.clone()));
        true
    }));
    wrap(sub, id)
}

#[rustler::nif]
fn events_unsubscribe(sub: ResourceArc<SubscriptionResource>) -> LoraxResult<Atom> {
    let taken = sub.0.lock().unwrap_or_else(|e| e.into_inner()).take();
    drop(taken);
    Ok(atoms::ok())
}
