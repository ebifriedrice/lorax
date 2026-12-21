//! LoroMap NIFs.

use rustler::{Atom, Env, ResourceArc, Term};

use crate::atoms;
use crate::error::LoraxResult;
use crate::resources::MapResource;
use crate::value::{decode_value, encode_value_or_container};

type Map = ResourceArc<MapResource>;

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
