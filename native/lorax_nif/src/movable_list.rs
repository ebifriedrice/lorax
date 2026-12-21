//! LoroMovableList NIFs.

use rustler::{Atom, Encoder, Env, ResourceArc, Term};

use crate::atoms;
use crate::error::LoraxResult;
use crate::map::{cursor_to_term, decode_side, new_container};
use crate::resources::MovableListResource;
use crate::value::{container_to_term, decode_value, encode_value, encode_value_or_container};

type List = ResourceArc<MovableListResource>;

#[rustler::nif]
fn movable_list_insert(list: List, pos: usize, value: Term) -> LoraxResult<Atom> {
    list.0.insert(pos, decode_value(value)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_push(list: List, value: Term) -> LoraxResult<Atom> {
    list.0.push(decode_value(value)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_delete(list: List, pos: usize, len: usize) -> LoraxResult<Atom> {
    list.0.delete(pos, len)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_get<'a>(env: Env<'a>, list: List, pos: usize) -> Term<'a> {
    match list.0.get(pos) {
        Some(value) => encode_value_or_container(env, &value),
        None => atoms::nil().to_term(env),
    }
}

#[rustler::nif]
fn movable_list_pop(env: Env<'_>, list: List) -> LoraxResult<Term<'_>> {
    Ok(match list.0.pop()? {
        Some(value) => encode_value_or_container(env, &value),
        None => atoms::nil().to_term(env),
    })
}

#[rustler::nif]
fn movable_list_set(list: List, pos: usize, value: Term) -> LoraxResult<Atom> {
    list.0.set(pos, decode_value(value)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_move(list: List, from: usize, to: usize) -> LoraxResult<Atom> {
    list.0.mov(from, to)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_insert_container<'a>(
    env: Env<'a>,
    list: List,
    pos: usize,
    kind: Atom,
) -> LoraxResult<Term<'a>> {
    let child = list.0.insert_container(pos, new_container(kind)?)?;
    Ok(container_to_term(env, &child))
}

#[rustler::nif]
fn movable_list_push_container<'a>(env: Env<'a>, list: List, kind: Atom) -> LoraxResult<Term<'a>> {
    let child = list.0.push_container(new_container(kind)?)?;
    Ok(container_to_term(env, &child))
}

#[rustler::nif]
fn movable_list_set_container<'a>(
    env: Env<'a>,
    list: List,
    pos: usize,
    kind: Atom,
) -> LoraxResult<Term<'a>> {
    let child = list.0.set_container(pos, new_container(kind)?)?;
    Ok(container_to_term(env, &child))
}

#[rustler::nif]
fn movable_list_to_list(env: Env<'_>, list: List) -> Term<'_> {
    encode_value(env, &list.0.get_value())
}

#[rustler::nif]
fn movable_list_deep_value(env: Env<'_>, list: List) -> Term<'_> {
    encode_value(env, &list.0.get_deep_value())
}

#[rustler::nif]
fn movable_list_size(list: List) -> usize {
    list.0.len()
}

#[rustler::nif]
fn movable_list_clear(list: List) -> LoraxResult<Atom> {
    list.0.clear()?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn movable_list_get_cursor(
    env: Env<'_>,
    list: List,
    pos: usize,
    side: Atom,
) -> LoraxResult<Term<'_>> {
    Ok(cursor_to_term(
        env,
        list.0.get_cursor(pos, decode_side(side)?),
    ))
}

/// Returns the element id `{peer, lamport}` of the slot at `pos`, which stays stable across moves.
#[rustler::nif]
fn movable_list_get_id_at(env: Env<'_>, list: List, pos: usize) -> Term<'_> {
    match list.0.get_elem_id_at(pos) {
        Some(id) => (id.peer, id.lamport).encode(env),
        None => atoms::nil().to_term(env),
    }
}
