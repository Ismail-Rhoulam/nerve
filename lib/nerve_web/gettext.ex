defmodule NerveWeb.Gettext do
  @moduledoc """
  Internationalization with a gettext-based API. Boundary-ignored: it is a thin
  framework macro layer used across web modules.
  """
  use Gettext.Backend, otp_app: :nerve
end
