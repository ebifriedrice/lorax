defmodule Lorax.Event do
  @moduledoc """
  A batch of changes delivered in a `{:lorax_event, subscription_id, %Lorax.Event{}}` message.

  See `Lorax.Events` for how messages are produced and delivered.

  ## Fields

    * `:by` - what triggered the event: `:local` (a commit), `:import` or `:checkout`.
    * `:origin` - the origin string given to `Lorax.Doc.commit/2` or `Lorax.Doc.import/3`.
    * `:current_target` - the container id the subscription is attached to, or `nil` for a
      document subscription.
    * `:events` - one `t:container_event/0` per changed container.

  ## Diffs

  The `:diff` of a container event is one of the following. The same shapes are returned by
  `Lorax.Doc.diff/3`.

  | Diff                                   | Container                         | Items                                               |
  | -------------------------------------- | --------------------------------- | --------------------------------------------------- |
  | `{:text, [text_item]}`             | `Lorax.Text`                      | `%{insert: s}`, `%{retain: n}`, `%{delete: n}`; `:attributes` only when non-empty |
  | `{:list, [list_item]}`             | `Lorax.List`, `Lorax.MovableList` | `%{insert: [value], move: boolean}`, `%{retain: n}`, `%{delete: n}` |
  | `{:map, %{key => value \| :deleted}}`  | `Lorax.Map`                       | changed keys; deleted keys map to `:deleted`        |
  | `{:tree, [tree_item]}`             | `Lorax.Tree`                      | create, move and delete operations                  |
  | `{:counter, float}`                    | `Lorax.Counter`                   | the change of the counter                           |
  | `:unknown`                             | any                               | a change of unknown shape                           |

  Values that are containers arrive as container structs such as `%Lorax.Map{}`. Counts of
  `retain` and `delete` are in code points for text and elements for lists. A tree item
  carries `:action`, `:target` and, for creates and moves, `:parent`, `:index` and `:position`
  (the fractional index as a binary); moves and deletes also carry `:old_parent` and
  `:old_index`.
  """

  defstruct [:by, :origin, :current_target, events: []]

  @typedoc "One step of a path to a container: a map key, a list index or a tree node id."
  @type path_item :: String.t() | non_neg_integer() | {non_neg_integer(), integer()}
  @typedoc "A tree parent: a node id, `nil` for the root level, `:deleted`, or `:unexist`."
  @type tree_parent :: {non_neg_integer(), integer()} | nil | :deleted | :unexist
  @typedoc "An item of a text delta."
  @type text_item ::
          %{required(:insert) => String.t(), optional(:attributes) => map()}
          | %{required(:retain) => non_neg_integer(), optional(:attributes) => map()}
          | %{delete: non_neg_integer()}
  @typedoc "An item of a list delta."
  @type list_item ::
          %{insert: [term()], move: boolean()}
          | %{retain: non_neg_integer()}
          | %{delete: non_neg_integer()}
  @typedoc "One tree operation inside a `{:tree, items}` diff."
  @type tree_item :: %{
          required(:action) => :create | :move | :delete,
          required(:target) => {non_neg_integer(), integer()},
          optional(:parent) => tree_parent(),
          optional(:index) => non_neg_integer(),
          optional(:position) => binary(),
          optional(:old_parent) => tree_parent(),
          optional(:old_index) => non_neg_integer()
        }
  @typedoc "The change of one container, tagged by the container kind."
  @type diff ::
          {:text, [text_item()]}
          | {:list, [list_item()]}
          | {:map, %{String.t() => term()}}
          | {:tree, [tree_item()]}
          | {:counter, float()}
          | :unknown
  @typedoc "The change of one container: its id, its path from the root and its diff."
  @type container_event :: %{target: String.t(), path: [path_item()], diff: diff()}

  @typedoc "An event message payload."
  @type t :: %__MODULE__{
          by: :local | :import | :checkout,
          origin: String.t(),
          current_target: String.t() | nil,
          events: [container_event()]
        }
end
