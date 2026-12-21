defmodule Lorax.Event do
  @moduledoc """
  A batch of changes delivered to a subscriber of `Lorax.Events.subscribe/2`.

  Subscribers receive `{:lorax_event, subscription_id, %Lorax.Event{}}` messages.

    * `:by` - what triggered the event: `:local` (a commit), `:import` or `:checkout`.
    * `:origin` - the origin string given to `Lorax.Doc.commit/2` or `Lorax.Doc.import/3`.
    * `:current_target` - the container id the subscription is attached to, or `nil` for a
      root subscription.
    * `:events` - one entry per changed container, `%{target: id, path: path, diff: diff}`.
      `path` lists map keys, list indexes and `{peer, counter}` tree node ids leading to the
      container.

  Diffs are tagged tuples:

    * `{:text, [%{insert: s} | %{insert: s, attributes: map} | %{retain: n} | %{retain: n, attributes: map} | %{delete: n}]}`
    * `{:list, [%{insert: [value]} | %{retain: n} | %{delete: n}]}` (also used for movable lists)
    * `{:map, %{key => value | :deleted}}`
    * `{:tree, [%{action: :create | :move | :delete, target: {peer, counter}, ...}]}` with
      `:parent` and `:index` for creates and moves, and `:old_parent` and `:old_index` for
      moves and deletes; parents are `{peer, counter}`, `nil` for the root or `:deleted`.
    * `{:counter, float}`

  Values that are containers arrive as container structs such as `%Lorax.Map{}`.
  """

  defstruct [:by, :origin, :current_target, events: []]

  @type path_item :: String.t() | non_neg_integer() | {non_neg_integer(), integer()}
  @type diff :: {:text | :list | :map | :tree | :counter | :unknown, term()}
  @type container_event :: %{target: String.t(), path: [path_item()], diff: diff()}

  @type t :: %__MODULE__{
          by: :local | :import | :checkout,
          origin: String.t(),
          current_target: String.t() | nil,
          events: [container_event()]
        }
end
