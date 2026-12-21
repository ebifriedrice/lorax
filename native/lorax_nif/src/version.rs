//! Binary encoding of version vectors and frontiers.

use loro::{Frontiers, VersionVector};
use rustler::{Binary, Env, Term};

use crate::binary::to_term_bytes;
use crate::error::LoraxResult;
use crate::value::{frontiers_to_term, term_to_frontiers, term_to_vv, vv_to_term};

#[rustler::nif]
fn vv_encode<'a>(env: Env<'a>, vv: Term<'a>) -> LoraxResult<Term<'a>> {
    Ok(to_term_bytes(env, term_to_vv(vv)?.encode()))
}

#[rustler::nif]
fn vv_decode<'a>(env: Env<'a>, bytes: Binary) -> LoraxResult<Term<'a>> {
    let vv = VersionVector::decode(bytes.as_slice())?;
    Ok(vv_to_term(env, &vv))
}

#[rustler::nif]
fn frontiers_encode<'a>(env: Env<'a>, frontiers: Term<'a>) -> LoraxResult<Term<'a>> {
    Ok(to_term_bytes(env, term_to_frontiers(frontiers)?.encode()))
}

#[rustler::nif]
fn frontiers_decode<'a>(env: Env<'a>, bytes: Binary) -> LoraxResult<Term<'a>> {
    let frontiers = Frontiers::decode(bytes.as_slice())?;
    Ok(frontiers_to_term(env, &frontiers))
}
