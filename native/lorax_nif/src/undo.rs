//! UndoManager NIFs.

use std::sync::{Mutex, MutexGuard};

use loro::UndoManager;
use rustler::{Atom, ResourceArc};

use crate::atoms;
use crate::error::LoraxResult;
use crate::resources::{DocResource, UndoResource};

type Undo = ResourceArc<UndoResource>;

fn lock(undo: &Undo) -> MutexGuard<'_, UndoManager> {
    let mutex: &Mutex<UndoManager> = &undo.0;
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

#[rustler::nif]
fn undo_new(doc: ResourceArc<DocResource>) -> Undo {
    ResourceArc::new(UndoResource(Mutex::new(UndoManager::new(&doc.0))))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn undo_undo(undo: Undo) -> LoraxResult<bool> {
    Ok(lock(&undo).undo()?)
}

#[rustler::nif(schedule = "DirtyCpu")]
fn undo_redo(undo: Undo) -> LoraxResult<bool> {
    Ok(lock(&undo).redo()?)
}

#[rustler::nif]
fn undo_can_undo(undo: Undo) -> bool {
    lock(&undo).can_undo()
}

#[rustler::nif]
fn undo_can_redo(undo: Undo) -> bool {
    lock(&undo).can_redo()
}

#[rustler::nif]
fn undo_undo_count(undo: Undo) -> usize {
    lock(&undo).undo_count()
}

#[rustler::nif]
fn undo_redo_count(undo: Undo) -> usize {
    lock(&undo).redo_count()
}

#[rustler::nif]
fn undo_record_new_checkpoint(undo: Undo) -> LoraxResult<Atom> {
    lock(&undo).record_new_checkpoint()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn undo_set_max_undo_steps(undo: Undo, steps: usize) -> Atom {
    lock(&undo).set_max_undo_steps(steps);
    atoms::ok()
}

#[rustler::nif]
fn undo_set_merge_interval(undo: Undo, interval: i64) -> Atom {
    lock(&undo).set_merge_interval(interval);
    atoms::ok()
}

#[rustler::nif]
fn undo_add_exclude_origin_prefix(undo: Undo, prefix: &str) -> Atom {
    lock(&undo).add_exclude_origin_prefix(prefix);
    atoms::ok()
}

#[rustler::nif]
fn undo_group_start(undo: Undo) -> LoraxResult<Atom> {
    lock(&undo).group_start()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn undo_group_end(undo: Undo) -> Atom {
    lock(&undo).group_end();
    atoms::ok()
}

#[rustler::nif]
fn undo_clear(undo: Undo) -> Atom {
    lock(&undo).clear();
    atoms::ok()
}

#[rustler::nif]
fn undo_pause(undo: Undo) -> Atom {
    lock(&undo).pause();
    atoms::ok()
}

#[rustler::nif]
fn undo_resume(undo: Undo) -> Atom {
    lock(&undo).resume();
    atoms::ok()
}

#[rustler::nif]
fn undo_is_paused(undo: Undo) -> bool {
    lock(&undo).is_paused()
}
