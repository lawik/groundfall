defmodule GroundfallWeb.RequireMcpRecordKey do
  @moduledoc """
  Marks the record-addressing key of an MCP tool as required.

  ash_ai builds an update/destroy tool's schema with only `input` in the
  top-level `required` list. The key naming *which* record to act on -
  `name`, for every resource here - is offered as a sibling property but
  never marked mandatory, because
  `AshAi.Tool.Schema.add_action_specific_properties/5` merges it in after
  `required` has already been computed from the input properties alone.

  So `stop_vm` advertises that `{"input": {"mode": "force"}}` is a complete
  call. It isn't: with no name the filter degenerates to `name == nil`,
  matches nothing, and the tool fails with "could not be found" - which
  reads to an agent as a missing VM rather than as its own malformed call.
  Harmless, but it sends them looking in the wrong place.

  This rewrites `tools/list` responses so a schema offering a top-level
  `name` also requires it. Drop this plug once ash_ai marks identity keys
  required (it is > 0.8.2 that would carry the fix).
  """

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    Plug.Conn.register_before_send(conn, &patch_response/1)
  end

  defp patch_response(conn) do
    with true <- json?(conn),
         {:ok, body} <- Jason.decode(conn.resp_body),
         %{"result" => %{"tools" => tools}} when is_list(tools) <- body do
      patched = put_in(body["result"]["tools"], Enum.map(tools, &require_record_key/1))
      %{conn | resp_body: Jason.encode!(patched)}
    else
      _ -> conn
    end
  end

  # The MCP transport also speaks SSE, whose body is a stream of framed
  # events rather than one JSON document; leave those alone.
  defp json?(conn) do
    is_binary(conn.resp_body) and
      conn |> Plug.Conn.get_resp_header("content-type") |> Enum.any?(&(&1 =~ "application/json"))
  end

  defp require_record_key(%{"inputSchema" => schema} = tool) do
    required = schema["required"] || []

    if is_map(schema["properties"]) and Map.has_key?(schema["properties"], "name") and
         "name" not in required do
      %{tool | "inputSchema" => Map.put(schema, "required", required ++ ["name"])}
    else
      tool
    end
  end

  defp require_record_key(tool), do: tool
end
