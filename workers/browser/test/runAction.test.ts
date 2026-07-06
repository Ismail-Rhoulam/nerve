/**
 * runAction.test.ts — the load-bearing safety property: an expired/challenged
 * session is routed to re-auth and NO action is taken (no click, no save). Also
 * verifies the happy path acts + saves + closes, dry_run skips the mutating click,
 * proxy is pinned per-context, and teardown always runs.
 */

import { describe, it, expect } from "vitest";
import { runAction } from "../src/runAction.js";
import { ExecuteRequestSchema } from "../src/types.js";
import { makeMockLauncher } from "./mockPlaywright.js";

const sessionPath = (userId: string) => `/tmp/test-sessions/${userId}.json`;

function req(overrides: Record<string, unknown> = {}) {
  return ExecuteRequestSchema.parse({
    action: "like",
    user_id: "user-1",
    proxy_url: "http://puser:ppass@gw.example.com:8000",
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

    expect(res).toEqual({ ok: false, session_health: "expired", reauth_required: true });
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

    expect(res).toEqual({ ok: false, session_health: "challenged", reauth_required: true });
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
      expect(res.events[0]?.event_type).toBe("post_liked");
      expect(res.result.action).toBe("like");
      expect(res.result.clicked).toBe(true);
    }
    expect(log.clicks).toBe(1); // the single mutating click
    expect(log.storageSaves).toHaveLength(1);
    expect(log.storageSaves[0]?.indexedDB).toBe(true); // indexedDB opt-in on save
    expect(log.storageSaves[0]?.path).toBe(sessionPath("user-1"));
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

  it("message: types the approved body and clicks Send", async () => {
    const { launcher, log } = makeMockLauncher();
    const res = await runAction(
      req({
        action: "message",
        params: {
          profile_url: "https://www.linkedin.com/in/jane/",
          message_body: "Hi Jane, enjoyed your recent post. Open to comparing notes?",
        },
      }),
      { launcher, sessionPath },
    );

    expect(res.ok).toBe(true);
    if (res.ok) {
      expect(res.events[0]?.event_type).toBe("message_sent");
      expect(res.result.action).toBe("message");
      expect(res.result.sent).toBe(true);
    }
    expect(log.typed).toContain("Hi Jane, enjoyed your recent post. Open to comparing notes?");
    expect(log.clicks).toBe(3); // Message button + composer click + Send click
  });

  it("message dry_run: types but does not click Send", async () => {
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

    expect(res.ok).toBe(true);
    if (res.ok) {
      expect(res.result.sent).toBe(false);
      expect(res.events[0]?.payload.dry_run).toBe(true);
    }
    expect(log.typed).toContain("Approved draft text.");
    expect(log.clicks).toBe(2); // Message button + composer click, no Send click
  });

  it("pins the per-user proxy on the context (never shared)", async () => {
    const { launcher, log } = makeMockLauncher();
    await runAction(req(), { launcher, sessionPath });

    expect(log.launchedWith?.proxy.server).toBe("http://gw.example.com:8000");
    expect(log.launchedWith?.proxy.username).toBe("puser");
    expect(log.newContextWith?.proxy?.server).toBe("http://gw.example.com:8000");
    expect(log.newContextWith?.storageState).toBe(sessionPath("user-1"));
  });
});

describe("runAction — action failure", () => {
  it("propagates a thrown action error AFTER closing the browser", async () => {
    // Controls invisible => the action handler throws 'button not visible'.
    const { launcher, log } = makeMockLauncher({ controlsVisible: false });

    await expect(runAction(req(), { launcher, sessionPath })).rejects.toThrow(/not visible/);
    expect(log.contextClosed).toBe(true); // finally still ran
    expect(log.browserClosed).toBe(true);
    expect(log.storageSaves).toHaveLength(0); // never saved on failure
  });
});
