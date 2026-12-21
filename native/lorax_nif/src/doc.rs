//! LoroDoc lifecycle NIFs.

use std::borrow::Cow;
use std::cmp::Ordering;

use loro::cursor::Cursor;
use loro::event::{Diff, DiffBatch, ListDiffItem, MapDelta};
use loro::{
    Container, ExportMode, IdSpan, ImportStatus, Index, LoroDoc, TextDelta, TreeDiff, TreeDiffItem,
    TreeExternalDiff, TreeID, TreeParentId, ValueOrContainer, VersionRange,
};
use rustler::types::list::ListIterator;
use rustler::types::map::MapIterator;
use rustler::{Atom, Binary, Encoder, Env, ResourceArc, Term, TermType};

use crate::atoms;
use crate::binary::{str_to_term, to_term_bytes};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{
    CounterResource, DocResource, ListResource, MapResource, MovableListResource, TextResource,
    TreeResource,
};
use crate::value::{
    container_to_term, decode_value, encode_value, encode_value_or_container, frontiers_to_term,
    term_to_frontiers, term_to_vv, vv_to_term,
};

type Doc = ResourceArc<DocResource>;

fn validate_root_name(name: &str) -> LoraxResult<()> {
    if name.is_empty() || name.contains('/') || name.contains('\0') {
        return Err(LoraxError::invalid_argument(
            "root container names must be non-empty and contain neither '/' nor NUL",
        ));
    }
    Ok(())
}

fn version_range_to_term<'a>(env: Env<'a>, range: &VersionRange) -> Term<'a> {
    let spans: Vec<Term<'a>> = range
        .iter()
        .map(|(peer, (start, end))| (*peer, *start, *end).encode(env))
        .collect();
    spans.encode(env)
}

fn import_status_to_term<'a>(env: Env<'a>, status: &ImportStatus) -> Term<'a> {
    let pending = match &status.pending {
        Some(range) => version_range_to_term(env, range),
        None => atoms::nil().to_term(env),
    };
    let keys = [atoms::success().to_term(env), atoms::pending().to_term(env)];
    let values = [version_range_to_term(env, &status.success), pending];
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct status keys")
}

