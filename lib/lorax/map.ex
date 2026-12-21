defmodule Lorax.Map do
  @moduledoc """
  A handle to a Loro map container: a last-writer-wins map from string keys to values or
  nested containers.

  Obtain one from a document (`Lorax.Doc.get_map/2`) or from another container.

  Values may be `nil`, booleans, integers, floats, strings, `{:binary, bytes}`, lists and
  maps with string keys. Reading a key that holds a nested container returns the container
  struct (`Lorax.Map`, `Lorax.List`, ...) rather than a copy of its contents.

  The struct implements `Enumerable` (as `{key, value}` pairs, taken from a snapshot) and
  the `Access` behaviour, so `map["key"]` and `Enum.map(map, ...)` work. The mapping between
  Loro and Elixir values is described in
  [How values map between Loro and Elixir](values_between_loro_and_elixir.md).

      iex> doc = Lorax.Doc.new()
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "m")
      iex> :ok = Lorax.Map.put(map, "k", [1, "two", nil])
      iex> map["k"]
      [1, "two", nil]
  """

  @behaviour Access

  alias Lorax.Native

  defstruct [:ref, :id]

  @typedoc "A handle to a map container; `:id` is the container id."
  @type t :: %__MODULE__{ref: reference(), id: String.t()}
  @typedoc "The kind of a container to create inside a map or list."
  @type container_kind :: :map | :list | :movable_list | :text | :tree | :counter
  @typedoc "Result of a function that returns a value."
  @type result(value) :: {:ok, value} | {:error, Lorax.Error.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Map<#{id}>"
  end

  defimpl Enumerable do
    def count(map), do: {:ok, Lorax.Map.size(map)}
    def member?(_map, _element), do: {:error, __MODULE__}
    def slice(_map), do: {:error, __MODULE__}

    def reduce(map, acc, fun) do
      pairs = Enum.zip(Lorax.Map.keys(map), Lorax.Map.values(map))
      Enumerable.List.reduce(pairs, acc, fun)
    end
  end

  @doc "Sets `key` to `value`."
  @spec put(t(), String.t(), term()) :: :ok | {:error, Lorax.Error.t()}
  def put(%__MODULE__{ref: ref}, key, value) when is_binary(key),
    do: unit(Native.map_put(ref, key, value))

  @doc "Like `put/3` but raises `Lorax.Error` on failure."
  @spec put!(t(), String.t(), term()) :: :ok
  def put!(map, key, value), do: bang(put(map, key, value))

  @doc "Returns the value or container at `key`, or `nil` if absent."
  @spec get(t(), String.t()) :: term()
  def get(%__MODULE__{ref: ref}, key) when is_binary(key), do: Native.map_get(ref, key)

  @doc "Returns `{:ok, value}` if `key` is present, or `:error` otherwise."
  @impl Access
  @spec fetch(t(), String.t()) :: {:ok, term()} | :error
  def fetch(%__MODULE__{ref: ref}, key) when is_binary(key) do
    if Native.map_has_key(ref, key), do: {:ok, Native.map_get(ref, key)}, else: :error
  end

  @doc "Removes `key`. Succeeds if the key is absent."
  @spec delete(t(), String.t()) :: :ok | {:error, Lorax.Error.t()}
  def delete(%__MODULE__{ref: ref}, key) when is_binary(key),
    do: unit(Native.map_delete(ref, key))

  @doc "Like `delete/2` but raises `Lorax.Error` on failure."
  @spec delete!(t(), String.t()) :: :ok
  def delete!(map, key), do: bang(delete(map, key))

  @doc """
  Creates a new container of `kind` at `key`, replacing any previous value, and returns the
  attached container struct.
  """
  @spec put_container(t(), String.t(), container_kind()) :: result(struct())
  def put_container(%__MODULE__{ref: ref}, key, kind) when is_binary(key) and is_atom(kind),
    do: Native.map_put_container(ref, key, kind)

  @doc "Like `put_container/3` but returns the container or raises `Lorax.Error`."
  @spec put_container!(t(), String.t(), container_kind()) :: struct()
  def put_container!(map, key, kind), do: bang(put_container(map, key, kind))

  @doc """
  Returns the container of `kind` at `key`, creating it if missing. Concurrent creation on
  different peers converges on a single container.
  """
  @spec get_or_create_container(t(), String.t(), container_kind()) :: result(struct())
  def get_or_create_container(%__MODULE__{ref: ref}, key, kind)
      when is_binary(key) and is_atom(kind),
      do: Native.map_get_or_create_container(ref, key, kind)

  @doc "Like `get_or_create_container/3` but returns the container or raises `Lorax.Error`."
  @spec get_or_create_container!(t(), String.t(), container_kind()) :: struct()
  def get_or_create_container!(map, key, kind), do: bang(get_or_create_container(map, key, kind))

  @doc "Returns the keys of the map."
  @spec keys(t()) :: [String.t()]
  def keys(%__MODULE__{ref: ref}), do: Native.map_keys(ref)

  @doc "Returns the values of the map, in the same order as `keys/1`. Containers are structs."
  @spec values(t()) :: [term()]
  def values(%__MODULE__{ref: ref}), do: Native.map_values(ref)

  @doc "Returns the number of entries."
  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{ref: ref}), do: Native.map_size(ref)

  @doc """
  Returns the map as an Elixir map. Nested containers appear as `{:container_id, id}`;
  use `deep_value/1` to resolve them.
  """
  @spec to_map(t()) :: %{optional(String.t()) => term()}
  def to_map(%__MODULE__{ref: ref}), do: Native.map_to_map(ref)

  @doc "Returns the map with all nested containers resolved to plain values."
  @spec deep_value(t()) :: %{optional(String.t()) => term()}
  def deep_value(%__MODULE__{ref: ref}), do: Native.map_deep_value(ref)

  @doc "Removes every entry."
  @spec clear(t()) :: :ok | {:error, Lorax.Error.t()}
  def clear(%__MODULE__{ref: ref}), do: unit(Native.map_clear(ref))

  @doc "Like `clear/1` but raises `Lorax.Error` on failure."
  @spec clear!(t()) :: :ok
  def clear!(map), do: bang(clear(map))

  @impl Access
  def get_and_update(map, key, fun) when is_binary(key) do
    current = get(map, key)

    case fun.(current) do
      {get, value} ->
        put!(map, key, value)
        {get, map}

      :pop ->
        delete!(map, key)
        {current, map}

      other ->
        raise "the given function must return a two-element tuple or :pop, got: #{inspect(other)}"
    end
  end

  @impl Access
  def pop(map, key) when is_binary(key) do
    value = get(map, key)
    delete!(map, key)
    {value, map}
  end

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
