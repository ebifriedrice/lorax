//! Resource wrappers for every Loro handle.

use std::panic::{RefUnwindSafe, UnwindSafe};
use std::sync::Mutex;

use loro::awareness::EphemeralStore;
use loro::{LoroCounter, LoroDoc, LoroList, LoroMap, LoroMovableList, LoroText, LoroTree};
use loro::{Subscription, UndoManager};
use rustler::{Env, LocalPid, Monitor, Resource};

pub struct DocResource(pub LoroDoc);
pub struct MapResource(pub LoroMap);
pub struct ListResource(pub LoroList);
pub struct MovableListResource(pub LoroMovableList);
pub struct TextResource(pub LoroText);
pub struct TreeResource(pub LoroTree);
pub struct CounterResource(pub LoroCounter);
pub struct UndoResource(pub Mutex<UndoManager>);
pub struct EphemeralResource(pub EphemeralStore);
pub struct SubscriptionResource {
    pub id: u64,
    pub subscription: Mutex<Option<Subscription>>,
    pub monitor: Mutex<Option<Monitor>>,
}

#[rustler::resource_impl]
impl Resource for DocResource {}
#[rustler::resource_impl]
impl Resource for MapResource {}
#[rustler::resource_impl]
impl Resource for ListResource {}
#[rustler::resource_impl]
impl Resource for MovableListResource {}
#[rustler::resource_impl]
impl Resource for TextResource {}
#[rustler::resource_impl]
impl Resource for TreeResource {}
#[rustler::resource_impl]
impl Resource for CounterResource {}
#[rustler::resource_impl]
impl Resource for UndoResource {}
#[rustler::resource_impl]
impl Resource for EphemeralResource {}
#[rustler::resource_impl]
impl Resource for SubscriptionResource {
    const IMPLEMENTS_DOWN: bool = true;

    fn down<'a>(&'a self, _env: Env<'a>, _pid: LocalPid, _monitor: Monitor) {
        crate::events::release(self);
    }
}

// Loro handles contain interior mutability, which keeps the compiler from deriving the unwind
// markers that rustler requires of NIF argument and return types. Panics are caught at the NIF
// boundary and the handles stay usable afterwards, so the markers are asserted here.
macro_rules! assert_unwind_safe {
    ($($t:ty),* $(,)?) => {
        $(
            impl UnwindSafe for $t {}
            impl RefUnwindSafe for $t {}
        )*
    };
}

assert_unwind_safe!(
    DocResource,
    MapResource,
    ListResource,
    MovableListResource,
    TextResource,
    TreeResource,
    CounterResource,
    UndoResource,
    EphemeralResource,
    SubscriptionResource,
);
