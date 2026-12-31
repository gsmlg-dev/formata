defmodule Formata.XML.Resource do
  @moduledoc false

  alias Formata.Error

  @max_bytes 8192

  # Call only the supplied resolver. Do not copy exception messages,
  # thrown terms or exit reasons into diagnostics.
  def request(resolver, req) do
    resolver.(req)
  rescue
    error -> {:error, error.__struct__}
  catch
    :throw, _ -> {:error, :throw}
    :exit, _ -> {:error, :exit}
  end

  # Resolve identifiers only. A relative catalog path has no implicit
  # working directory. Preserve leading .. segments for the caller.
  def resolve(base, ref) do
    with true <- is_binary(ref) and byte_size(ref) <= @max_bytes and String.valid?(ref),
         encoded <- URI.encode(ref, &(&1 in 33..126)),
         false <- Regex.match?(~r/%(?![a-fA-F0-9]{2})/, encoded),
         %{} = parts <- :uri_string.parse(encoded),
         false <- Map.has_key?(parts, :fragment),
         %{} = parent <- :uri_string.parse(base || ""),
         false <- Map.has_key?(parent, :fragment),
         uri when is_binary(uri) and byte_size(uri) <= @max_bytes <-
           merge(base, parent, encoded, parts) do
      uri
    else
      _ ->
        throw(
          {:xml_resource,
           Error.new(
             :transform,
             :invalid_location,
             "invalid XML resource URI or unsupported fragment",
             backend: __MODULE__,
             format: :xml
           )}
        )
    end
  end

  defp merge(base, parent, ref, parts) do
    cond do
      Map.has_key?(parts, :scheme) ->
        :uri_string.resolve(ref, "file:///")

      Map.has_key?(parent, :scheme) ->
        :uri_string.resolve(ref, base)

      Map.has_key?(parts, :host) or Map.has_key?(parent, :host) or
        String.starts_with?(parts.path, "/") or String.starts_with?(parent.path, "/") ->
        case :uri_string.resolve(ref, "file:" <> (base || "/")) do
          "file:" <> uri -> uri
          other -> other
        end

      parts.path == "" ->
        :uri_string.recompose(Map.merge(parent, Map.delete(parts, :path)))

      true ->
        segments = Enum.drop(String.split(parent.path, "/"), -1) ++ String.split(parts.path, "/")
        segments = if List.last(segments) in [".", ".."], do: segments ++ [""], else: segments

        reversed =
          Enum.reduce(segments, [], fn
            ".", acc -> acc
            "..", [h | t] when h != ".." -> t
            part, acc -> [part | acc]
          end)

        :uri_string.recompose(%{parts | path: relative_path(Enum.reverse(reversed))})
    end
  end

  # Removing dot segments must not turn a local catalog reference into
  # a URI with a scheme, a network authority or an absolute path.
  defp relative_path([first | _] = segments) do
    path = Enum.join(segments, "/")

    if String.contains?(first, ":") or String.starts_with?(path, "/"),
      do: "./" <> path,
      else: path
  end
end
