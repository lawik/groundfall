defmodule GroundfallWeb.AshJsonApiRouter do
  @moduledoc "JSON:API for the control plane, mounted under `/api/json`."

  use AshJsonApi.Router, domains: [Module.concat(["Groundfall.Control"])], open_api: "/open_api"
end
