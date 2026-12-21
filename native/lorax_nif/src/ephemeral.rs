//! EphemeralStore NIFs: a timestamped last-write-wins key-value store for presence data.

use loro::awareness::EphemeralStore;
use rustler::{Atom, Binary, Env, ResourceArc, Term};

use crate::atoms;
use crate::binary::to_term_bytes;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::EphemeralResource;
use crate::value::{decode_value, encode_value};

type Store = ResourceArc<EphemeralResource>;

#[rustler::nif]
fn ephemeral_new(timeout_ms: i64) -> Store {
    ResourceArc::new(EphemeralResource(EphemeralStore::new(timeout_ms)))
}

#[rustler::nif]
fn ephemeral_set(store: Store, key: &str, value: Term) -> LoraxResult<Atom> {
    store.0.set(key, decode_value(value)?);
    Ok(atoms::ok())
}

#[rustler::nif]
fn ephemeral_get<'a>(env: Env<'a>, store: Store, key: &str) -> Term<'a> {
    match store.0.get(key) {
        Some(value) => encode_value(env, &value),
        None => atoms::nil().to_term(env),
    }
}

#[rustler::nif]
fn ephemeral_delete(store: Store, key: &str) -> Atom {
    store.0.delete(key);
    atoms::ok()
}

#[rustler::nif]
fn ephemeral_keys(store: Store) -> Vec<String> {
    store.0.keys()
}

#[rustler::nif]
fn ephemeral_get_all_states<'a>(env: Env<'a>, store: Store) -> Term<'a> {
    let states = store.0.get_all_states();
    let mut keys = Vec::with_capacity(states.len());
    let mut values = Vec::with_capacity(states.len());
    for (key, value) in states.iter() {
        keys.push(crate::binary::str_to_term(env, key));
        values.push(encode_value(env, value));
    }
    Term::map_from_term_arrays(env, &keys, &values).expect("unique ephemeral keys")
}

#[rustler::nif]
fn ephemeral_encode<'a>(env: Env<'a>, store: Store, key: &str) -> Term<'a> {
    to_term_bytes(env, store.0.encode(key))
}

#[rustler::nif]
fn ephemeral_encode_all<'a>(env: Env<'a>, store: Store) -> Term<'a> {
    to_term_bytes(env, store.0.encode_all())
}

#[rustler::nif]
fn ephemeral_apply(store: Store, bytes: Binary) -> LoraxResult<Atom> {
    store
        .0
        .apply(bytes.as_slice())
        .map_err(|e| LoraxError::new("decode", e.to_string()))?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn ephemeral_remove_outdated(store: Store) -> Atom {
    store.0.remove_outdated();
    atoms::ok()
}