#[rustler::nif]
fn doc_new(peer_id: Option<u64>) -> LoraxResult<Doc> {
    let doc = LoroDoc::new();
    if let Some(peer) = peer_id {
        doc.set_peer_id(peer)?;
    }
    Ok(ResourceArc::new(DocResource(doc)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_from_snapshot(bytes: Binary) -> LoraxResult<Doc> {
    let doc = LoroDoc::from_snapshot(bytes.as_slice())?;
    Ok(ResourceArc::new(DocResource(doc)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import<'a>(
    env: Env<'a>,
    doc: Doc,
    bytes: Binary,
    origin: Option<&str>,
) -> LoraxResult<Term<'a>> {
    let status = doc.0.import_with(bytes.as_slice(), origin.unwrap_or(""))?;
    Ok(import_status_to_term(env, &status))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import_batch<'a>(env: Env<'a>, doc: Doc, blobs: Vec<Binary>) -> LoraxResult<Term<'a>> {
    // LoroDoc::import_batch takes owned buffers, so this path copies once.
    let owned: Vec<Vec<u8>> = blobs.iter().map(|b| b.as_slice().to_vec()).collect();
    let status = doc.0.import_batch(&owned)?;
    Ok(import_status_to_term(env, &status))
}

fn term_to_export_mode(term: Term) -> LoraxResult<ExportMode<'static>> {
    let bad = || {
        LoraxError::invalid_argument(
            "export mode must be :snapshot, {:updates, vv}, {:shallow_snapshot, frontiers}, \
             {:state_only, frontiers | nil}, {:snapshot_at, frontiers} or \
             {:updates_in_range, [{peer, start, end}]}",
        )
    };
    if let Ok(atom) = term.decode::<Atom>() {
        return if atom == atoms::snapshot() {
            Ok(ExportMode::Snapshot)
        } else if atom == atoms::updates() {
            Ok(ExportMode::all_updates())
        } else if atom == atoms::state_only() {
            Ok(ExportMode::state_only(None))
        } else {
            Err(bad())
        };
    }
    let (tag, arg): (Atom, Term) = term.decode().map_err(|_| bad())?;
    if tag == atoms::updates() {
        Ok(ExportMode::updates_owned(term_to_vv(arg)?))
    } else if tag == atoms::shallow_snapshot() {
        Ok(ExportMode::shallow_snapshot_owned(term_to_frontiers(arg)?))
    } else if tag == atoms::state_only() {
        if arg == atoms::nil().to_term(arg.get_env()) {
            Ok(ExportMode::state_only(None))
        } else {
            Ok(ExportMode::StateOnly(Some(Cow::Owned(term_to_frontiers(
                arg,
            )?))))
        }
    } else if tag == atoms::snapshot_at() {
        Ok(ExportMode::SnapshotAt {
            version: Cow::Owned(term_to_frontiers(arg)?),
        })
    } else if tag == atoms::updates_in_range() {
        let spans: Vec<(u64, i32, i32)> = arg.decode().map_err(|_| bad())?;
        let spans: Vec<IdSpan> = spans
            .into_iter()
            .map(|(peer, start, end)| IdSpan::new(peer, start, end))
            .collect();
        Ok(ExportMode::updates_in_range(spans))
    } else {
        Err(bad())
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_export<'a>(env: Env<'a>, doc: Doc, mode: Term<'a>) -> LoraxResult<Term<'a>> {
    let mode = term_to_export_mode(mode)?;
    let bytes = doc.0.export(mode)?;
    Ok(to_term_bytes(env, bytes))
}

#[rustler::nif]
fn doc_commit(
    doc: Doc,
    message: Option<&str>,
    origin: Option<&str>,
    timestamp: Option<i64>,
) -> Atom {
    let mut options = loro::CommitOptions::new();
    if let Some(message) = message {
        options = options.commit_msg(message);
    }
    if let Some(origin) = origin {
        options = options.origin(origin);
    }
    if let Some(timestamp) = timestamp {
        options = options.timestamp(timestamp);
    }
    doc.0.commit_with(options);
    atoms::ok()
}

#[rustler::nif]
fn doc_peer_id(doc: Doc) -> u64 {
    doc.0.peer_id()
}

#[rustler::nif]
fn doc_set_peer_id(doc: Doc, peer_id: u64) -> LoraxResult<Atom> {
    doc.0.set_peer_id(peer_id)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_oplog_vv<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    vv_to_term(env, &doc.0.oplog_vv())
}

#[rustler::nif]
fn doc_state_vv<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    vv_to_term(env, &doc.0.state_vv())
}

#[rustler::nif]
fn doc_oplog_frontiers<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    frontiers_to_term(env, &doc.0.oplog_frontiers())
}

#[rustler::nif]
fn doc_state_frontiers<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    frontiers_to_term(env, &doc.0.state_frontiers())
}

#[rustler::nif]
fn doc_get_map<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(env, &Container::Map(doc.0.get_map(name))))
}

#[rustler::nif]
fn doc_get_list<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(
        env,
        &Container::List(doc.0.get_list(name)),
    ))
}

#[rustler::nif]
fn doc_get_movable_list<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(
        env,
        &Container::MovableList(doc.0.get_movable_list(name)),
    ))
}

#[rustler::nif]
fn doc_get_text<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(
        env,
        &Container::Text(doc.0.get_text(name)),
    ))
}

#[rustler::nif]
fn doc_get_tree<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(
        env,
        &Container::Tree(doc.0.get_tree(name)),
    ))
}

#[rustler::nif]
fn doc_get_counter<'a>(env: Env<'a>, doc: Doc, name: &str) -> LoraxResult<Term<'a>> {
    validate_root_name(name)?;
    Ok(container_to_term(
        env,
        &Container::Counter(doc.0.get_counter(name)),
    ))
}

#[rustler::nif]
fn doc_get_value<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    encode_value(env, &doc.0.get_value())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_get_deep_value<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    encode_value(env, &doc.0.get_deep_value())
}

// ---------------------------------------------------------------------------------------------
// Time travel, forking, diffs and queries.
// ---------------------------------------------------------------------------------------------

