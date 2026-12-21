//! Rustler NIF crate exposing the Loro CRDT library to Elixir.

mod atoms;
mod binary;
mod counter;
mod cursor;
mod diff;
mod doc;
mod ephemeral;
mod error;
mod events;
mod list;
mod map;
mod memory;
mod movable_list;
mod resources;
mod sched;
mod text;
mod tree;
mod undo;
mod value;
mod version;

rustler::init!("Elixir.Lorax.Native");
