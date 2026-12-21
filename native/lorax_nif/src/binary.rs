//! Zero-copy binary output helper.

use std::sync::atomic::{AtomicUsize, Ordering};

use loro::{LoroBinaryValue, LoroStringValue};
use rustler::{Binary, Encoder, Env, NewBinary, Resource, ResourceArc, Term};

/// Default for the zero-copy threshold, in bytes.
pub const DEFAULT_COPY_THRESHOLD: usize = 64;

static COPY_THRESHOLD: AtomicUsize = AtomicUsize::new(DEFAULT_COPY_THRESHOLD);

/// Outputs shorter than this are copied into a heap binary; larger ones are moved into an
/// [`OwnedBytes`] resource and exposed as a resource binary that points at Rust memory.
pub fn copy_threshold() -> usize {
    COPY_THRESHOLD.load(Ordering::Relaxed)
}

/// Change the zero-copy threshold for every output produced from now on.
#[rustler::nif]
fn set_copy_threshold(bytes: usize) -> rustler::Atom {
    COPY_THRESHOLD.store(bytes, Ordering::Relaxed);
    crate::atoms::ok()
}

/// Owner of the memory behind a resource binary. The BEAM garbage collector drops it once the
/// last binary referencing it is gone.
pub struct OwnedBytes(Box<dyn AsRef<[u8]> + Send + Sync>);

#[rustler::resource_impl]
impl Resource for OwnedBytes {}

/// `AsRef<[u8]>` view over a Loro string, sharing its allocation.
pub struct StrBytes(pub LoroStringValue);

impl AsRef<[u8]> for StrBytes {
    fn as_ref(&self) -> &[u8] {
        self.0.as_bytes()
    }
}

/// `AsRef<[u8]>` view over a Loro binary, sharing its allocation.
pub struct BinBytes(pub LoroBinaryValue);

impl AsRef<[u8]> for BinBytes {
    fn as_ref(&self) -> &[u8] {
        self.0.as_slice()
    }
}

/// Hand `owner`'s bytes to the BEAM. Short buffers are copied, long ones are moved into a
/// resource and referenced without copying.
pub fn to_term_bytes<'a, T>(env: Env<'a>, owner: T) -> Term<'a>
where
    T: AsRef<[u8]> + Send + Sync + 'static,
{
    let len = owner.as_ref().len();
    if len < copy_threshold() {
        return copy_to_term(env, owner.as_ref());
    }
    let resource = ResourceArc::new(OwnedBytes(Box::new(owner)));
    let binary: Binary<'a> = resource.make_binary(env, |owned| (*owned.0).as_ref());
    binary.encode(env)
}

/// Copy `bytes` into a fresh heap binary.
pub fn copy_to_term<'a>(env: Env<'a>, bytes: &[u8]) -> Term<'a> {
    let mut bin = NewBinary::new(env, bytes.len());
    bin.as_mut_slice().copy_from_slice(bytes);
    Binary::from(bin).encode(env)
}

/// Borrowed string to binary. Large strings must be copied once into an owned buffer because
/// the borrow cannot outlive the call.
pub fn str_to_term<'a>(env: Env<'a>, s: &str) -> Term<'a> {
    if s.len() < copy_threshold() {
        copy_to_term(env, s.as_bytes())
    } else {
        to_term_bytes(env, Box::<[u8]>::from(s.as_bytes()))
    }
}

/// Loro string to binary, zero-copy for large strings (shares the `Arc`).
pub fn loro_string_to_term<'a>(env: Env<'a>, s: &LoroStringValue) -> Term<'a> {
    to_term_bytes(env, StrBytes(s.clone()))
}

/// Loro binary to binary, zero-copy for large values (shares the `Arc`).
pub fn loro_binary_to_term<'a>(env: Env<'a>, b: &LoroBinaryValue) -> Term<'a> {
    to_term_bytes(env, BinBytes(b.clone()))
}
