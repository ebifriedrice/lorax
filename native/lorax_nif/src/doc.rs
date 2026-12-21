//! LoroDoc lifecycle NIFs.

use std::borrow::Cow;

use loro::{Container, ExportMode, IdSpan, ImportStatus, LoroDoc, VersionRange};
use rustler::{Atom, Binary, Encoder, Env, ResourceArc, Term};

use crate::atoms;
use crate::binary::to_term_bytes;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::DocResource;
use crate::value::{
    container_to_term, encode_value, frontiers_to_term, term_to_frontiers, term_to_vv, vv_to_term,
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
