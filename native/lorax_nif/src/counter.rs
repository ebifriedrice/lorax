//! LoroCounter NIFs.

use rustler::{Atom, ResourceArc, Term};

use crate::atoms;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::CounterResource;

type Counter = ResourceArc<CounterResource>;

/// Accept both Elixir integers and floats as an amount.
fn decode_amount(term: Term) -> LoraxResult<f64> {
    if let Ok(f) = term.decode::<f64>() {
        return Ok(f);
    }
    term.decode::<i64>()
        .map(|i| i as f64)
        .map_err(|_| LoraxError::invalid_argument("counter amount must be a number"))
}

#[rustler::nif]
fn counter_increment(counter: Counter, amount: Term) -> LoraxResult<Atom> {
    counter.0.increment(decode_amount(amount)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn counter_decrement(counter: Counter, amount: Term) -> LoraxResult<Atom> {
    counter.0.decrement(decode_amount(amount)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn counter_value(counter: Counter) -> f64 {
    counter.0.get_value()
}
