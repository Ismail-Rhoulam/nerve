defmodule Nerve.DemoDataSeed do
  @moduledoc false

  import Ecto.Query

  alias Nerve.{
    Accounts,
    Events,
    LinkedInAccounts,
    Outreach,
    Prospects,
    Repo,
    Targeting,
    Tenancy
  }

  alias Nerve.Accounts.User
  alias Nerve.Outreach.Draft
  alias Nerve.Prospects.Prospect
  alias Nerve.Scheduler.Counters
  alias Nerve.Workflows.State

  @team [
    %{email: "sdr@pilot.test", password: "change-me-sdr-pass", role: "operator"},
    %{email: "revops@pilot.test", password: "change-me-revops-pass", role: "admin"}
  ]

  @icp %{
    name: "B2B SaaS revenue leaders - active intent",
    daily_source_cap: 18,
    targeting: %{
      "titles" => ["VP Revenue", "Head of Growth", "Revenue Operations", "Sales Ops"],
      "seniority" => "director_plus",
      "company_size_bands" => ["51-200", "201-1000"],
      "industries" => ["b2b_saas", "fintech", "marketplace"],
      "geos" => ["emea", "north_america"],
      "languages" => ["en", "fr"]
    },
    signals: %{
      "post_urls" => [
        "https://www.linkedin.com/feed/update/demo-sales-intent-001",
        "https://www.linkedin.com/feed/update/demo-revops-thread-002"
      ],
      "account_urls" => [
        "https://www.linkedin.com/company/demo-atlas-cloud",
        "https://www.linkedin.com/company/demo-northstar-analytics"
      ],
      "topics" => ["pipeline generation", "sales automation", "linkedin outbound"],
      "intent_triggers" => [
        "commented_on_competitor_post",
        "liked_pricing_post",
        "viewed_profile_after_engagement"
      ]
    }
  }

  defp prospects do
    [
      %{
        key: "sofia",
        attrs: %{
          full_name: "Sofia Benali",
          linkedin_url: "https://www.linkedin.com/in/demo-sofia-benali-nerve/",
          email: "sofia.benali@example.com",
          company_name: "Atlas Cloud",
          title: "VP Revenue Operations",
          fit_features: %{
            "seniority" => "executive",
            "signal_type" => "competitor_engagement",
            "source_band" => "competitor_post",
            "discovery_reason" => "active_buying_signal"
          },
          source_payload:
            source_payload(
              "linkedin",
              "commented_on_competitor_post",
              "competitor_post",
              "active_buying_signal"
            )
        },
        score: %{fit_score: 91, fit_band: "priority", warmth_score: 76},
        lifecycle: %{
          status: "warm",
          connected: true,
          connection_sent_days_ago: 9,
          last_event_days_ago: 1
        },
        fit_payload:
          fit_payload("80-100", "priority", "high", "high", "high", "medium", "high", "high"),
        events: [
          event("connection_sent", 9, %{
            "direction" => "outbound",
            "employee_count" => "201-1000",
            "industry_band" => "b2b_saas",
            "connection_degree" => "second",
            "note_present" => "yes"
          }),
          event("connection_accepted", 6, %{
            "direction" => "inbound",
            "employee_count" => "201-1000",
            "industry_band" => "b2b_saas",
            "connection_degree" => "second",
            "days_since_connection_sent" => "2-7d"
          }),
          event("profile_view_received", 2, %{
            "direction" => "inbound",
            "viewer_degree" => "second"
          }),
          event("warmth_threshold_crossed", 1, warmth_payload("60-79", true, true))
        ],
        workflow: %{
          stage: "outreach",
          paused: true,
          paused_reason: "awaiting_message_approval",
          next_action_at: nil
        },
        workflow_events: [
          workflow_event("workflow_started", 8, "follow", "running"),
          workflow_event("workflow_paused", 1, "outreach", "paused", "awaiting_message_approval")
        ],
        draft: %{
          kind: "message",
          body:
            "Hi Sofia - noticed Atlas Cloud is hiring around revenue operations while your team is discussing pipeline quality. Nerve helps teams turn LinkedIn intent signals into prioritized, human-approved outreach. Worth comparing notes next week?"
        }
      },
      %{
        key: "marc",
        attrs: %{
          full_name: "Marc Dubois",
          linkedin_url: "https://www.linkedin.com/in/demo-marc-dubois-nerve/",
          email: "marc.dubois@example.com",
          company_name: "Northstar Analytics",
          title: "Head of Growth",
          fit_features: %{
            "seniority" => "director",
            "signal_type" => "pricing_post_engagement",
            "source_band" => "topic_thread",
            "discovery_reason" => "growth_stack_research"
          },
          source_payload:
            source_payload(
              "linkedin",
              "liked_pricing_post",
              "topic_thread",
              "growth_stack_research"
            )
        },
        score: %{fit_score: 86, fit_band: "priority", warmth_score: 58},
        lifecycle: %{
          status: "warm",
          connected: true,
          connection_sent_days_ago: 13,
          last_event_days_ago: 2
        },
        fit_payload:
          fit_payload("80-100", "priority", "high", "medium", "high", "high", "medium", "high"),
        events: [
          event("connection_sent", 13, %{
            "direction" => "outbound",
            "employee_count" => "51-200",
            "industry_band" => "b2b_saas",
            "connection_degree" => "second",
            "note_present" => "yes"
          }),
          event("connection_accepted", 10, %{
            "direction" => "inbound",
            "employee_count" => "51-200",
            "industry_band" => "b2b_saas",
            "connection_degree" => "second",
            "days_since_connection_sent" => "2-7d"
          }),
          event("post_liked", 3, %{
            "direction" => "inbound",
            "content_type" => "pricing_discussion",
            "days_since_post" => "2-7d"
          }),
          event("warmth_threshold_crossed", 2, warmth_payload("40-59", true, false))
        ],
        draft: %{
          kind: "comment",
          context_ref: "https://www.linkedin.com/feed/update/demo-revops-thread-002",
          body:
            "Strong point on quality over volume. The teams getting this right usually separate Fit from Warmth before they spend any outbound action."
        }
      },
      %{
        key: "lina",
        attrs: %{
          full_name: "Lina Haddad",
          linkedin_url: "https://www.linkedin.com/in/demo-lina-haddad-nerve/",
          email: "lina.haddad@example.com",
          company_name: "ScaleDesk",
          title: "Founder and CEO",
          fit_features: %{
            "seniority" => "founder",
            "signal_type" => "hiring_post",
            "source_band" => "company_page",
            "discovery_reason" => "building_sales_team"
          },
          source_payload:
            source_payload("linkedin", "hiring_post", "company_page", "building_sales_team")
        },
        score: %{fit_score: 82, fit_band: "priority", warmth_score: 22},
        lifecycle: %{
          status: "engaging",
          connected: false,
          connection_sent_days_ago: 2,
          last_event_days_ago: 2
        },
        fit_payload:
          fit_payload(
            "80-100",
            "priority",
            "high",
            "medium",
            "medium",
            "high",
            "medium",
            "medium"
          ),
        events: [
          event("followed", 4, %{"direction" => "outbound", "follow_target" => "profile"}),
          event("connection_sent", 2, %{
            "direction" => "outbound",
            "employee_count" => "51-200",
            "industry_band" => "b2b_saas",
            "connection_degree" => "second",
            "note_present" => "yes"
          })
        ],
        workflow: %{
          stage: "connect",
          paused: false,
          paused_reason: nil,
          next_action_days_from_now: 3
        },
        workflow_events: [workflow_event("workflow_started", 4, "follow", "running")]
      },
      %{
        key: "daniel",
        attrs: %{
          full_name: "Daniel Park",
          linkedin_url: "https://www.linkedin.com/in/demo-daniel-park-nerve/",
          email: "daniel.park@example.com",
          company_name: "FinOpsWorks",
          title: "Chief Technology Officer",
          fit_features: %{
            "seniority" => "executive",
            "signal_type" => "tool_comparison",
            "source_band" => "comment_thread",
            "discovery_reason" => "operations_problem"
          },
          source_payload:
            source_payload(
              "linkedin",
              "commented_on_tool_comparison",
              "comment_thread",
              "operations_problem"
            )
        },
        score: %{fit_score: 74, fit_band: "standard", warmth_score: 18},
        lifecycle: %{
          status: "qualified",
          connected: false,
          connection_sent_days_ago: nil,
          last_event_days_ago: 6
        },
        fit_payload:
          fit_payload(
            "60-79",
            "standard",
            "medium",
            "medium",
            "high",
            "medium",
            "medium",
            "medium"
          ),
        events: [
          event("profile_view_received", 6, %{
            "direction" => "inbound",
            "viewer_degree" => "third"
          })
        ]
      },
      %{
        key: "priya",
        attrs: %{
          full_name: "Priya Raman",
          linkedin_url: "https://www.linkedin.com/in/demo-priya-raman-nerve/",
          email: "priya.raman@example.com",
          company_name: "LoopHealth",
          title: "Director of Customer Success",
          fit_features: %{
            "seniority" => "director",
            "signal_type" => "profile_view",
            "source_band" => "profile_visit",
            "discovery_reason" => "adjacent_revenue_owner"
          },
          source_payload:
            source_payload("linkedin", "profile_view", "profile_visit", "adjacent_revenue_owner")
        },
        score: %{fit_score: 63, fit_band: "standard", warmth_score: 31},
        lifecycle: %{
          status: "warm",
          connected: true,
          connection_sent_days_ago: 18,
          last_event_days_ago: 4
        },
        fit_payload:
          fit_payload("60-79", "standard", "medium", "medium", "medium", "high", "low", "medium"),
        events: [
          event("connection_accepted", 14, %{
            "direction" => "inbound",
            "employee_count" => "201-1000",
            "industry_band" => "healthtech",
            "connection_degree" => "second",
            "days_since_connection_sent" => "2-7d"
          }),
          event("profile_view_received", 4, %{
            "direction" => "inbound",
            "viewer_degree" => "second"
          })
        ],
        workflow: %{
          stage: "wait_warmth",
          paused: false,
          paused_reason: nil,
          next_action_days_from_now: 1
        }
      },
      %{
        key: "carlos",
        attrs: %{
          full_name: "Carlos Rivera",
          linkedin_url: "https://www.linkedin.com/in/demo-carlos-rivera-nerve/",
          email: "carlos.rivera@example.com",
          company_name: "Mosaic CRM",
          title: "Sales Operations Manager",
          fit_features: %{
            "seniority" => "manager",
            "signal_type" => "webinar_attendance",
            "source_band" => "event_attendee",
            "discovery_reason" => "sales_stack_interest"
          },
          source_payload:
            source_payload(
              "linkedin",
              "webinar_attendance",
              "event_attendee",
              "sales_stack_interest"
            )
        },
        score: %{fit_score: 68, fit_band: "standard", warmth_score: 12},
        lifecycle: %{
          status: "suspect",
          connected: false,
          connection_sent_days_ago: nil,
          last_event_days_ago: 9
        },
        fit_payload:
          fit_payload(
            "60-79",
            "standard",
            "medium",
            "medium",
            "medium",
            "medium",
            "low",
            "medium"
          ),
        events: []
      },
      %{
        key: "emma",
        attrs: %{
          full_name: "Emma Chen",
          linkedin_url: "https://www.linkedin.com/in/demo-emma-chen-nerve/",
          email: "emma.chen@example.com",
          company_name: "Bright Studio",
          title: "Brand Designer",
          fit_features: %{
            "seniority" => "individual_contributor",
            "signal_type" => "generic_like",
            "source_band" => "broad_topic",
            "discovery_reason" => "weak_role_fit"
          },
          source_payload:
            source_payload("linkedin", "generic_like", "broad_topic", "weak_role_fit")
        },
        score: %{fit_score: 34, fit_band: "discard", warmth_score: 44},
        lifecycle: %{
          status: "suspect",
          connected: false,
          connection_sent_days_ago: nil,
          last_event_days_ago: 1
        },
        fit_payload:
          fit_payload("0-39", "discard", "none", "low", "low", "medium", "medium", "low"),
        events: [
          event("post_liked", 1, %{
            "direction" => "inbound",
            "content_type" => "brand_post",
            "days_since_post" => "0-1d"
          })
        ]
      },
      %{
        key: "omar",
        attrs: %{
          full_name: "Omar Nasser",
          linkedin_url: "https://www.linkedin.com/in/demo-omar-nasser-nerve/",
          email: "omar.nasser@example.com",
          company_name: "MarketPulse",
          title: "Chief Operating Officer",
          external_crm_ref: "HUB-DEMO-1007",
          fit_features: %{
            "seniority" => "executive",
            "signal_type" => "buying_intent_reply",
            "source_band" => "message_reply",
            "discovery_reason" => "requested_demo"
          },
          source_payload:
            source_payload("linkedin", "buying_intent_reply", "message_reply", "requested_demo")
        },
        score: %{fit_score: 88, fit_band: "priority", warmth_score: 92},
        lifecycle: %{
          status: "sql",
          connected: true,
          connection_sent_days_ago: 24,
          last_event_days_ago: 1
        },
        fit_payload:
          fit_payload("80-100", "priority", "high", "high", "high", "high", "high", "high"),
        events: [
          event("message_sent", 5, %{
            "direction" => "outbound",
            "language" => "en",
            "formality" => "professional",
            "has_question" => "yes",
            "cta_type" => "soft_meeting",
            "days_since_connection_accepted" => "8-30d"
          }),
          event("message_replied", 1, %{
            "direction" => "inbound",
            "reply_sentiment_band" => "positive",
            "days_since_message_sent" => "2-7d"
          }),
          event("reply_classified", 1, %{
            "classification" => "buying_intent",
            "reply_class" => "buying_intent",
            "buying_intent" => "yes",
            "confidence_band" => "high"
          }),
          event("sql_handoff", 1, %{
            "direction" => "inbound",
            "handoff_reason" => "requested_demo",
            "days_since_first_touch" => "8-30d"
          })
        ],
        workflow: %{
          stage: "sql",
          paused: true,
          paused_reason: "sql_handoff",
          next_action_at: nil
        }
      },
      %{
        key: "chloe",
        attrs: %{
          full_name: "Chloe Martin",
          linkedin_url: "https://www.linkedin.com/in/demo-chloe-martin-nerve/",
          email: "chloe.martin@example.com",
          company_name: "Pulseboard",
          title: "VP Marketing",
          fit_features: %{
            "seniority" => "executive",
            "signal_type" => "campaign_research",
            "source_band" => "account_page",
            "discovery_reason" => "no_reply_after_sequence"
          },
          source_payload:
            source_payload(
              "linkedin",
              "campaign_research",
              "account_page",
              "no_reply_after_sequence"
            )
        },
        score: %{fit_score: 71, fit_band: "standard", warmth_score: 0},
        lifecycle: %{
          status: "frozen",
          connected: true,
          connection_sent_days_ago: 50,
          last_event_days_ago: 32
        },
        fit_payload:
          fit_payload("60-79", "standard", "medium", "medium", "medium", "medium", "low", "low"),
        events: [
          event("message_sent", 38, %{
            "direction" => "outbound",
            "language" => "en",
            "formality" => "professional",
            "has_question" => "yes",
            "cta_type" => "soft_meeting",
            "days_since_connection_accepted" => "31-90d"
          }),
          event("workflow_frozen", 32, %{
            "source" => "operator_queue",
            "stage" => "frozen",
            "workflow_status" => "frozen",
            "pause_reason" => "operator_freeze"
          })
        ],
        workflow: %{
          stage: "frozen",
          paused: true,
          paused_reason: "operator_freeze",
          next_action_at: nil
        }
      }
    ]
  end

  def run(tenant, operator_email) do
    IO.puts("Seeding realistic demo workspace data...")

    seed_team(tenant)
    seed_icp(tenant)
    seed_quota(tenant)

    Enum.each(prospects(), &seed_prospect(tenant, &1))

    IO.puts("Demo data ready for workspace 'pilot'. Login as #{operator_email}.")
  end

  defp seed_team(tenant) do
    Enum.each(@team, fn attrs ->
      case user_by_email(tenant, attrs.email) do
        %User{} ->
          :ok

        nil ->
          case Accounts.register_user(tenant, attrs) do
            {:ok, user} ->
              IO.puts("Created demo teammate #{user.email}")

            {:error, %Ecto.Changeset{errors: errors}} ->
              raise "Failed to seed teammate #{attrs.email}: #{inspect(errors)}"
          end
      end
    end)
  end

  defp user_by_email(tenant, email) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.get_by(User, email: String.downcase(email))
    end)
  end

  defp seed_icp(tenant) do
    exists? = Enum.any?(Targeting.list_active(tenant), &(&1.name == @icp[:name]))

    unless exists? do
      {:ok, _icp} =
        Targeting.create_icp(tenant, Map.put(@icp, :sourcing_session_id, "demo-sourcing-session"))

      IO.puts("Created demo ICP")
    end
  end

  defp seed_quota(tenant) do
    today = Date.utc_today()
    account = LinkedInAccounts.default!(tenant)

    attrs = %{
      tenant_id: tenant.id,
      linkedin_account_id: account.id,
      day: today,
      daily_count: 3,
      week_start: Date.beginning_of_week(today),
      weekly_conn_count: 8
    }

    Tenancy.with_tenant(tenant, fn ->
      %Counters{}
      |> Counters.changeset(attrs)
      |> Repo.insert(
        on_conflict:
          {:replace, [:day, :daily_count, :week_start, :weekly_conn_count, :updated_at]},
        conflict_target: :linkedin_account_id
      )
    end)
  end

  defp seed_prospect(tenant, spec) do
    prospect = upsert_prospect(tenant, spec)

    ensure_event(tenant, prospect, "fit_scored", spec.fit_payload,
      occurred_at: days_ago(10),
      fit_score: spec.score.fit_score,
      warmth_score: 0
    )

    Enum.each(spec.events, fn event ->
      ensure_event(tenant, prospect, event.type, event.payload,
        occurred_at: days_ago(event.days_ago),
        fit_score: spec.score.fit_score,
        warmth_score: spec.score.warmth_score
      )
    end)

    draft = maybe_seed_draft(tenant, prospect, Map.get(spec, :draft))

    workflow_attrs =
      spec
      |> Map.get(:workflow)
      |> with_pending_draft(draft)
      |> with_next_action_at()

    if workflow_attrs, do: upsert_workflow(tenant, prospect, workflow_attrs)

    Enum.each(Map.get(spec, :workflow_events, []), fn event ->
      ensure_event(tenant, prospect, event.type, event.payload,
        occurred_at: days_ago(event.days_ago),
        fit_score: spec.score.fit_score,
        warmth_score: spec.score.warmth_score
      )
    end)
  end

  defp upsert_prospect(tenant, spec) do
    attrs = spec.attrs
    ref = Tenancy.prospect_ref(tenant, attrs.linkedin_url)

    prospect =
      case get_prospect_by_ref(tenant, ref) do
        nil ->
          {:ok, prospect} = Prospects.import_suspect(tenant, attrs)
          prospect

        %Prospect{} = prospect ->
          update_identity!(tenant, prospect, attrs, ref)
      end

    {:ok, prospect} = Prospects.apply_scores(tenant, prospect, spec.score)

    {:ok, prospect} =
      Prospects.update_lifecycle(tenant, prospect, lifecycle_attrs(spec.lifecycle))

    prospect
  end

  defp get_prospect_by_ref(tenant, ref) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.get_by(Prospect, prospect_ref: ref)
    end)
  end

  defp update_identity!(tenant, prospect, attrs, ref) do
    Tenancy.with_tenant(tenant, fn ->
      attrs =
        attrs
        |> stringify_keys()
        |> Map.merge(%{
          "tenant_id" => tenant.id,
          "prospect_ref" => ref,
          "imported_at" => prospect.imported_at || DateTime.utc_now()
        })

      prospect
      |> Prospect.import_changeset(attrs)
      |> Repo.update!()
    end)
  end

  defp lifecycle_attrs(attrs) do
    %{
      status: attrs.status,
      connected: attrs.connected,
      last_event_at: days_ago(attrs.last_event_days_ago)
    }
    |> maybe_put(:connection_sent_at, maybe_days_ago(attrs.connection_sent_days_ago))
  end

  defp maybe_seed_draft(_tenant, _prospect, nil), do: nil

  defp maybe_seed_draft(tenant, prospect, attrs) do
    case pending_draft(tenant, prospect, attrs.kind) do
      nil ->
        {:ok, draft} =
          Outreach.create_draft(tenant, prospect, attrs.kind, attrs.body, %{
            generated_by: "llm",
            context_ref: Map.get(attrs, :context_ref)
          })

        draft

      %Draft{} = draft ->
        draft
    end
  end

  defp pending_draft(tenant, prospect, kind) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.one(
        from d in Draft,
          where: d.prospect_id == ^prospect.id and d.kind == ^kind and d.status == "pending",
          order_by: [desc: d.inserted_at],
          limit: 1
      )
    end)
  end

  defp with_pending_draft(nil, _draft), do: nil
  defp with_pending_draft(attrs, nil), do: attrs

  defp with_pending_draft(attrs, %Draft{} = draft),
    do: Map.put(attrs, :pending_draft_id, draft.id)

  defp with_next_action_at(nil), do: nil

  defp with_next_action_at(attrs) do
    case Map.pop(attrs, :next_action_days_from_now) do
      {nil, attrs} -> attrs
      {days, attrs} -> Map.put(attrs, :next_action_at, days_from_now(days))
    end
  end

  defp upsert_workflow(tenant, prospect, attrs) do
    attrs = Map.merge(%{tenant_id: tenant.id, prospect_id: prospect.id}, attrs)

    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(State, prospect.id) do
        nil ->
          %State{} |> State.changeset(attrs) |> Repo.insert!()

        state ->
          state |> State.changeset(attrs) |> Repo.update!()
      end
    end)
  end

  defp ensure_event(tenant, prospect, event_type, payload, opts) do
    exists? =
      prospect.prospect_ref
      |> Events.history(limit: 200)
      |> Enum.any?(&(&1.event_type == event_type))

    unless exists? do
      attrs =
        %{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: event_type,
          payload: payload,
          occurred_at: Keyword.fetch!(opts, :occurred_at),
          fit_score: Keyword.get(opts, :fit_score),
          warmth_score: Keyword.get(opts, :warmth_score)
        }

      case Events.append(attrs) do
        {:ok, _event} -> :ok
        {:error, reason} -> raise "Failed to seed #{event_type}: #{inspect(reason)}"
      end
    end
  end

  defp source_payload(source, signal_type, source_band, discovery_reason) do
    %{
      source: source,
      signal_type: signal_type,
      source_band: source_band,
      discovery_reason: discovery_reason
    }
  end

  defp fit_payload(score_band, band, role, company, industry, geo, activity, intent) do
    %{
      "band" => band,
      "fit_band" => band,
      "fit_score_band" => score_band,
      "role_match" => role,
      "company_size_match" => company,
      "industry_match" => industry,
      "geo_lang_match" => geo,
      "seniority_band" => "director_plus",
      "activity_level" => activity,
      "intent_signal_level" => intent,
      "signal_type" => "linkedin_intent",
      "source_band" => "linkedin_activity",
      "discovery_reason" => "demo_signal"
    }
  end

  defp warmth_payload(score_band, eligible, priority) do
    %{
      "warmth_score_band" => score_band,
      "warmth_eligible" => eligible,
      "priority" => priority,
      "threshold_kind" => if(priority, do: "priority", else: "eligible")
    }
  end

  defp workflow_event(type, days_ago, stage, status, reason \\ nil) do
    payload =
      %{
        "source" => "demo_seed",
        "stage" => stage,
        "workflow_status" => status
      }
      |> maybe_put("pause_reason", reason)

    event(type, days_ago, payload)
  end

  defp event(type, days_ago, payload), do: %{type: type, days_ago: days_ago, payload: payload}

  defp maybe_days_ago(nil), do: nil
  defp maybe_days_ago(days), do: days_ago(days)

  defp days_ago(days), do: DateTime.add(now(), -days * 86_400, :second)
  defp days_from_now(days), do: DateTime.add(now(), days * 86_400, :second)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
  defp stringify_keys(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
