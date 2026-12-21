//! Inspection of encoded cursors.

use loro::cursor::{Cursor, Side};
use rustler::{Atom, Binary, Encoder, Env, Term};

use crate::atoms;
use crate::binary::str_to_term;
use crate::error::{LoraxError, LoraxResult};

rustler::atoms! {
    container,
    side,
    left,
    middle,
    right,
}

pub fn side_to_atom(side: Side) -> Atom {
    match side {
        Side::Left => left(),
        Side::Middle => middle(),
        Side::Right => right(),
    }
}

#[rustler::nif]
fn cursor_decode<'a>(env: Env<'a>, bytes: Binary) -> LoraxResult<Term<'a>> {
    let cursor = Cursor::decode(bytes.as_slice())
        .map_err(|e| LoraxError::new("decode", format!("invalid cursor encoding: {e}")))?;
    let id = match cursor.id {
        Some(id) => (id.peer, id.counter).encode(env),
        None => atoms::nil().to_term(env),
    };
    let keys = [
        container().to_term(env),
        atoms::id().to_term(env),
        side().to_term(env),
    ];
    let values = [
        str_to_term(env, &cursor.container.to_string()),
        id,
        side_to_atom(cursor.side).to_term(env),
    ];
    Ok(Term::map_from_term_arrays(env, &keys, &values).expect("distinct cursor keys"))
}
