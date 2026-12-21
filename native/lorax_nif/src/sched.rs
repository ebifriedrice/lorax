//! Moving NIF calls onto a dirty IO scheduler when a document may block on spill files.
//!
//! A document whose memory budget names a spill directory writes compacted tables to disk and
//! reads them back with blocking file calls. NIFs that can do so are registered on a normal or
//! dirty CPU scheduler, which is right for the common case of an in-memory document. When such
//! a NIF runs against a spilling document it calls [`io_if_spilling!`], which reschedules the
//! very same call onto a dirty IO scheduler with `enif_schedule_nif`, so file waits never occupy
//! a CPU-bound or normal scheduler thread.

use std::ffi::{CStr, CString};

use rustler::codegen_runtime::{inventory, NifReturned};
use rustler::{Nif, SchedulerFlags, Term};

use crate::resources::DocResource;

/// Whether the current thread is a dirty IO scheduler.
fn on_dirty_io() -> bool {
    unsafe { rustler::sys::enif_thread_type() == rustler::sys::ERL_NIF_THR_DIRTY_IO_SCHEDULER }
}

/// Whether a call against `doc` should move to a dirty IO scheduler.
pub fn should_move_to_io(doc: &DocResource) -> bool {
    doc.spilling() && !on_dirty_io()
}

/// Reschedule the running NIF `name` (called with `args`) onto a dirty IO scheduler. Never
/// returns: rustler turns a panic payload of [`NifReturned`] into the reschedule request.
pub fn reschedule_to_io(name: &'static str, args: &[Term]) -> ! {
    let wanted = CString::new(name).expect("NIF names contain no NUL");
    let raw = inventory::iter::<Nif>()
        .find(|nif| {
            nif.arity as usize == args.len()
                && unsafe { CStr::from_ptr(nif.name) } == wanted.as_c_str()
        })
        .unwrap_or_else(|| panic!("NIF {name}/{} is not registered", args.len()))
        .raw_func;
    std::panic::resume_unwind(Box::new(NifReturned::Reschedule {
        fun_name: wanted,
        flags: SchedulerFlags::DirtyIo,
        fun: raw,
        args: args.iter().map(|t| t.as_c_arg()).collect(),
    }))
}

/// Reschedule the surrounding NIF onto a dirty IO scheduler if `$doc` (a `ResourceArc` of
/// [`DocResource`]) spills to disk. Pass the NIF's name and all of its arguments, in order.
macro_rules! io_if_spilling {
    ($env:expr, $name:literal, $doc:expr $(, $arg:expr)* $(,)?) => {
        if $crate::sched::should_move_to_io(&$doc) {
            let env: rustler::Env<'_> = $env;
            $crate::sched::reschedule_to_io(
                $name,
                &[
                    rustler::Encoder::encode(&$doc, env)
                    $(, rustler::Encoder::encode(&$arg, env))*
                ],
            );
        }
    };
}

pub(crate) use io_if_spilling;
