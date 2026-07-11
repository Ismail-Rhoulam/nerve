defmodule Nerve do
  @moduledoc """
  Nerve core boundary root — the signal-based revenue-intelligence monolith.

  This module is the top of the `Nerve.*` namespace and the `boundary` core root.
  Each Phoenix context (`Nerve.Tenancy`, `Nerve.Prospects`, `Nerve.Events`, …)
  declares its own `use Boundary, type: :strict` block, carving its sub-namespace
  out of this root and listing exactly the contexts it may call. Cross-context
  reach-ins become compile errors (see skill `nerve-context-boundaries`, .docs/02).

  Shared, dependency-free utilities (e.g. `Nerve.Crypto`) live directly under this
  root and are exported here for any context to use.
  """
  # The core root exports its shared utilities AND its context sub-boundaries, so
  # the web tree (NerveWeb) and the OTP root (Nerve.Application) can depend on
  # `Nerve` and reach exactly these contexts — context↔context calls are still
  # governed by each context's own `deps`.
  use Boundary,
    deps: [],
    exports: [
      Crypto,
      Vault,
      EncryptedBinary,
      Repo,
      Tenancy,
      Accounts,
      Prospects,
      Events,
      PIIGate,
      Scoring,
      Outreach,
      LLM,
      Pilot,
      Scheduler,
      BrowserOps,
      Workflows,
      Targeting,
      Discovery,
      LinkedIn,
      Campaigns,
      ActionAttempts,
      Conversations,
      Handoffs,
      Notifications,
      Inbox
    ]
end
