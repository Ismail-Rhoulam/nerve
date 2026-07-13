/**
 * runAction.test.ts — the load-bearing safety property: an expired/challenged
 * session is routed to re-auth and NO action is taken (no click, no save). Also
 * verifies the happy path acts + saves + closes, dry_run skips the mutating click,
 * proxy is pinned per-context, and teardown always runs.
 */

import { describe, it, expect } from "vitest";
import { runAction } from "../src/runAction.js";
import { ExecuteRequestSchema } from "../src/types.js";
import { proxyFingerprint } from "../src/egress.js";
import { makeMockLauncher } from "./mockPlaywright.js";
import path from "node:path";

const sessionPath = (userId: string) =>
  path.resolve(process.cwd(), "../../.tmp/browser", `action-${process.pid}`, `${userId}.json`);

function req(overrides: Record<string, unknown> = {}) {
  return ExecuteRequestSchema.parse({
    action: "like",
    user_id: "user-1",
    linkedin_account_id: "linkedin-account-1",
    action_attempt_id: "attempt-1",
    idempotency_key: "linkedin-account-1:attempt-1",
    proxy_url: "http://puser:ppass@gw.example.com:8000",
    storage_state: { cookies: [], origins: [] },
    locale: "en-US",
    timezone_id: "UTC",
    connection_version: 1,
    expected_egress_ip: "203.0.113.10",
    expected_proxy_fingerprint: proxyFingerprint(
      "http://puser:ppass@gw.example.com:8000",
      "203.0.113.10",
    ),
    params: { post_url: "https://www.linkedin.com/feed/update/urn:li:activity:1/" },
    dry_run: false,
    ...overrides,
  });
}

describe("runAction — re-auth routing (no action on a dead session)", () => {
  it("expired session: returns reauth_required, NO click, NO save, browser closed", async () => {
    const { launcher, log } = makeMockLauncher({
      healthUrl: "https://www.linkedin.com/login",
      authedVisible: false,
    });

    const res = await runAction(req(), { launcher, sessionPath });

    expect(res).toMatchObject({
      ok: false,
      outcome: "failed_safe",
      session_health: "expired",
      reauth_required: true,
      external_evidence: { mutation_attempted: false },
    });
    expect(log.clicks).toBe(0); // mutated nothing
    expect(log.typed).toHaveLength(0);
    expect(log.storageSaves).toHaveLength(0); // did not persist a dead session
    expect(log.contextClosed).toBe(true); // ALWAYS torn down
    expect(log.browserClosed).toBe(true);
  });

  it("challenged session: returns reauth_required, NO action taken", async () => {
    const { launcher, log } = makeMockLauncher({
      healthUrl: "https://www.linkedin.com/checkpoint/challenge",
      authedVisible: true,
    });

    const res = await runAction(req({ action: "connection_request", params: { profile_url: "https://www.linkedin.com/in/x/" } }), {
      launcher,
      sessionPath,
    });

    expect(res).toMatchObject({
      ok: false,
      outcome: "failed_safe",
      session_health: "challenged",
      reauth_required: true,
    });
    expect(log.clicks).toBe(0);
    expect(log.contextClosed).toBe(true);
    expect(log.browserClosed).toBe(true);
  });
});

