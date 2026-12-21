//! LoroValue <-> Elixir term conversion.
//!
//! Mapping: `nil`/`true`/`false`, `i64`, `f64`, strings as binaries, `{:binary, bin}` for raw
//! bytes, lists, maps with string keys, and containers as `%Lorax.<Kind>{ref, id}` structs.
//! A bare `LoroValue::Container` (no document handle available) is encoded as
//! `{:container_id, "cid:..."}`.

use loro::{Container, ContainerTrait, LoroValue, ValueOrContainer};
use rustler::types::atom::Atom;
use rustler::types::list::ListIterator;
use rustler::types::map::MapIterator;
use rustler::{Binary, Encoder, Env, ResourceArc, Term, TermType};

use crate::atoms;
use crate::binary::{loro_binary_to_term, loro_string_to_term, str_to_term};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{
    CounterResource, ListResource, MapResource, MovableListResource, TextResource, TreeResource,
};

/// Encode a `LoroValue`. Large strings and binaries share the underlying allocation.
pub fn encode_value<'a>(env: Env<'a>, value: &LoroValue) -> Term<'a> {
    match value {
        LoroValue::Null => atoms::nil().to_term(env),
        LoroValue::Bool(b) => b.encode(env),
        LoroValue::Double(f) => f.encode(env),
        LoroValue::I64(i) => i.encode(env),
        LoroValue::Binary(b) => (atoms::binary(), loro_binary_to_term(env, b)).encode(env),
        LoroValue::String(s) => loro_string_to_term(env, s),
        LoroValue::List(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|v| encode_value(env, v)).collect();
            terms.encode(env)
        }
        LoroValue::Map(map) => {
            let mut keys = Vec::with_capacity(map.len());
            let mut values = Vec::with_capacity(map.len());
            for (k, v) in map.iter() {
                keys.push(str_to_term(env, k));
                values.push(encode_value(env, v));
            }
            Term::map_from_term_arrays(env, &keys, &values).expect("unique map keys")
        }
        LoroValue::Container(id) => {
            (atoms::container_id(), str_to_term(env, &id.to_string())).encode(env)
        }
    }
}

/// Encode a `ValueOrContainer` (plain value or container struct).
pub fn encode_value_or_container<'a>(env: Env<'a>, value: &ValueOrContainer) -> Term<'a> {
    match value {
        ValueOrContainer::Value(v) => encode_value(env, v),
        ValueOrContainer::Container(c) => container_to_term(env, c),
    }
}

fn make_struct<'a>(env: Env<'a>, module: Atom, reference: Term<'a>, id: &str) -> Term<'a> {
    let keys = [
        atoms::struct_().to_term(env),
        atoms::ref_().to_term(env),
        atoms::id().to_term(env),
    ];
    let values = [module.to_term(env), reference, str_to_term(env, id)];
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct struct keys")
}

/// Encode a container as its Elixir struct (`%Lorax.Map{ref, id}` and friends).
/// Unknown container kinds encode as `nil`.
pub fn container_to_term<'a>(env: Env<'a>, container: &Container) -> Term<'a> {
    let id = container.id().to_string();
    match container {
        Container::Map(c) => make_struct(
            env,
            atoms::lorax_map(),
            ResourceArc::new(MapResource(c.clone())).encode(env),
            &id,
        ),
        Container::List(c) => make_struct(
            env,
            atoms::lorax_list(),
            ResourceArc::new(ListResource(c.clone())).encode(env),
            &id,
        ),
        Container::MovableList(c) => make_struct(
            env,
            atoms::lorax_movable_list(),
            ResourceArc::new(MovableListResource(c.clone())).encode(env),
            &id,
        ),
        Container::Text(c) => make_struct(
            env,
            atoms::lorax_text(),
            ResourceArc::new(TextResource(c.clone())).encode(env),
            &id,
        ),
        Container::Tree(c) => make_struct(
            env,
            atoms::lorax_tree(),
            ResourceArc::new(TreeResource(c.clone())).encode(env),
            &id,
        ),
        Container::Counter(c) => make_struct(
            env,
            atoms::lorax_counter(),
            ResourceArc::new(CounterResource(c.clone())).encode(env),
            &id,
        ),
        Container::Unknown(_) => atoms::nil().to_term(env),
    }
}

fn decode_key(term: Term) -> LoraxResult<String> {
    match term.get_type() {
        TermType::Binary => Ok(decode_str(term)?.to_owned()),
        TermType::Atom => Ok(term.atom_to_string()?),
        _ => Err(LoraxError::invalid_argument(
            "map keys must be strings or atoms",
        )),
    }
}

