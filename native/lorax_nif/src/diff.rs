//! Symmetric conversion between Loro diffs and Elixir terms.
//!
//! One encoder serves both `Lorax.Doc.diff/3` and event delivery, and the decoder accepts what
//! the encoder produces, so a diff can be fed back through `Lorax.Doc.apply_diff/2`.
//!
//! Shapes:
//!
//! * `{:text, [%{insert: s, attributes: m} | %{retain: n, attributes: m} | %{delete: n}]}`,
//!   with `:attributes` present only when non-empty.
//! * `{:list, [%{insert: [v], move: bool} | %{retain: n} | %{delete: n}]}`.
//! * `{:map, %{key => v | :deleted}}`.
//! * `{:tree, [%{action: :create | :move | :delete, target: {p, c}, ...}]}` where parents are a
//!   tree id, `nil` for the root level, `:deleted` for the trash, or `:unexist` for a parent
//!   that never existed.
//! * `{:counter, float}` and `:unknown`.
//!
//! Containers inside values are `%Lorax.X{ref, id}` structs.

use std::borrow::Cow;
use std::collections::HashMap;

use loro::event::{Diff, ListDiffItem, MapDelta};
use loro::{
    Container, LoroValue, TextDelta, TreeDiff, TreeDiffItem, TreeExternalDiff, TreeParentId,
    ValueOrContainer,
};
use rustler::types::list::ListIterator;
use rustler::types::map::MapIterator;
use rustler::{Atom, Binary, Encoder, Env, ResourceArc, Term, TermType};

use crate::atoms;
use crate::binary::{str_to_term, to_term_bytes};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{
    CounterResource, ListResource, MapResource, MovableListResource, TextResource, TreeResource,
};
use crate::tree::{term_to_tree_id, tree_id_to_term};
use crate::value::{decode_value, encode_value, encode_value_or_container};

mod keys {
    rustler::atoms! {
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
        action,
        create,
        target,
        parent,
        index,
        position,
        old_parent,
        old_index,
        unexist,
    }
}

use keys::*;

fn map_from_pairs<'a>(env: Env<'a>, pairs: &[(Atom, Term<'a>)]) -> Term<'a> {
    let keys: Vec<Term<'a>> = pairs.iter().map(|(k, _)| k.to_term(env)).collect();
    let values: Vec<Term<'a>> = pairs.iter().map(|(_, v)| *v).collect();
    Term::map_from_term_arrays(env, &keys, &values).expect("distinct keys")
}

fn attrs_to_term<'a, S>(env: Env<'a>, attrs: &HashMap<String, LoroValue, S>) -> Term<'a> {
    let mut keys = Vec::with_capacity(attrs.len());
    let mut values = Vec::with_capacity(attrs.len());
    for (k, v) in attrs {
        keys.push(str_to_term(env, k));
        values.push(encode_value(env, v));
    }
    Term::map_from_term_arrays(env, &keys, &values).expect("unique attribute keys")
}

fn with_attrs<'a, S>(
    env: Env<'a>,
    mut pairs: Vec<(Atom, Term<'a>)>,
    attrs: &Option<HashMap<String, LoroValue, S>>,
) -> Term<'a> {
    if let Some(attrs) = attrs.as_ref().filter(|a| !a.is_empty()) {
        pairs.push((attributes(), attrs_to_term(env, attrs)));
    }
    map_from_pairs(env, &pairs)
}

fn text_delta_to_term<'a>(env: Env<'a>, delta: &TextDelta) -> Term<'a> {
    match delta {
        TextDelta::Insert {
            insert: s,
            attributes,
        } => with_attrs(env, vec![(insert(), str_to_term(env, s))], attributes),
        TextDelta::Retain {
            retain: n,
            attributes,
        } => with_attrs(env, vec![(retain(), n.encode(env))], attributes),
        TextDelta::Delete { delete: n } => map_from_pairs(env, &[(delete(), n.encode(env))]),
    }
}

fn parent_to_term<'a>(env: Env<'a>, parent: &TreeParentId) -> Term<'a> {
    match parent {
        TreeParentId::Node(id) => tree_id_to_term(env, *id),
        TreeParentId::Root => atoms::nil().to_term(env),
        TreeParentId::Deleted => atoms::deleted().to_term(env),
        TreeParentId::Unexist => unexist().to_term(env),
    }
}

