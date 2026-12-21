//! LoroMap NIFs, plus helpers shared with the list modules.

use loro::cursor::{Cursor, Side};
use loro::{Container, ContainerType};
use rustler::{Atom, Encoder, Env, Term};

use crate::atoms;
use crate::binary::{copy_to_term, str_to_term};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::MapResource;
use crate::value::{container_to_term, decode_value, encode_value, encode_value_or_container};

type Map = rustler::ResourceArc<MapResource>;

pub(crate) mod kinds {
    rustler::atoms! {
        map,
        list,
        movable_list,
        text,
        tree,
        counter,
        left,
        middle,
        right,
    }
}

/// Build a fresh detached container of the kind named by `kind`.
pub(crate) fn new_container(kind: Atom) -> LoraxResult<Container> {
    let ty = if kind == kinds::map() {
        ContainerType::Map
    } else if kind == kinds::list() {
        ContainerType::List
    } else if kind == kinds::movable_list() {
        ContainerType::MovableList
    } else if kind == kinds::text() {
        ContainerType::Text
    } else if kind == kinds::tree() {
        ContainerType::Tree
    } else if kind == kinds::counter() {
        ContainerType::Counter
    } else {
        return Err(LoraxError::invalid_argument(
            "container kind must be :map, :list, :movable_list, :text, :tree or :counter",
        ));
    };
    Ok(Container::new(ty))
}

/// Decode a cursor side atom.
pub(crate) fn decode_side(side: Atom) -> LoraxResult<Side> {
    if side == kinds::left() {
        Ok(Side::Left)
    } else if side == kinds::middle() {
        Ok(Side::Middle)
    } else if side == kinds::right() {
        Ok(Side::Right)
    } else {
        Err(LoraxError::invalid_argument(
            "side must be :left, :middle or :right",
        ))
    }
}

/// Encode an optional cursor as its binary encoding, or `nil`.
pub(crate) fn cursor_to_term<'a>(env: Env<'a>, cursor: Option<Cursor>) -> Term<'a> {
    match cursor {
        Some(c) => copy_to_term(env, &c.encode()),
        None => atoms::nil().to_term(env),
    }
}

/// Encode an optional operation id as `{peer, counter}`, or `nil`.
pub(crate) fn id_to_term<'a>(env: Env<'a>, id: Option<loro::ID>) -> Term<'a> {
    match id {
        Some(id) => (id.peer, id.counter).encode(env),
        None => atoms::nil().to_term(env),
    }
}

#[rustler::nif]
fn map_put(map: Map, key: &str, value: Term) -> LoraxResult<Atom> {
    map.0.insert(key, decode_value(value)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn map_get<'a>(env: Env<'a>, map: Map, key: &str) -> Term<'a> {
    match map.0.get(key) {
        Some(value) => encode_value_or_container(env, &value),
        None => atoms::nil().to_term(env),
    }
}

#[rustler::nif]
fn map_has_key(map: Map, key: &str) -> bool {
    map.0.get(key).is_some()
}

#[rustler::nif]
fn map_delete(map: Map, key: &str) -> LoraxResult<Atom> {
    map.0.delete(key)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn map_put_container<'a>(env: Env<'a>, map: Map, key: &str, kind: Atom) -> LoraxResult<Term<'a>> {
    let child = map.0.insert_container(key, new_container(kind)?)?;
    Ok(container_to_term(env, &child))
}

/// Get or lazily create the child container at `key`. Uses Loro's mergeable children, so two
/// peers creating the same key concurrently converge on a single container.
#[rustler::nif]
fn map_get_or_create_container<'a>(
    env: Env<'a>,
    map: Map,
    key: &str,
    kind: Atom,
) -> LoraxResult<Term<'a>> {
    let child = match new_container(kind)? {
        Container::Map(_) => Container::Map(map.0.ensure_mergeable_map(key)?),
        Container::List(_) => Container::List(map.0.ensure_mergeable_list(key)?),
        Container::MovableList(_) => {
            Container::MovableList(map.0.ensure_mergeable_movable_list(key)?)
        }
        Container::Text(_) => Container::Text(map.0.ensure_mergeable_text(key)?),
        Container::Tree(_) => Container::Tree(map.0.ensure_mergeable_tree(key)?),
        Container::Counter(_) => Container::Counter(map.0.ensure_mergeable_counter(key)?),
        Container::Unknown(_) => {
            return Err(LoraxError::invalid_argument("unknown container kind"))
        }
    };
    Ok(container_to_term(env, &child))
}

#[rustler::nif]
fn map_keys(env: Env<'_>, map: Map) -> Term<'_> {
    let keys: Vec<Term> = map.0.keys().map(|k| str_to_term(env, &k)).collect();
    keys.encode(env)
}

#[rustler::nif]
fn map_values(env: Env<'_>, map: Map) -> Term<'_> {
    let values: Vec<Term> = map
        .0
        .values()
        .map(|v| encode_value_or_container(env, &v))
        .collect();
    values.encode(env)
}

#[rustler::nif]
fn map_size(map: Map) -> usize {
    map.0.len()
}

#[rustler::nif]
fn map_to_map(env: Env<'_>, map: Map) -> Term<'_> {
    encode_value(env, &map.0.get_value())
}

#[rustler::nif]
fn map_deep_value(env: Env<'_>, map: Map) -> Term<'_> {
    encode_value(env, &map.0.get_deep_value())
}

#[rustler::nif]
fn map_clear(map: Map) -> LoraxResult<Atom> {
    map.0.clear()?;
    Ok(atoms::ok())
}