fn decode_str(term: Term<'_>) -> LoraxResult<&str> {
    let bin = Binary::from_term(term)?;
    std::str::from_utf8(bin.as_slice())
        .map_err(|_| LoraxError::invalid_argument("binary is not valid UTF-8; use {:binary, bin}"))
}

/// Decode an Elixir term into a `LoroValue`. Strings must be valid UTF-8.
pub fn decode_value(term: Term) -> LoraxResult<LoroValue> {
    match term.get_type() {
        TermType::Atom => {
            if term == atoms::nil().to_term(term.get_env()) {
                Ok(LoroValue::Null)
            } else if term == atoms::true_().to_term(term.get_env()) {
                Ok(LoroValue::Bool(true))
            } else if term == atoms::false_().to_term(term.get_env()) {
                Ok(LoroValue::Bool(false))
            } else {
                Err(LoraxError::invalid_argument(
                    "atoms other than nil, true and false cannot be stored",
                ))
            }
        }
        TermType::Integer => term
            .decode::<i64>()
            .map(LoroValue::I64)
            .map_err(|_| LoraxError::invalid_argument("integer does not fit in 64 bits")),
        TermType::Float => Ok(LoroValue::Double(term.decode::<f64>()?)),
        TermType::Binary => Ok(LoroValue::String(decode_str(term)?.into())),
        TermType::Tuple => {
            let (tag, bytes): (Atom, Binary) = term
                .decode()
                .map_err(|_| LoraxError::invalid_argument("expected {:binary, bin}"))?;
            if tag == atoms::binary() {
                Ok(LoroValue::Binary(bytes.as_slice().to_vec().into()))
            } else {
                Err(LoraxError::invalid_argument("expected {:binary, bin}"))
            }
        }
        TermType::List => {
            let iter: ListIterator = term.decode()?;
            let items = iter
                .map(decode_value)
                .collect::<LoraxResult<Vec<LoroValue>>>()?;
            Ok(LoroValue::List(items.into()))
        }
        TermType::Map => {
            let iter = MapIterator::new(term)
                .ok_or_else(|| LoraxError::invalid_argument("invalid map"))?;
            let mut out: Vec<(String, LoroValue)> = Vec::new();
            for (k, v) in iter {
                out.push((decode_key(k)?, decode_value(v)?));
            }
            Ok(LoroValue::Map(out.into()))
        }
        _ => Err(LoraxError::invalid_argument(
            "unsupported term type for a Loro value",
        )),
    }
}

/// Encode a version vector as `%{peer_id => counter}`.
pub fn vv_to_term<'a>(env: Env<'a>, vv: &loro::VersionVector) -> Term<'a> {
    let mut keys = Vec::with_capacity(vv.len());
    let mut values = Vec::with_capacity(vv.len());
    for (peer, counter) in vv.iter() {
        keys.push(peer.encode(env));
        values.push(counter.encode(env));
    }
    Term::map_from_term_arrays(env, &keys, &values).expect("unique peer ids")
}

/// Decode `%{peer_id => counter}` into a version vector.
pub fn term_to_vv(term: Term) -> LoraxResult<loro::VersionVector> {
    let iter = MapIterator::new(term)
        .ok_or_else(|| LoraxError::invalid_argument("version vector must be a map"))?;
    let mut vv = loro::VersionVector::new();
    for (k, v) in iter {
        let peer: u64 = k.decode()?;
        let counter: i32 = v.decode()?;
        vv.insert(peer, counter);
    }
    Ok(vv)
}

/// Encode frontiers as `[{peer_id, counter}]`, sorted by peer id for a deterministic order.
pub fn frontiers_to_term<'a>(env: Env<'a>, frontiers: &loro::Frontiers) -> Term<'a> {
    let mut ids: Vec<(u64, i32)> = frontiers.iter().map(|id| (id.peer, id.counter)).collect();
    ids.sort_unstable();
    ids.encode(env)
}

/// Decode `[{peer_id, counter}]` into frontiers.
pub fn term_to_frontiers(term: Term) -> LoraxResult<loro::Frontiers> {
    let pairs: Vec<(u64, i32)> = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("frontiers must be a list of {peer, counter}"))?;
    Ok(pairs
        .into_iter()
        .map(|(peer, counter)| loro::ID::new(peer, counter))
        .collect())
}