rustler::atoms! {
    lt,
    eq,
    gt,
    root,
    unexist,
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
    move_ = "move",
    container,
    diff,
    target,
    action,
    create,
    parent,
    index,
    position,
    old_parent,
    old_index,
    lamport,
    deps,
    len,
    pos,
    side,
    update,
}

fn id_to_term<'a>(env: Env<'a>, id: loro::ID) -> Term<'a> {
    (id.peer, id.counter).encode(env)
}

fn term_to_id(term: Term) -> LoraxResult<loro::ID> {
    let (peer, counter): (u64, i32) = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("an id must be a {peer, counter} tuple"))?;
    Ok(loro::ID::new(peer, counter))
}

fn map_from_pairs<'a>(env: Env<'a>, pairs: &[(Atom, Term<'a>)]) -> Term<'a> {
    let keys: Vec<Term<'a>> = pairs.iter().map(|(k, _)| k.to_term(env)).collect();
    let values: Vec<Term<'a>> = pairs.iter().map(|(_, v)| *v).collect();
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct keys")
}

fn nil_term(env: Env<'_>) -> Term<'_> {
    atoms::nil().to_term(env)
}

fn parse_container_id(id: &str) -> LoraxResult<loro::ContainerID> {
    loro::ContainerID::try_from(id)
        .map_err(|_| LoraxError::invalid_argument(format!("invalid container id: {id:?}")))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_checkout(doc: Doc, frontiers: Term) -> LoraxResult<Atom> {
    doc.0.checkout(&term_to_frontiers(frontiers)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_checkout_to_latest(doc: Doc) -> LoraxResult<Atom> {
    doc.0.try_checkout_to_latest()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_attach(doc: Doc) -> LoraxResult<Atom> {
    doc.0.try_attach()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_detach(doc: Doc) -> Atom {
    doc.0.detach();
    atoms::ok()
}

#[rustler::nif]
fn doc_is_detached(doc: Doc) -> bool {
    doc.0.is_detached()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_fork(doc: Doc) -> Doc {
    ResourceArc::new(DocResource(doc.0.fork()))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_fork_at(doc: Doc, frontiers: Term) -> LoraxResult<Doc> {
    let forked = doc.0.fork_at(&term_to_frontiers(frontiers)?)?;
    Ok(ResourceArc::new(DocResource(forked)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_revert_to(doc: Doc, frontiers: Term) -> LoraxResult<Atom> {
    doc.0.revert_to(&term_to_frontiers(frontiers)?)?;
    Ok(atoms::ok())
}

fn text_delta_to_term<'a>(env: Env<'a>, delta: &TextDelta) -> Term<'a> {
    match delta {
        TextDelta::Insert {
            insert: text,
            attributes: attrs,
        } => {
            let mut pairs = vec![(insert(), str_to_term(env, text))];
            if let Some(attrs) = attrs {
                pairs.push((attributes(), attrs_to_term(env, attrs)));
            }
            map_from_pairs(env, &pairs)
        }
        TextDelta::Retain {
            retain: n,
            attributes: attrs,
        } => {
            let mut pairs = vec![(retain(), n.encode(env))];
            if let Some(attrs) = attrs {
                pairs.push((attributes(), attrs_to_term(env, attrs)));
            }
            map_from_pairs(env, &pairs)
        }
        TextDelta::Delete { delete: n } => map_from_pairs(env, &[(delete(), n.encode(env))]),
    }
}

fn attrs_to_term<'a, S>(
    env: Env<'a>,
    attrs: &std::collections::HashMap<String, loro::LoroValue, S>,
) -> Term<'a> {
    let mut keys = Vec::with_capacity(attrs.len());
    let mut values = Vec::with_capacity(attrs.len());
    for (k, v) in attrs {
        keys.push(str_to_term(env, k));
        values.push(encode_value(env, v));
    }
    Term::map_from_term_arrays(env, &keys, &values).expect("unique attribute keys")
}

fn tree_parent_to_term<'a>(env: Env<'a>, parent: &TreeParentId) -> Term<'a> {
    match parent {
        TreeParentId::Node(id) => (id.peer, id.counter).encode(env),
        TreeParentId::Root => root().to_term(env),
        TreeParentId::Deleted => atoms::deleted().to_term(env),
        TreeParentId::Unexist => unexist().to_term(env),
    }
}

fn term_to_tree_parent(term: Term) -> LoraxResult<TreeParentId> {
    if let Ok(atom) = term.decode::<Atom>() {
        return if atom == root() {
            Ok(TreeParentId::Root)
        } else if atom == atoms::deleted() {
            Ok(TreeParentId::Deleted)
        } else if atom == unexist() {
            Ok(TreeParentId::Unexist)
        } else {
            Err(LoraxError::invalid_argument("invalid tree parent"))
        };
    }
    let (peer, counter): (u64, i32) = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("invalid tree parent"))?;
    Ok(TreeParentId::Node(TreeID::new(peer, counter)))
}

fn tree_item_to_term<'a>(env: Env<'a>, item: &TreeDiffItem) -> Term<'a> {
    let target_term = (item.target.peer, item.target.counter).encode(env);
    match &item.action {
        TreeExternalDiff::Create {
            parent: p,
            index: i,
            position: pos,
        } => map_from_pairs(
            env,
            &[
                (target(), target_term),
                (action(), create().to_term(env)),
                (parent(), tree_parent_to_term(env, p)),
                (index(), i.encode(env)),
                (position(), to_term_bytes(env, pos.as_bytes().to_vec())),
            ],
        ),
        TreeExternalDiff::Move {
            parent: p,
            index: i,
            position: pos,
            old_parent: op,
            old_index: oi,
        } => map_from_pairs(
            env,
            &[
                (target(), target_term),
                (action(), move_().to_term(env)),
                (parent(), tree_parent_to_term(env, p)),
                (index(), i.encode(env)),
                (position(), to_term_bytes(env, pos.as_bytes().to_vec())),
                (old_parent(), tree_parent_to_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
        TreeExternalDiff::Delete {
            old_parent: op,
            old_index: oi,
        } => map_from_pairs(
            env,
            &[
                (target(), target_term),
                (action(), delete().to_term(env)),
                (old_parent(), tree_parent_to_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
    }
}

fn diff_to_term<'a>(env: Env<'a>, diff: &Diff) -> Term<'a> {
    match diff {
        Diff::Text(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|d| text_delta_to_term(env, d)).collect();
            (text(), terms).encode(env)
        }
        Diff::List(items) => {
            let terms: Vec<Term<'a>> = items
                .iter()
                .map(|item| match item {
                    ListDiffItem::Insert {
                        insert: values,
                        is_move,
                    } => {
                        let values: Vec<Term<'a>> = values
                            .iter()
                            .map(|v| encode_value_or_container(env, v))
                            .collect();
                        map_from_pairs(
                            env,
                            &[
                                (insert(), values.encode(env)),
                                (move_(), is_move.encode(env)),
                            ],
                        )
                    }
                    ListDiffItem::Retain { retain: n } => {
                        map_from_pairs(env, &[(retain(), n.encode(env))])
                    }
                    ListDiffItem::Delete { delete: n } => {
                        map_from_pairs(env, &[(delete(), n.encode(env))])
                    }
                })
                .collect();
            (list(), terms).encode(env)
        }
        Diff::Map(delta) => {
            let mut keys = Vec::with_capacity(delta.updated.len());
            let mut values = Vec::with_capacity(delta.updated.len());
            for (key, value) in delta.updated.iter() {
                keys.push(str_to_term(env, key));
                values.push(match value {
                    Some(v) => encode_value_or_container(env, v),
                    None => atoms::deleted().to_term(env),
                });
            }
            let map_term = Term::map_from_term_arrays(env, &keys, &values).expect("unique keys");
            (map(), map_term).encode(env)
        }
        Diff::Tree(items) => {
            let terms: Vec<Term<'a>> = items
                .diff
                .iter()
                .map(|item| tree_item_to_term(env, item))
                .collect();
            (tree(), terms).encode(env)
        }
        Diff::Counter(value) => (counter(), *value).encode(env),
        Diff::Unknown => unknown().to_term(env),
    }
}

fn batch_to_term<'a>(env: Env<'a>, batch: &DiffBatch) -> Term<'a> {
    let entries: Vec<Term<'a>> = batch
        .iter()
        .map(|(id, d)| {
            map_from_pairs(
                env,
                &[
                    (container(), str_to_term(env, &id.to_string())),
                    (self::diff(), diff_to_term(env, d)),
                ],
            )
        })
        .collect();
    entries.encode(env)
}

/// Decode a container struct (as produced by [`container_to_term`]) back into a handle.
fn term_to_container(term: Term) -> Option<Container> {
    let env = term.get_env();
    let reference = term.map_get(atoms::ref_().to_term(env)).ok()?;
    if let Ok(r) = reference.decode::<ResourceArc<MapResource>>() {
        return Some(Container::Map(r.0.clone()));
    }
    if let Ok(r) = reference.decode::<ResourceArc<ListResource>>() {
        return Some(Container::List(r.0.clone()));
    }
    if let Ok(r) = reference.decode::<ResourceArc<MovableListResource>>() {
        return Some(Container::MovableList(r.0.clone()));
    }
    if let Ok(r) = reference.decode::<ResourceArc<TextResource>>() {
        return Some(Container::Text(r.0.clone()));
    }
    if let Ok(r) = reference.decode::<ResourceArc<TreeResource>>() {
        return Some(Container::Tree(r.0.clone()));
    }
    if let Ok(r) = reference.decode::<ResourceArc<CounterResource>>() {
        return Some(Container::Counter(r.0.clone()));
    }
    None
}

fn term_to_value_or_container(term: Term) -> LoraxResult<ValueOrContainer> {
    if term.get_type() == TermType::Map {
        return term_to_container(term)
            .map(ValueOrContainer::Container)
            .ok_or_else(|| LoraxError::invalid_argument("expected a container struct"));
    }
    Ok(ValueOrContainer::Value(decode_value(term)?))
}

fn expect_usize(term: Term, what: &str) -> LoraxResult<usize> {
    term.decode()
        .map_err(|_| LoraxError::invalid_argument(format!("{what} must be a non-negative integer")))
}

fn term_to_attrs(term: Term) -> LoraxResult<Vec<(String, loro::LoroValue)>> {
    let iter = MapIterator::new(term)
        .ok_or_else(|| LoraxError::invalid_argument("attributes must be a map"))?;
    let mut out = Vec::new();
    for (k, v) in iter {
        let key: String = k
            .decode()
            .map_err(|_| LoraxError::invalid_argument("attribute keys must be strings"))?;
        out.push((key, decode_value(v)?));
    }
    Ok(out)
}

fn term_to_text_delta(term: Term) -> LoraxResult<TextDelta> {
    let env = term.get_env();
    let attrs = match term.map_get(attributes().to_term(env)) {
        Ok(a) if a != nil_term(env) => Some(term_to_attrs(a)?.into_iter().collect()),
        _ => None,
    };
    if let Ok(v) = term.map_get(insert().to_term(env)) {
        let text: String = v
            .decode()
            .map_err(|_| LoraxError::invalid_argument("text insert must be a string"))?;
        Ok(TextDelta::Insert {
            insert: text,
            attributes: attrs,
        })
    } else if let Ok(v) = term.map_get(retain().to_term(env)) {
        Ok(TextDelta::Retain {
            retain: expect_usize(v, "retain")?,
            attributes: attrs,
        })
    } else if let Ok(v) = term.map_get(delete().to_term(env)) {
        Ok(TextDelta::Delete {
            delete: expect_usize(v, "delete")?,
        })
    } else {
        Err(LoraxError::invalid_argument(
            "text delta must have :insert, :retain or :delete",
        ))
    }
}

fn term_to_list_item(term: Term) -> LoraxResult<ListDiffItem> {
    let env = term.get_env();
    if let Ok(v) = term.map_get(insert().to_term(env)) {
        let iter: ListIterator = v
            .decode()
            .map_err(|_| LoraxError::invalid_argument("list insert must be a list"))?;
        let values = iter
            .map(term_to_value_or_container)
            .collect::<LoraxResult<Vec<_>>>()?;
        let is_move = term
            .map_get(move_().to_term(env))
            .ok()
            .and_then(|m| m.decode::<bool>().ok())
            .unwrap_or(false);
        Ok(ListDiffItem::Insert {
            insert: values,
            is_move,
        })
    } else if let Ok(v) = term.map_get(retain().to_term(env)) {
        Ok(ListDiffItem::Retain {
            retain: expect_usize(v, "retain")?,
        })
    } else if let Ok(v) = term.map_get(delete().to_term(env)) {
        Ok(ListDiffItem::Delete {
            delete: expect_usize(v, "delete")?,
        })
    } else {
        Err(LoraxError::invalid_argument(
            "list delta must have :insert, :retain or :delete",
        ))
    }
}

fn term_to_tree_item(term: Term) -> LoraxResult<TreeDiffItem> {
    let env = term.get_env();
    let field = |name: Atom| -> LoraxResult<Term> {
        term.map_get(name.to_term(env))
            .map_err(|_| LoraxError::invalid_argument("incomplete tree diff item"))
    };
    let target_id = term_to_id(field(target())?)?;
    let target_id = TreeID::new(target_id.peer, target_id.counter);
    let act: Atom = field(action())?.decode()?;
    let fi = || -> LoraxResult<loro::FractionalIndex> {
        let bin: Binary = field(position())?.decode()?;
        Ok(loro::FractionalIndex::from_bytes(bin.as_slice().to_vec()))
    };
    let action_value = if act == create() {
        TreeExternalDiff::Create {
            parent: term_to_tree_parent(field(parent())?)?,
            index: expect_usize(field(index())?, "index")?,
            position: fi()?,
        }
    } else if act == move_() {
        TreeExternalDiff::Move {
            parent: term_to_tree_parent(field(parent())?)?,
            index: expect_usize(field(index())?, "index")?,
            position: fi()?,
            old_parent: term_to_tree_parent(field(old_parent())?)?,
            old_index: expect_usize(field(old_index())?, "old_index")?,
        }
    } else if act == delete() {
        TreeExternalDiff::Delete {
            old_parent: term_to_tree_parent(field(old_parent())?)?,
            old_index: expect_usize(field(old_index())?, "old_index")?,
        }
    } else {
        return Err(LoraxError::invalid_argument("unknown tree diff action"));
    };
    Ok(TreeDiffItem {
        target: target_id,
        action: action_value,
    })
}

fn term_to_diff(term: Term) -> LoraxResult<Diff<'static>> {
    let bad = || LoraxError::invalid_argument("invalid diff: expected {kind, payload}");
    if term.decode::<Atom>().ok() == Some(unknown()) {
        return Ok(Diff::Unknown);
    }
    let (kind, payload): (Atom, Term) = term.decode().map_err(|_| bad())?;
    let items = || -> LoraxResult<Vec<Term>> {
        let iter: ListIterator = payload.decode().map_err(|_| bad())?;
        Ok(iter.collect())
    };
    if kind == text() {
        Ok(Diff::Text(
            items()?
                .into_iter()
                .map(term_to_text_delta)
                .collect::<LoraxResult<_>>()?,
        ))
    } else if kind == list() {
        Ok(Diff::List(
            items()?
                .into_iter()
                .map(term_to_list_item)
                .collect::<LoraxResult<_>>()?,
        ))
    } else if kind == map() {
        let iter = MapIterator::new(payload).ok_or_else(bad)?;
        let mut updated = Vec::new();
        for (k, v) in iter {
            let key: String = k
                .decode()
                .map_err(|_| LoraxError::invalid_argument("map diff keys must be strings"))?;
            let value = if v.decode::<Atom>().ok() == Some(atoms::deleted()) {
                None
            } else {
                Some(term_to_value_or_container(v)?)
            };
            updated.push((Cow::Owned(key), value));
        }
        Ok(Diff::Map(MapDelta {
            updated: updated.into_iter().collect(),
        }))
    } else if kind == tree() {
        let diff = items()?
            .into_iter()
            .map(term_to_tree_item)
            .collect::<LoraxResult<Vec<_>>>()?;
        Ok(Diff::Tree(Cow::Owned(TreeDiff { diff })))
    } else if kind == counter() {
        Ok(Diff::Counter(payload.decode::<f64>().map_err(|_| bad())?))
    } else {
        Err(bad())
    }
}

fn term_to_batch(term: Term) -> LoraxResult<DiffBatch> {
    let env = term.get_env();
    let iter: ListIterator = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("a diff must be a list of %{container, diff}"))?;
    let mut batch = DiffBatch::default();
    for entry in iter {
        let missing = || LoraxError::invalid_argument("diff entry needs :container and :diff");
        let id: &str = entry
            .map_get(container().to_term(env))
            .map_err(|_| missing())?
            .decode()?;
        let d = entry
            .map_get(self::diff().to_term(env))
            .map_err(|_| missing())?;
        batch
            .push(parse_container_id(id)?, term_to_diff(d)?)
            .map_err(|_| LoraxError::invalid_argument("duplicate container in diff"))?;
    }
    batch.set_full_state(true);
    Ok(batch)
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_diff<'a>(env: Env<'a>, doc: Doc, from: Term<'a>, to: Term<'a>) -> LoraxResult<Term<'a>> {
    let batch = doc
        .0
        .diff(&term_to_frontiers(from)?, &term_to_frontiers(to)?)?;
    Ok(batch_to_term(env, &batch))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_apply_diff(doc: Doc, batch: Term) -> LoraxResult<Atom> {
    doc.0.apply_diff(term_to_batch(batch)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_get_container<'a>(env: Env<'a>, doc: Doc, id: &str) -> LoraxResult<Term<'a>> {
    Ok(match doc.0.get_container(parse_container_id(id)?) {
        Some(c) => container_to_term(env, &c),
        None => nil_term(env),
    })
}

fn term_to_path(term: Term) -> LoraxResult<Vec<Index>> {
    let bad = || {
        LoraxError::invalid_argument(
            "path elements must be strings, non-negative integers or {peer, counter} tree ids",
        )
    };
    let iter: ListIterator = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("a path must be a list"))?;
    iter.map(|el| match el.get_type() {
        TermType::Binary => Ok(Index::Key(el.decode::<&str>()?.into())),
        TermType::Integer => Ok(Index::Seq(el.decode().map_err(|_| bad())?)),
        TermType::Tuple => {
            let id = term_to_id(el)?;
            Ok(Index::Node(TreeID::new(id.peer, id.counter)))
        }
        _ => Err(bad()),
    })
    .collect()
}

#[rustler::nif]
fn doc_get_by_path<'a>(env: Env<'a>, doc: Doc, path: Term<'a>) -> LoraxResult<Term<'a>> {
    let path = term_to_path(path)?;
    Ok(match doc.0.get_by_path(&path) {
        Some(v) => encode_value_or_container(env, &v),
        None => nil_term(env),
    })
}

#[rustler::nif]
fn doc_get_by_str_path<'a>(env: Env<'a>, doc: Doc, path: &str) -> Term<'a> {
    match doc.0.get_by_str_path(path) {
        Some(v) => encode_value_or_container(env, &v),
        None => nil_term(env),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_jsonpath<'a>(env: Env<'a>, doc: Doc, path: &str) -> LoraxResult<Term<'a>> {
    let found = doc
        .0
        .jsonpath(path)
        .map_err(|e| LoraxError::invalid_argument(e.to_string()))?;
    let terms: Vec<Term<'a>> = found
        .iter()
        .map(|v| encode_value_or_container(env, v))
        .collect();
    Ok(terms.encode(env))
}