fn term_to_parent(term: Term) -> LoraxResult<TreeParentId> {
    if let Ok(atom) = term.decode::<Atom>() {
        return if atom == atoms::nil() {
            Ok(TreeParentId::Root)
        } else if atom == atoms::deleted() {
            Ok(TreeParentId::Deleted)
        } else if atom == unexist() {
            Ok(TreeParentId::Unexist)
        } else {
            Err(LoraxError::invalid_argument("invalid tree parent"))
        };
    }
    Ok(TreeParentId::Node(term_to_tree_id(term)?))
}

fn tree_item_to_term<'a>(env: Env<'a>, item: &TreeDiffItem) -> Term<'a> {
    let tgt = tree_id_to_term(env, item.target);
    match &item.action {
        TreeExternalDiff::Create {
            parent: p,
            index: i,
            position: pos,
        } => map_from_pairs(
            env,
            &[
                (action(), create().to_term(env)),
                (target(), tgt),
                (parent(), parent_to_term(env, p)),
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
                (action(), move_().to_term(env)),
                (target(), tgt),
                (parent(), parent_to_term(env, p)),
                (index(), i.encode(env)),
                (position(), to_term_bytes(env, pos.as_bytes().to_vec())),
                (old_parent(), parent_to_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
        TreeExternalDiff::Delete {
            old_parent: op,
            old_index: oi,
        } => map_from_pairs(
            env,
            &[
                (action(), delete().to_term(env)),
                (target(), tgt),
                (old_parent(), parent_to_term(env, op)),
                (old_index(), oi.encode(env)),
            ],
        ),
    }
}

fn list_item_to_term<'a>(env: Env<'a>, item: &ListDiffItem) -> Term<'a> {
    match item {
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
        ListDiffItem::Retain { retain: n } => map_from_pairs(env, &[(retain(), n.encode(env))]),
        ListDiffItem::Delete { delete: n } => map_from_pairs(env, &[(delete(), n.encode(env))]),
    }
}

/// Encode a Loro diff as a term.
pub fn encode_diff<'a>(env: Env<'a>, diff: &Diff) -> Term<'a> {
    match diff {
        Diff::Text(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|d| text_delta_to_term(env, d)).collect();
            (text(), terms).encode(env)
        }
        Diff::List(items) => {
            let terms: Vec<Term<'a>> = items.iter().map(|i| list_item_to_term(env, i)).collect();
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
                .map(|i| tree_item_to_term(env, i))
                .collect();
            (tree(), terms).encode(env)
        }
        Diff::Counter(value) => (counter(), *value).encode(env),
        Diff::Unknown => unknown().to_term(env),
    }
}

/// Decode a container struct (as produced by `container_to_term`) back into a handle.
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

fn term_to_attrs(term: Term) -> LoraxResult<Vec<(String, LoroValue)>> {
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
        Ok(a) if a != atoms::nil().to_term(env) => Some(term_to_attrs(a)?.into_iter().collect()),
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
    let target_id = term_to_tree_id(field(target())?)?;
    let act: Atom = field(action())?.decode()?;
    let fi = || -> LoraxResult<loro::FractionalIndex> {
        let bin: Binary = field(position())?.decode()?;
        Ok(loro::FractionalIndex::from_bytes(bin.as_slice().to_vec()))
    };
    let action_value = if act == create() {
        TreeExternalDiff::Create {
            parent: term_to_parent(field(parent())?)?,
            index: expect_usize(field(index())?, "index")?,
            position: fi()?,
        }
    } else if act == move_() {
        TreeExternalDiff::Move {
            parent: term_to_parent(field(parent())?)?,
            index: expect_usize(field(index())?, "index")?,
            position: fi()?,
            old_parent: term_to_parent(field(old_parent())?)?,
            old_index: expect_usize(field(old_index())?, "old_index")?,
        }
    } else if act == delete() {
        TreeExternalDiff::Delete {
            old_parent: term_to_parent(field(old_parent())?)?,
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

/// Decode a term produced by [`encode_diff`] back into a Loro diff.
pub fn decode_diff(term: Term) -> LoraxResult<Diff<'static>> {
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
