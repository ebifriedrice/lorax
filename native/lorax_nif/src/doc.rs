//! LoroDoc lifecycle NIFs.

use std::borrow::Cow;
use std::cmp::Ordering;

use loro::cursor::Cursor;
use loro::event::DiffBatch;
use loro::{Container, ExportMode, IdSpan, ImportStatus, Index, LoroDoc, TreeID, VersionRange};
use rustler::types::list::ListIterator;
use rustler::{Atom, Binary, Encoder, Env, ResourceArc, Term, TermType};

use crate::atoms;
use crate::binary::{str_to_term, to_term_bytes};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::DocResource;
use crate::sched::io_if_spilling;
use crate::value::{
    container_to_term, encode_value, encode_value_or_container, frontiers_to_term,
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
    Ok(ResourceArc::new(DocResource::new(doc)))
}

/// Restore a document from a snapshot. With a budget, the budget is armed on the empty
/// document first and the snapshot is imported under it, so the import limits and the spilling
/// apply to the restore itself instead of only to what follows.
#[rustler::nif(schedule = "DirtyIo")]
fn doc_from_snapshot(bytes: Binary, budget: Term) -> LoraxResult<Doc> {
    if budget.get_type() == TermType::List {
        let doc = LoroDoc::new();
        doc.try_set_memory_budget(crate::memory::term_to_budget(budget)?)?;
        doc.import(bytes.as_slice())?;
        return Ok(ResourceArc::new(DocResource::new(doc)));
    }
    let doc = LoroDoc::from_snapshot(bytes.as_slice())?;
    Ok(ResourceArc::new(DocResource::new(doc)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import<'a>(
    env: Env<'a>,
    doc: Doc,
    bytes: Binary,
    origin: Option<&str>,
) -> LoraxResult<Term<'a>> {
    io_if_spilling!(env, "doc_import", doc, bytes, origin);
    let status = doc.0.import_with(bytes.as_slice(), origin.unwrap_or(""))?;
    Ok(import_status_to_term(env, &status))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import_batch<'a>(env: Env<'a>, doc: Doc, blobs: Vec<Binary>) -> LoraxResult<Term<'a>> {
    io_if_spilling!(env, "doc_import_batch", doc, blobs);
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
    io_if_spilling!(env, "doc_export", doc, mode);
    let mode = term_to_export_mode(mode)?;
    let bytes = doc.0.export(mode)?;
    Ok(to_term_bytes(env, bytes))
}

#[rustler::nif]
fn doc_commit(
    env: Env,
    doc: Doc,
    message: Option<&str>,
    origin: Option<&str>,
    timestamp: Option<i64>,
) -> Atom {
    io_if_spilling!(env, "doc_commit", doc, message, origin, timestamp);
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
    io_if_spilling!(env, "doc_get_deep_value", doc);
    encode_value(env, &doc.0.get_deep_value())
}

// ---------------------------------------------------------------------------------------------
// Time travel, forking, diffs and queries.
// ---------------------------------------------------------------------------------------------

rustler::atoms! {
    lt,
    eq,
    gt,
    container,
    diff,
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
fn doc_checkout(env: Env, doc: Doc, frontiers: Term) -> LoraxResult<Atom> {
    io_if_spilling!(env, "doc_checkout", doc, frontiers);
    doc.0.checkout(&term_to_frontiers(frontiers)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_checkout_to_latest(env: Env, doc: Doc) -> LoraxResult<Atom> {
    io_if_spilling!(env, "doc_checkout_to_latest", doc);
    doc.0.try_checkout_to_latest()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_attach(env: Env, doc: Doc) -> LoraxResult<Atom> {
    io_if_spilling!(env, "doc_attach", doc);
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
fn doc_fork(env: Env, doc: Doc) -> Doc {
    io_if_spilling!(env, "doc_fork", doc);
    ResourceArc::new(DocResource::new(doc.0.fork()))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_fork_at(env: Env, doc: Doc, frontiers: Term) -> LoraxResult<Doc> {
    io_if_spilling!(env, "doc_fork_at", doc, frontiers);
    let forked = doc.0.fork_at(&term_to_frontiers(frontiers)?)?;
    Ok(ResourceArc::new(DocResource::new(forked)))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_revert_to(env: Env, doc: Doc, frontiers: Term) -> LoraxResult<Atom> {
    io_if_spilling!(env, "doc_revert_to", doc, frontiers);
    doc.0.revert_to(&term_to_frontiers(frontiers)?)?;
    Ok(atoms::ok())
}

fn batch_to_term<'a>(env: Env<'a>, batch: &DiffBatch) -> Term<'a> {
    let entries: Vec<Term<'a>> = batch
        .iter()
        .map(|(id, d)| {
            map_from_pairs(
                env,
                &[
                    (container(), str_to_term(env, &id.to_string())),
                    (self::diff(), crate::diff::encode_diff(env, d)),
                ],
            )
        })
        .collect();
    entries.encode(env)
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
            .push(parse_container_id(id)?, crate::diff::decode_diff(d)?)
            .map_err(|_| LoraxError::invalid_argument("duplicate container in diff"))?;
    }
    batch.set_full_state(true);
    Ok(batch)
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_diff<'a>(env: Env<'a>, doc: Doc, from: Term<'a>, to: Term<'a>) -> LoraxResult<Term<'a>> {
    io_if_spilling!(env, "doc_diff", doc, from, to);
    let batch = doc
        .0
        .diff(&term_to_frontiers(from)?, &term_to_frontiers(to)?)?;
    Ok(batch_to_term(env, &batch))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_apply_diff(env: Env, doc: Doc, batch: Term) -> LoraxResult<Atom> {
    io_if_spilling!(env, "doc_apply_diff", doc, batch);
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
    io_if_spilling!(env, "doc_jsonpath", doc, path);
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
    io_if_spilling!(env, "doc_get_change", doc, id);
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
    io_if_spilling!(env, "doc_export_json_updates", doc, start, end);
    let schema = doc
        .0
        .export_json_updates(&term_to_vv(start)?, &term_to_vv(end)?)?;
    let json = serde_json::to_string(&schema)
        .map_err(|e| LoraxError::new("encode", format!("cannot serialise JSON updates: {e}")))?;
    Ok(to_term_bytes(env, json))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_import_json_updates<'a>(env: Env<'a>, doc: Doc, json: &str) -> LoraxResult<Term<'a>> {
    io_if_spilling!(env, "doc_import_json_updates", doc, json);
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
fn doc_compact_change_store(env: Env, doc: Doc) -> Atom {
    io_if_spilling!(env, "doc_compact_change_store", doc);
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