#[rustler::nif]
fn doc_get_change<'a>(env: Env<'a>, doc: Doc, id: Term<'a>) -> LoraxResult<Term<'a>> {
    let id = term_to_id(id)?;
    Ok(match doc.0.get_change(id) {
        Some(meta) => {
            let message = match &meta.message {
                Some(m) => str_to_term(env, m),
                None => nil_term(env),
            };
            map_from_pairs(
                env,
                &[
                    (atoms::id(), id_to_term(env, meta.id)),
                    (lamport(), meta.lamport.encode(env)),
                    (atoms::timestamp(), meta.timestamp.encode(env)),
                    (atoms::message_opt(), message),
                    (deps(), frontiers_to_term(env, &meta.deps)),
                    (len(), meta.len.encode(env)),
                ],
            )
        }
        None => nil_term(env),
    })
}

#[rustler::nif]
fn doc_len_ops(doc: Doc) -> usize {
    doc.0.len_ops()
}

#[rustler::nif]
fn doc_len_changes(doc: Doc) -> usize {
    doc.0.len_changes()
}

#[rustler::nif]
fn doc_is_shallow(doc: Doc) -> bool {
    doc.0.is_shallow()
}

#[rustler::nif]
fn doc_shallow_since_vv<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    vv_to_term(env, &doc.0.shallow_since_vv().to_vv())
}

