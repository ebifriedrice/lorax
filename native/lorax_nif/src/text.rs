//! LoroText NIFs.

use loro::cursor::{PosType, Side};
use loro::UpdateTimeoutError;
use loro::{ExpandType, LoroValue, StyleConfig, StyleConfigMap, TextDelta, UpdateOptions};
use rustler::types::map::MapIterator;
use rustler::{Atom, Encoder, Env, ResourceArc, Term};

use crate::atoms;
use crate::binary::{copy_to_term, str_to_term, to_term_bytes};
use crate::error::{LoraxError, LoraxResult};
use crate::resources::{DocResource, TextResource};
use crate::value::{decode_value, encode_value};

rustler::atoms! {
    insert,
    retain,
    delete,
    attributes,
    unicode,
    utf8,
    utf16,
    left,
    middle,
    right,
    after,
    before,
    both,
    none,
}

type Text = ResourceArc<TextResource>;
type Doc = ResourceArc<DocResource>;

fn pos_type(unit: Atom) -> LoraxResult<PosType> {
    if unit == unicode() {
        Ok(PosType::Unicode)
    } else if unit == utf8() {
        Ok(PosType::Bytes)
    } else if unit == utf16() {
        Ok(PosType::Utf16)
    } else {
        Err(LoraxError::invalid_argument(
            "unit must be :unicode, :utf8 or :utf16",
        ))
    }
}

fn update_error(err: UpdateTimeoutError) -> LoraxError {
    match err {
        UpdateTimeoutError::Loro(e) => e.into(),
        other => LoraxError::new("timeout", other.to_string()),
    }
}

#[rustler::nif]
fn text_to_string<'a>(env: Env<'a>, text: Text) -> Term<'a> {
    to_term_bytes(env, text.0.to_string().into_bytes())
}

#[rustler::nif]
fn text_insert(text: Text, pos: usize, s: &str) -> LoraxResult<Atom> {
    text.0.insert(pos, s)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_insert_utf8(text: Text, pos: usize, s: &str) -> LoraxResult<Atom> {
    text.0.insert_utf8(pos, s)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_insert_utf16(text: Text, pos: usize, s: &str) -> LoraxResult<Atom> {
    text.0.insert_utf16(pos, s)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_delete(text: Text, pos: usize, len: usize) -> LoraxResult<Atom> {
    text.0.delete(pos, len)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_delete_utf8(text: Text, pos: usize, len: usize) -> LoraxResult<Atom> {
    text.0.delete_utf8(pos, len)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_delete_utf16(text: Text, pos: usize, len: usize) -> LoraxResult<Atom> {
    text.0.delete_utf16(pos, len)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_splice<'a>(
    env: Env<'a>,
    text: Text,
    pos: usize,
    len: usize,
    s: &str,
) -> LoraxResult<Term<'a>> {
    let deleted = text.0.splice(pos, len, s)?;
    Ok(to_term_bytes(env, deleted.into_bytes()))
}

#[rustler::nif]
fn text_slice<'a>(env: Env<'a>, text: Text, start: usize, end: usize) -> LoraxResult<Term<'a>> {
    let s = text.0.slice(start, end)?;
    Ok(to_term_bytes(env, s.into_bytes()))
}

#[rustler::nif]
fn text_char_at<'a>(env: Env<'a>, text: Text, pos: usize) -> LoraxResult<Term<'a>> {
    let c = text.0.char_at(pos)?;
    let mut buf = [0u8; 4];
    Ok(copy_to_term(env, c.encode_utf8(&mut buf).as_bytes()))
}

#[rustler::nif]
fn text_len(text: Text, unit: Atom) -> LoraxResult<usize> {
    Ok(match pos_type(unit)? {
        PosType::Unicode => text.0.len_unicode(),
        PosType::Bytes => text.0.len_utf8(),
        _ => text.0.len_utf16(),
    })
}

#[rustler::nif]
fn text_is_empty(text: Text) -> bool {
    text.0.is_empty()
}

#[rustler::nif]
fn text_mark(text: Text, start: usize, end: usize, key: &str, value: Term) -> LoraxResult<Atom> {
    text.0.mark(start..end, key, decode_value(value)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_unmark(text: Text, start: usize, end: usize, key: &str) -> LoraxResult<Atom> {
    text.0.unmark(start..end, key)?;
    Ok(atoms::ok())
}

fn attrs_to_term<'a, 'b>(
    env: Env<'a>,
    attrs: impl ExactSizeIterator<Item = (&'b String, &'b LoroValue)>,
) -> Term<'a> {
    let mut keys = Vec::with_capacity(attrs.len());
    let mut values = Vec::with_capacity(attrs.len());
    for (k, v) in attrs {
        keys.push(str_to_term(env, k));
        values.push(encode_value(env, v));
    }
    Term::map_from_term_arrays(env, &keys, &values).expect("unique attribute keys")
}

fn delta_to_term<'a>(env: Env<'a>, delta: &[TextDelta]) -> Term<'a> {
    let items: Vec<Term<'a>> = delta
        .iter()
        .map(|item| {
            let (mut keys, mut values) = (Vec::new(), Vec::new());
            let attrs = match item {
                TextDelta::Insert {
                    insert: s,
                    attributes: a,
                } => {
                    keys.push(insert().to_term(env));
                    values.push(str_to_term(env, s));
                    a
                }
                TextDelta::Retain {
                    retain: n,
                    attributes: a,
                } => {
                    keys.push(retain().to_term(env));
                    values.push(n.encode(env));
                    a
                }
                TextDelta::Delete { delete: n } => {
                    keys.push(delete().to_term(env));
                    values.push(n.encode(env));
                    &None
                }
            };
            if let Some(attrs) = attrs.as_ref().filter(|a| !a.is_empty()) {
                keys.push(attributes().to_term(env));
                values.push(attrs_to_term(env, attrs.iter()));
            }
            Term::map_from_term_arrays(env, &keys, &values).expect("distinct delta keys")
        })
        .collect();
    items.encode(env)
}