describe("runAction — happy path", () => {
  it("healthy like: clicks once, saves refreshed session, closes, returns events", async () => {
    const { launcher, log } = makeMockLauncher(); // authed + controls visible
    const res = await runAction(req(), { launcher, sessionPath });

    expect(res.ok).toBe(true);
    if (res.ok) {
      expect(res.session_health).toBe("ok");
      expect(res.outcome).toBe("succeeded");
      expect(res.events[0]?.event_type).toBe("post_liked");
      expect(res.result.action).toBe("like");
      expect(res.result.clicked).toBe(true);
      expect(res.external_evidence).toMatchObject({
        action: "like",
        mutation_control: "like",
        mutation_attempted: true,
      });
    }
    expect(log.clicks).toBe(1); // the single mutating click
    expect(log.storageSaves).toHaveLength(1);
    expect(log.storageSaves[0]?.indexedDB).toBe(true); // indexedDB opt-in on save
    expect(log.loadedStorageState).toEqual({ cookies: [], origins: [] });
    expect(log.contextClosed && log.browserClosed).toBe(true);
  });

  it("dry_run: does everything EXCEPT the final mutating click", async () => {
    const { launcher, log } = makeMockLauncher();
    const res = await runAction(req({ dry_run: true }), { launcher, sessionPath });

    expect(res.ok).toBe(true);
    if (res.ok) {
      expect(res.result.clicked).toBe(false);
      expect(res.events[0]?.payload.dry_run).toBe(true);
    }
    expect(log.clicks).toBe(0); // no mutation under dry_run
    expect(log.storageSaves).toHaveLength(1); // still persists the refreshed session
  });

  it("comment: types the approved body (pressSequentially), one Post click", async () => {
    const { launcher, log } = makeMockLauncher();
    const res = await runAction(
      req({
        action: "comment",
        params: {
          post_url: "https://www.linkedin.com/feed/update/urn:li:activity:2/",
          comment_body: "Great post, thanks for sharing.",
        },
      }),
      { launcher, sessionPath },
    );

    expect(res.ok).toBe(true);
    expect(log.typed).toContain("Great post, thanks for sharing.");
    expect(log.clicks).toBe(2); // box click + Post click
  });

  it("message: types the exact approved body and performs one final Send mutation", async () => {
    const { launcher, log } = makeMockLauncher();
    const approved = "Hi Jane, enjoyed your recent post. Open to comparing notes?";
    const res = await runAction(
      req({
        action: "message",
        params: {
          profile_url: "https://www.linkedin.com/in/jane/",
          message_body: approved,
        },
      }),
      { launcher, sessionPath },
    );

    expect(res).toMatchObject({
      ok: true,
      outcome: "succeeded",
      result: { action: "message", sent: true, message_length: approved.length },
      external_evidence: { mutation_control: "send_message", mutation_attempted: true },
    });
    expect(log.typed).toContain(approved);
    expect(log.clicks).toBe(3); // open composer + focus textbox + final Send
  });

  it("message: dry_run types the approved body without clicking Send", async () => {
    const { launcher, log } = makeMockLauncher();
    const res = await runAction(
      req({
        action: "message",
        dry_run: true,
        params: {
          profile_url: "https://www.linkedin.com/in/jane/",
          message_body: "Approved draft text.",
        },
      }),
      { launcher, sessionPath },
    );

    expect(res).toMatchObject({
      ok: true,
      result: { action: "message", sent: false },
      external_evidence: { mutation_attempted: false },
    });
    expect(log.clicks).toBe(2);
  });

  it("pins the per-account proxy and session on the context (never shared)", async () => {
    const { launcher, log } = makeMockLauncher();
    await runAction(req(), { launcher, sessionPath });

    expect(log.launchedWith?.proxy.server).toBe("http://gw.example.com:8000");
    expect(log.launchedWith?.proxy.username).toBe("puser");
    expect(log.newContextWith?.proxy?.server).toBe("http://gw.example.com:8000");
    expect(log.newContextWith?.storageState).toBe(sessionPath("linkedin-account-1"));
    expect(log.newContextWith?.locale).toBe("en-US");
    expect(log.newContextWith?.timezoneId).toBe("UTC");
  });

  it("loads the exact submitted state and returns the refreshed state", async () => {
    const submitted = {
      cookies: [{ name: "li_at", value: "submitted", domain: ".linkedin.com" }],
      origins: [],
    };
    const refreshed = {
      cookies: [{ name: "li_at", value: "rotated", domain: ".linkedin.com" }],
      origins: [],
    };
    const { launcher, log } = makeMockLauncher({ refreshedState: refreshed });

    const result = await runAction(req({ storage_state: submitted }), { launcher, sessionPath });

    expect(log.loadedStorageState).toEqual(submitted);
    expect(result).toMatchObject({ ok: true, storage_state: refreshed });
  });
});

describe("runAction — action failure", () => {
  it("fails before every click when the live proxy egress rotated", async () => {
    const { launcher, log } = makeMockLauncher({ egressIp: "203.0.113.99" });

    const res = await runAction(req(), { launcher, sessionPath });

    expect(res).toMatchObject({
      ok: false,
      outcome: "failed_safe",
      error: "proxy_egress_mismatch",
      external_evidence: { mutation_attempted: false, egress_ip: "203.0.113.99" },
    });
    expect(log.clicks).toBe(0);
    expect(log.typed).toHaveLength(0);
  });

  it("reports a pre-click selector failure as failed_safe after closing", async () => {
    // Controls invisible => the action handler throws 'button not visible'.
    const { launcher, log } = makeMockLauncher({ controlsVisible: false });

    const res = await runAction(req(), { launcher, sessionPath });
    expect(res).toMatchObject({
      ok: false,
      outcome: "failed_safe",
      external_evidence: { mutation_attempted: false },
    });
    expect(log.contextClosed).toBe(true); // finally still ran
    expect(log.browserClosed).toBe(true);
    expect(log.storageSaves).toHaveLength(0); // never saved on failure
  });

  it("reports a failure after the final click as outcome_unknown and never failed_safe", async () => {
    const { launcher, log } = makeMockLauncher({ failAfterClickNumber: 1 });

    const res = await runAction(req(), { launcher, sessionPath });

    expect(res).toMatchObject({
      ok: false,
      outcome: "outcome_unknown",
      external_evidence: {
        action: "like",
        mutation_control: "like",
        mutation_attempted: true,
      },
    });
    expect(log.clicks).toBe(1);
    expect(log.contextClosed && log.browserClosed).toBe(true);
    expect(log.storageSaves).toHaveLength(0);
  });

  it("message: losing confirmation after Send is outcome_unknown", async () => {
    const { launcher, log } = makeMockLauncher({ failAfterClickNumber: 3 });
    const res = await runAction(
      req({
        action: "message",
        params: {
          profile_url: "https://www.linkedin.com/in/jane/",
          message_body: "Approved draft text.",
        },
      }),
      { launcher, sessionPath },
    );

    expect(res).toMatchObject({
      ok: false,
      outcome: "outcome_unknown",
      external_evidence: {
        action: "message",
        mutation_control: "send_message",
        mutation_attempted: true,
      },
    });
    expect(log.clicks).toBe(3);
  });
});