#[rustler::nif]
fn doc_shallow_since_frontiers<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    frontiers_to_term(env, &doc.0.shallow_since_frontiers())
}

#[rustler::nif]
fn doc_set_record_timestamp(doc: Doc, record: bool) -> Atom {
    doc.0.set_record_timestamp(record);
    atoms::ok()
}

#[rustler::nif]
fn doc_set_change_merge_interval(doc: Doc, interval: i64) -> Atom {
    doc.0.set_change_merge_interval(interval);
    atoms::ok()
}

#[rustler::nif]
fn doc_set_next_commit_message(doc: Doc, message: &str) -> Atom {
    doc.0.set_next_commit_message(message);
    atoms::ok()
}

#[rustler::nif]
fn doc_set_next_commit_origin(doc: Doc, origin: &str) -> Atom {
    doc.0.set_next_commit_origin(origin);
    atoms::ok()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_export_json_updates<'a>(
    env: Env<'a>,
    doc: Doc,
    start: Term<'a>,
    end: Term<'a>,
) -> LoraxResult<Term<'a>> {
    let schema = doc
        .0
        .export_json_updates(&term_to_vv(start)?, &term_to_vv(end)?)?;
    let json = serde_json::to_string(&schema)
        .map_err(|e| LoraxError::new("encode", format!("cannot serialise JSON updates: {e}")))?;
    Ok(to_term_bytes(env, json))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import_json_updates<'a>(env: Env<'a>, doc: Doc, json: &str) -> LoraxResult<Term<'a>> {
    let status = doc.0.import_json_updates(json)?;
    Ok(import_status_to_term(env, &status))
}

