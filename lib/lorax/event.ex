defmodule Lorax.Event do
  @moduledoc """
  A batch of changes delivered to a subscriber of `Lorax.Events.subscribe/2`.

  Subscribers receive `{:lorax_event, subscription_id, %Lorax.Event{}}` messages for as long as
  the subscription lives, which is until `Lorax.Events.unsubscribe/1` or the receiver's exit.

    * `:by` - what triggered the event: `:local` (a commit), `:import` or `:checkout`.
    * `:origin` - the origin string given to `Lorax.Doc.commit/2` or `Lorax.Doc.import/3`.
    * `:current_target` - the container id the subscription is attached to, or `nil` for a
      root subscription.
    * `:events` - one entry per changed container, `%{target: id, path: path, diff: diff}`.
      `path` lists map keys, list indexes and `{peer, counter}` tree node ids leading to the
      container.

  Diffs are tagged tuples, identical to those returned by `Lorax.Doc.diff/3`:

    * `{:text, [%{insert: s} | %{retain: n} | %{delete: n}]}`; insert and retain items carry
      `attributes: map` only when there are attributes.
    * `{:list, [%{insert: [value], move: boolean} | %{retain: n} | %{delete: n}]}` (also used
      for movable lists).
    * `{:map, %{key => value | :deleted}}`
    * `{:tree, [item]}` where each item has `action: :create | :move | :delete` and
      `target: {peer, counter}`, plus `parent`, `index` and `position` (the fractional index
      as a binary) for creates and moves, and `old_parent` and `old_index` for moves and
      deletes. Parents are `{peer, counter}`, `nil` for the root level, `:deleted`, or
      `:unexist` for a parent that never existed.
    * `{:counter, float}`
    * `:unknown`

  Values that are containers arrive as container structs such as `%Lorax.Map{}`.
  """

  defstruct [:by, :origin, :current_target, events: []]

  @type path_item :: String.t() | non_neg_integer() | {non_neg_integer(), integer()}
  @type tree_parent :: {non_neg_integer(), integer()} | nil | :deleted | :unexist
  @type text_item ::
          %{required(:insert) => String.t(), optional(:attributes) => map()}
          | %{required(:retain) => non_neg_integer(), optional(:attributes) => map()}
          | %{delete: non_neg_integer()}
  @type list_item ::
          %{insert: [term()], move: boolean()}
          | %{retain: non_neg_integer()}
          | %{delete: non_neg_integer()}
  @type tree_item :: %{
          required(:action) => :create | :move | :delete,
          required(:target) => {non_neg_integer(), integer()},
          optional(:parent) => tree_parent(),
          optional(:index) => non_neg_integer(),
          optional(:position) => binary(),
          optional(:old_parent) => tree_parent(),
          optional(:old_index) => non_neg_integer()
        }
  @type diff ::
          {:text, [text_item()]}
          | {:list, [list_item()]}
          | {:map, %{String.t() => term()}}
          | {:tree, [tree_item()]}
          | {:counter, float()}
          | :unknown
  @type container_event :: %{target: String.t(), path: [path_item()], diff: diff()}

  @type t :: %__MODULE__{
          by: :local | :import | :checkout,
          origin: String.t(),
          current_target: String.t() | nil,
          events: [container_event()]
        }
end
