defmodule NerveWeb.Layouts do
  @moduledoc "Root + app layouts for the operator surface."
  use NerveWeb, :html

  embed_templates "layouts/*"
end