#[rustler::nif]
fn text_to_delta<'a>(env: Env<'a>, text: Text) -> Term<'a> {
    delta_to_term(env, &text.0.to_delta())
}

#[rustler::nif]
fn text_get_richtext_value<'a>(env: Env<'a>, text: Text) -> Term<'a> {
    encode_value(env, &text.0.get_richtext_value())
}

fn term_to_attrs<M: Default + Extend<(String, LoroValue)>>(term: Term) -> LoraxResult<Option<M>> {
    let iter = MapIterator::new(term)
        .ok_or_else(|| LoraxError::invalid_argument("delta attributes must be a map"))?;
    let mut out = M::default();
    for (k, v) in iter {
        let key: String = match k.decode::<&str>() {
            Ok(s) => s.to_owned(),
            Err(_) => k.atom_to_string()?,
        };
        out.extend([(key, decode_value(v)?)]);
    }
    Ok(Some(out))
}

fn term_to_delta(term: Term) -> LoraxResult<Vec<TextDelta>> {
    let bad = || {
        LoraxError::invalid_argument(
            "delta ops must be %{insert: str}, %{retain: n} or %{delete: n} with optional :attributes",
        )
    };
    let list: Vec<Term> = term.decode().map_err(|_| bad())?;
    let env = term.get_env();
    let mut out = Vec::with_capacity(list.len());
    for op in list {
        let attrs = match op.map_get(attributes().to_term(env)) {
            Ok(a) => term_to_attrs(a)?,
            Err(_) => None,
        };
        if let Ok(s) = op.map_get(insert().to_term(env)) {
            let s: &str = s.decode().map_err(|_| bad())?;
            out.push(TextDelta::Insert {
                insert: s.to_owned(),
                attributes: attrs,
            });
        } else if let Ok(n) = op.map_get(retain().to_term(env)) {
            out.push(TextDelta::Retain {
                retain: n.decode().map_err(|_| bad())?,
                attributes: attrs,
            });
        } else if let Ok(n) = op.map_get(delete().to_term(env)) {
            out.push(TextDelta::Delete {
                delete: n.decode().map_err(|_| bad())?,
            });
        } else {
            return Err(bad());
        }
    }
    Ok(out)
}

#[rustler::nif]
fn text_apply_delta(text: Text, delta: Term) -> LoraxResult<Atom> {
    text.0.apply_delta(&term_to_delta(delta)?)?;
    Ok(atoms::ok())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn text_update(text: Text, new_text: &str) -> LoraxResult<Atom> {
    text.0
        .update(new_text, UpdateOptions::default())
        .map_err(update_error)?;
    Ok(atoms::ok())
}

#[rustler::nif(schedule = "DirtyCpu")]
fn text_update_by_line(text: Text, new_text: &str) -> LoraxResult<Atom> {
    text.0
        .update_by_line(new_text, UpdateOptions::default())
        .map_err(update_error)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn text_get_cursor<'a>(
    env: Env<'a>,
    text: Text,
    pos: usize,
    side_atom: Atom,
) -> LoraxResult<Term<'a>> {
    let side = if side_atom == left() {
        Side::Left
    } else if side_atom == middle() {
        Side::Middle
    } else if side_atom == right() {
        Side::Right
    } else {
        return Err(LoraxError::invalid_argument(
            "side must be :left, :middle or :right",
        ));
    };
    Ok(match text.0.get_cursor(pos, side) {
        Some(cursor) => copy_to_term(env, &cursor.encode()),
        None => atoms::nil().to_term(env),
    })
}

#[rustler::nif]
fn text_convert_pos(text: Text, index: usize, from: Atom, to: Atom) -> LoraxResult<Option<usize>> {
    Ok(text.0.convert_pos(index, pos_type(from)?, pos_type(to)?))
}

#[rustler::nif]
fn text_config_styles(doc: Doc, styles: Term) -> LoraxResult<Atom> {
    let iter = MapIterator::new(styles)
        .ok_or_else(|| LoraxError::invalid_argument("styles must be a map"))?;
    let mut config = StyleConfigMap::new();
    for (k, v) in iter {
        let key: String = match k.decode::<&str>() {
            Ok(s) => s.to_owned(),
            Err(_) => k.atom_to_string()?,
        };
        let expand: Atom = v.decode()?;
        let expand = if expand == after() {
            ExpandType::After
        } else if expand == before() {
            ExpandType::Before
        } else if expand == both() {
            ExpandType::Both
        } else if expand == none() {
            ExpandType::None
        } else {
            return Err(LoraxError::invalid_argument(
                "expand type must be :after, :before, :both or :none",
            ));
        };
        config.insert(key.as_str().into(), StyleConfig { expand });
    }
    doc.0.config_text_style(config);
    Ok(atoms::ok())
}
