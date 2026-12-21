//! Shared atoms.

rustler::atoms! {
    ok,
    error,
    nil,
    true_ = "true",
    false_ = "false",
    binary,
    container_id,
    deleted,

    struct_ = "__struct__",
    exception = "__exception__",
    kind,
    message,
    ref_ = "ref",
    id,

    lorax_map = "Elixir.Lorax.Map",
    lorax_list = "Elixir.Lorax.List",
    lorax_movable_list = "Elixir.Lorax.MovableList",
    lorax_text = "Elixir.Lorax.Text",
    lorax_tree = "Elixir.Lorax.Tree",
    lorax_counter = "Elixir.Lorax.Counter",
    lorax_error = "Elixir.Lorax.Error",

    success,
    pending,
    snapshot,
    updates,
    shallow_snapshot,
    state_only,
    snapshot_at,
    updates_in_range,

    origin,
    message_opt = "message",
    timestamp,
    peer_id,
}
