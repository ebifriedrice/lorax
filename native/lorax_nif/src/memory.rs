//! Memory budget, memory statistics and spill-to-disk NIFs.

use loro::{DocMemoryStats, MemoryBudget};
use rustler::types::list::ListIterator;
use rustler::{Atom, Encoder, Env, ResourceArc, Term};

use crate::atoms;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::DocResource;
use crate::sched::io_if_spilling;

type Doc = ResourceArc<DocResource>;

rustler::atoms! {
    max_doc_bytes,
    high_watermark_bytes,
    target_watermark_bytes,
    max_import_blob_bytes,
    max_pending_bytes,
    max_kv_block_cache_bytes,
    max_decoded_value_cache_bytes,
    max_undo_bytes,
    spill_dir,
    total_bytes,
    state_bytes,
    value_cache_bytes,
    kv_bytes,
    block_cache_bytes,
    change_cache_bytes,
    dag_bytes,
    arena_bytes,
    pending_bytes,
    history_cache_bytes,
    diff_calc_bytes,
    undo_bytes,
    uncommitted_txn_bytes,
    spilled_disk_bytes,
}

/// Decode a budget from a list of `{key, value}` pairs; absent keys and `nil` values leave the
/// corresponding limit unset.
pub fn term_to_budget(term: Term) -> LoraxResult<MemoryBudget> {
    let bad = || {
        LoraxError::invalid_argument(
            "a memory budget must be a list of {key, bytes} pairs and {:spill_dir, path}",
        )
    };
    let mut budget = MemoryBudget::default();
    let iter: ListIterator = term.decode().map_err(|_| bad())?;
    for entry in iter {
        let (key, value): (Atom, Term) = entry.decode().map_err(|_| bad())?;
        if value == atoms::nil().to_term(value.get_env()) {
            continue;
        }
        if key == spill_dir() {
            let dir: String = value.decode().map_err(|_| bad())?;
            budget.spill_dir = Some(dir.into());
            continue;
        }
        let bytes: usize = value.decode().map_err(|_| bad())?;
        let field = if key == max_doc_bytes() {
            &mut budget.max_doc_bytes
        } else if key == high_watermark_bytes() {
            &mut budget.high_watermark_bytes
        } else if key == target_watermark_bytes() {
            &mut budget.target_watermark_bytes
        } else if key == max_import_blob_bytes() {
            &mut budget.max_import_blob_bytes
        } else if key == max_pending_bytes() {
            &mut budget.max_pending_bytes
        } else if key == max_kv_block_cache_bytes() {
            &mut budget.max_kv_block_cache_bytes
        } else if key == max_decoded_value_cache_bytes() {
            &mut budget.max_decoded_value_cache_bytes
        } else if key == max_undo_bytes() {
            &mut budget.max_undo_bytes
        } else {
            return Err(bad());
        };
        *field = Some(bytes);
    }
    Ok(budget)
}

fn budget_to_term<'a>(env: Env<'a>, budget: &MemoryBudget) -> Term<'a> {
    let limits = [
        (max_doc_bytes(), budget.max_doc_bytes),
        (high_watermark_bytes(), budget.high_watermark_bytes),
        (target_watermark_bytes(), budget.target_watermark_bytes),
        (max_import_blob_bytes(), budget.max_import_blob_bytes),
        (max_pending_bytes(), budget.max_pending_bytes),
        (max_kv_block_cache_bytes(), budget.max_kv_block_cache_bytes),
        (
            max_decoded_value_cache_bytes(),
            budget.max_decoded_value_cache_bytes,
        ),
        (max_undo_bytes(), budget.max_undo_bytes),
    ];
    let mut pairs: Vec<Term<'a>> = limits
        .iter()
        .filter_map(|(key, value)| value.map(|v| (*key, v).encode(env)))
        .collect();
    if let Some(dir) = &budget.spill_dir {
        pairs.push((spill_dir(), dir.to_string_lossy().into_owned()).encode(env));
    }
    pairs.encode(env)
}

fn stats_to_term<'a>(env: Env<'a>, stats: &DocMemoryStats) -> Term<'a> {
    let fields = [
        (total_bytes(), stats.total_bytes),
        (state_bytes(), stats.state_bytes),
        (value_cache_bytes(), stats.value_cache_bytes),
        (kv_bytes(), stats.kv_bytes),
        (block_cache_bytes(), stats.block_cache_bytes),
        (change_cache_bytes(), stats.change_cache_bytes),
        (dag_bytes(), stats.dag_bytes),
        (arena_bytes(), stats.arena_bytes),
        (pending_bytes(), stats.pending_bytes),
        (history_cache_bytes(), stats.history_cache_bytes),
        (diff_calc_bytes(), stats.diff_calc_bytes),
        (undo_bytes(), stats.undo_bytes),
        (uncommitted_txn_bytes(), stats.uncommitted_txn_bytes),
        (spilled_disk_bytes(), stats.spilled_disk_bytes),
    ];
    let keys: Vec<Term<'a>> = fields.iter().map(|(k, _)| k.to_term(env)).collect();
    let values: Vec<Term<'a>> = fields.iter().map(|(_, v)| v.encode(env)).collect();
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct stats keys")
}

/// Create the spill files and move the document's tables to disk; blocking file IO, so always
/// on a dirty IO scheduler.
#[rustler::nif(schedule = "DirtyIo")]
fn doc_set_memory_budget(doc: Doc, budget: Term) -> LoraxResult<Atom> {
    let budget = term_to_budget(budget)?;
    let result = doc.0.try_set_memory_budget(budget);
    doc.refresh_spilling();
    result?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn doc_memory_budget<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    budget_to_term(env, &doc.0.memory_budget())
}

#[rustler::nif]
fn doc_memory_stats<'a>(env: Env<'a>, doc: Doc) -> Term<'a> {
    stats_to_term(env, &doc.0.memory_stats())
}

#[rustler::nif]
fn doc_take_spill_error(doc: Doc) -> Option<String> {
    doc.0.take_spill_error()
}

/// Like `doc_take_spill_error`, but answers `nil` straight away for documents that do not
/// spill, so it is cheap enough to call after every write.
#[rustler::nif]
fn doc_check_spill(doc: Doc) -> Option<String> {
    if doc.spilling() {
        doc.0.take_spill_error()
    } else {
        None
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_reclaim_memory<'a>(env: Env<'a>, doc: Doc) -> usize {
    io_if_spilling!(env, "doc_reclaim_memory", doc);
    doc.0.reclaim_memory()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_reclaim_to_budget<'a>(env: Env<'a>, doc: Doc) -> LoraxResult<Term<'a>> {
    io_if_spilling!(env, "doc_reclaim_to_budget", doc);
    let stats = doc.0.try_reclaim_to_budget()?;
    Ok(stats_to_term(env, &stats))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_free_history_cache(doc: Doc) -> Atom {
    doc.0.free_history_cache();
    atoms::ok()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn doc_free_diff_calculator(doc: Doc) -> Atom {
    doc.0.free_diff_calculator();
    atoms::ok()
}
