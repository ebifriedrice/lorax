//! LoroTree NIFs.
//!
//! A `TreeID` crosses the boundary as a `{peer, counter}` tuple, and a parent as either a
//! `TreeID` or `nil` for the root level.

use loro::{TreeID, TreeParentId};
use rustler::{Atom, Encoder, Env, ResourceArc, Term};

use crate::atoms;
use crate::binary::str_to_term;
use crate::error::{LoraxError, LoraxResult};
use crate::resources::TreeResource;
use crate::value::{container_to_term, encode_value};

mod keys {
    rustler::atoms! {
        parent,
        index,
        fractional_index,
    }
}

type Tree = ResourceArc<TreeResource>;

/// Encode a `TreeID` as `{peer, counter}`.
pub fn tree_id_to_term<'a>(env: Env<'a>, id: TreeID) -> Term<'a> {
    (id.peer, id.counter).encode(env)
}

/// Decode `{peer, counter}` into a `TreeID`.
pub fn term_to_tree_id(term: Term) -> LoraxResult<TreeID> {
    let (peer, counter): (u64, i32) = term
        .decode()
        .map_err(|_| LoraxError::invalid_argument("tree id must be a {peer, counter} tuple"))?;
    Ok(TreeID::new(peer, counter))
}

/// Decode a parent: `nil` is the root level, otherwise a tree id.
fn term_to_parent(term: Term) -> LoraxResult<TreeParentId> {
    if term == atoms::nil().to_term(term.get_env()) {
        Ok(TreeParentId::Root)
    } else {
        Ok(TreeParentId::Node(term_to_tree_id(term)?))
    }
}

fn parent_to_term<'a>(env: Env<'a>, parent: &TreeParentId) -> Term<'a> {
    match parent {
        TreeParentId::Node(id) => tree_id_to_term(env, *id),
        TreeParentId::Root => atoms::nil().to_term(env),
        TreeParentId::Deleted => atoms::deleted().to_term(env),
        TreeParentId::Unexist => atoms::nil().to_term(env),
    }
}

fn ids_to_term<'a>(env: Env<'a>, ids: Vec<TreeID>) -> Term<'a> {
    let terms: Vec<Term<'a>> = ids.into_iter().map(|id| tree_id_to_term(env, id)).collect();
    terms.encode(env)
}

#[rustler::nif]
fn tree_create(tree: Tree, parent: Term) -> LoraxResult<TreeIdOut> {
    Ok(TreeIdOut(tree.0.create(term_to_parent(parent)?)?))
}

/// Wrapper so ids can be returned from a NIF without an `Env`.
pub struct TreeIdOut(TreeID);

impl Encoder for TreeIdOut {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        tree_id_to_term(env, self.0)
    }
}

#[rustler::nif]
fn tree_create_at(tree: Tree, parent: Term, index: usize) -> LoraxResult<TreeIdOut> {
    Ok(TreeIdOut(tree.0.create_at(term_to_parent(parent)?, index)?))
}

#[rustler::nif]
fn tree_move(tree: Tree, target: Term, parent: Term) -> LoraxResult<Atom> {
    tree.0
        .mov(term_to_tree_id(target)?, term_to_parent(parent)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn tree_move_to(tree: Tree, target: Term, parent: Term, index: usize) -> LoraxResult<Atom> {
    tree.0
        .mov_to(term_to_tree_id(target)?, term_to_parent(parent)?, index)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn tree_move_before(tree: Tree, target: Term, before: Term) -> LoraxResult<Atom> {
    tree.0
        .mov_before(term_to_tree_id(target)?, term_to_tree_id(before)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn tree_move_after(tree: Tree, target: Term, after: Term) -> LoraxResult<Atom> {
    tree.0
        .mov_after(term_to_tree_id(target)?, term_to_tree_id(after)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn tree_delete(tree: Tree, target: Term) -> LoraxResult<Atom> {
    tree.0.delete(term_to_tree_id(target)?)?;
    Ok(atoms::ok())
}

#[rustler::nif]
fn tree_meta<'a>(env: Env<'a>, tree: Tree, target: Term) -> LoraxResult<Term<'a>> {
    let map = tree.0.get_meta(term_to_tree_id(target)?)?;
    Ok(container_to_term(env, &loro::Container::Map(map)))
}

#[rustler::nif]
fn tree_parent<'a>(env: Env<'a>, tree: Tree, target: Term) -> LoraxResult<Term<'a>> {
    let id = term_to_tree_id(target)?;
    match tree.0.parent(id) {
        Some(parent) => Ok(parent_to_term(env, &parent)),
        None => Err(LoraxError::not_found(format!(
            "tree node {id} does not exist"
        ))),
    }
}

#[rustler::nif]
fn tree_children<'a>(env: Env<'a>, tree: Tree, parent: Term) -> LoraxResult<Term<'a>> {
    match tree.0.children(term_to_parent(parent)?) {
        Some(ids) => Ok(ids_to_term(env, ids)),
        None => Err(LoraxError::not_found("tree node does not exist")),
    }
}

#[rustler::nif]
fn tree_roots<'a>(env: Env<'a>, tree: Tree) -> Term<'a> {
    ids_to_term(env, tree.0.roots())
}

#[rustler::nif]
fn tree_children_num(tree: Tree, parent: Term) -> LoraxResult<usize> {
    tree.0
        .children_num(term_to_parent(parent)?)
        .ok_or_else(|| LoraxError::not_found("tree node does not exist"))
}

#[rustler::nif]
fn tree_contains(tree: Tree, target: Term) -> LoraxResult<bool> {
    Ok(tree.0.contains(term_to_tree_id(target)?))
}

#[rustler::nif]
fn tree_is_deleted(tree: Tree, target: Term) -> LoraxResult<bool> {
    Ok(tree.0.is_node_deleted(&term_to_tree_id(target)?)?)
}

#[rustler::nif]
fn tree_nodes<'a>(env: Env<'a>, tree: Tree) -> LoraxResult<Term<'a>> {
    let nodes = tree.0.get_nodes(false);
    let keys = [
        atoms::id().to_term(env),
        keys::parent().to_term(env),
        keys::index().to_term(env),
        keys::fractional_index().to_term(env),
    ];
    let terms: Vec<Term<'a>> = nodes
        .iter()
        .map(|node| {
            let values = [
                tree_id_to_term(env, node.id),
                parent_to_term(env, &node.parent),
                node.index.encode(env),
                str_to_term(env, &node.fractional_index.to_string()),
            ];
            Term::map_from_term_arrays(env, &keys, &values).expect("distinct node keys")
        })
        .collect();
    Ok(terms.encode(env))
}

#[rustler::nif]
fn tree_enable_fractional_index(tree: Tree, jitter: u8) -> Atom {
    tree.0.enable_fractional_index(jitter);
    atoms::ok()
}

#[rustler::nif]
fn tree_disable_fractional_index(tree: Tree) -> Atom {
    tree.0.disable_fractional_index();
    atoms::ok()
}

#[rustler::nif]
fn tree_fractional_index<'a>(env: Env<'a>, tree: Tree, target: Term) -> LoraxResult<Term<'a>> {
    Ok(match tree.0.fractional_index(term_to_tree_id(target)?) {
        Some(s) => str_to_term(env, &s),
        None => atoms::nil().to_term(env),
    })
}

#[rustler::nif]
fn tree_deep_value<'a>(env: Env<'a>, tree: Tree) -> Term<'a> {
    encode_value(env, &tree.0.get_value_with_meta())
}