#[rustler::nif]
fn doc_frontiers_to_vv<'a>(env: Env<'a>, doc: Doc, frontiers: Term<'a>) -> LoraxResult<Term<'a>> {
    Ok(
        match doc.0.frontiers_to_vv(&term_to_frontiers(frontiers)?) {
            Some(vv) => vv_to_term(env, &vv),
            None => nil_term(env),
        },
    )
}

#[rustler::nif]
fn doc_vv_to_frontiers<'a>(env: Env<'a>, doc: Doc, vv: Term<'a>) -> LoraxResult<Term<'a>> {
    Ok(frontiers_to_term(
        env,
        &doc.0.vv_to_frontiers(&term_to_vv(vv)?),
    ))
}

#[rustler::nif]
fn doc_cmp_with_frontiers(doc: Doc, frontiers: Term) -> LoraxResult<Atom> {
    Ok(
        match doc.0.cmp_with_frontiers(&term_to_frontiers(frontiers)?) {
            Ordering::Less => lt(),
            Ordering::Equal => eq(),
            Ordering::Greater => gt(),
        },
    )
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_compact_change_store(doc: Doc) -> Atom {
    doc.0.compact_change_store();
    atoms::ok()
}

#[rustler::nif]
fn doc_cursor_pos<'a>(env: Env<'a>, doc: Doc, bytes: Binary) -> LoraxResult<Term<'a>> {
    let cursor = Cursor::decode(bytes.as_slice())
        .map_err(|e| LoraxError::new("decode", format!("invalid cursor encoding: {e}")))?;
    let result = doc
        .0
        .get_cursor_pos(&cursor)
        .map_err(|e| LoraxError::not_found(e.to_string()))?;
    let update = match result.update {
        Some(c) => to_term_bytes(env, c.encode()),
        None => nil_term(env),
    };
    Ok((
        result.current.pos,
        crate::cursor::side_to_atom(result.current.side),
        update,
    )
        .encode(env))
}
