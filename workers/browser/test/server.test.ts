/**
 * server.test.ts — the HTTP contract Elixir BrowserOps depends on:
 *   GET  /health   -> {status:"ok", slots:N}
 *   GET  /metrics  -> {queue_depth, slot_utilization, slots_total, slots_busy}
 *   POST /execute  -> 200 success | 200 reauth | 422 schema-invalid | 502 action-failed
 * Uses Fastify's `.inject` (no real socket) and the mock launcher (no real browser).
 */

import { describe, it, expect } from "vitest";
import { assertLoopbackHost, buildServer, type ServerConfig } from "../src/server.js";
import { makeMockLauncher, type MockOptions } from "./mockPlaywright.js";
import { proxyFingerprint } from "../src/egress.js";
import path from "node:path";

function makeApp(slots = 4, mockOpts: MockOptions = {}) {
  const { launcher } = makeMockLauncher(mockOpts);
  const config: ServerConfig = {
    slots,
    host: "127.0.0.1",
    port: 0,
    launcher,
    authorizeMutation: async () => {},
    sessionPath: (userId) =>
      path.resolve(process.cwd(), "../../.tmp/browser", `server-${process.pid}`, `${userId}.json`),
  };
  return buildServer(config);
}

const validBody = {
  action: "like",
  user_id: "user-1",
  linkedin_account_id: "linkedin-account-1",
  action_attempt_id: "attempt-1",
  idempotency_key: "linkedin-account-1:attempt-1",
  proxy_url: "http://u:p@gw.example.com:8000",
  storage_state: { cookies: [], origins: [] },
  locale: "en-US",
  timezone_id: "UTC",
  connection_version: 1,
  expected_egress_ip: "203.0.113.10",
  expected_proxy_fingerprint: proxyFingerprint(
    "http://u:p@gw.example.com:8000",
    "203.0.113.10",
  ),
  execute_before: "2099-01-01T19:00:00Z",
  authorization_token: "signed-test-authorization-token-0000000000000000",
  params: { post_url: "https://www.linkedin.com/feed/update/urn:li:activity:1/" },
  dry_run: true,
};

describe("loopback bind guard (two-seams law, fail closed)", () => {
  it("permits loopback hosts", () => {
    expect(() => assertLoopbackHost("127.0.0.1")).not.toThrow();
    expect(() => assertLoopbackHost("::1")).not.toThrow();
    expect(() => assertLoopbackHost("localhost")).not.toThrow();
  });

  it("refuses a public interface", () => {
    expect(() => assertLoopbackHost("0.0.0.0")).toThrow(/two-seams/);
    expect(() => assertLoopbackHost("192.168.1.10")).toThrow();
    expect(() => assertLoopbackHost("::")).toThrow();
  });
});

describe("GET /health", () => {
  it("returns status ok and the slot count", async () => {
    const app = makeApp(4);
    const res = await app.inject({ method: "GET", url: "/health" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ status: "ok", slots: 4 });
    await app.close();
  });
});

describe("GET /metrics", () => {
  it("exposes queue_depth, slot_utilization, slots_total, slots_busy", async () => {
    const app = makeApp(4);
    const res = await app.inject({ method: "GET", url: "/metrics" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({
      queue_depth: 0,
      slot_utilization: 0,
      slots_total: 4,
      slots_busy: 0,
    });
    await app.close();
  });
});

describe("POST /execute — schema validation", () => {
  it("422 on a missing required field", async () => {
    const app = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { action: "like", user_id: "user-1" }, // no proxy_url
    });
    expect(res.statusCode).toBe(422);
    expect(res.json().error).toBe("invalid_request");
    await app.close();
  });

  it("422 on an unknown action value", async () => {
    const app = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { ...validBody, action: "endorse_skill" },
    });
    expect(res.statusCode).toBe(422);
    await app.close();
  });

  it("422 when the proxy endpoint omits its explicit port", async () => {
    const app = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { ...validBody, proxy_url: "http://u:p@gw.example.com" },
    });
    expect(res.statusCode).toBe(422);
    await app.close();
  });

  it.each(["linkedin_account_id", "action_attempt_id", "idempotency_key"])(
    "422 when required attempt metadata %s is missing",
    async (field) => {
      const app = makeApp();
      const payload = { ...validBody } as Record<string, unknown>;
      delete payload[field];
      const res = await app.inject({ method: "POST", url: "/execute", payload });
      expect(res.statusCode).toBe(422);
      await app.close();
    },
  );

  it.each([
    "locale",
    "timezone_id",
    "connection_version",
    "expected_egress_ip",
    "expected_proxy_fingerprint",
  ])("422 when required connection evidence %s is missing", async (field) => {
    const app = makeApp();
    const payload = { ...validBody } as Record<string, unknown>;
    delete payload[field];
    const res = await app.inject({ method: "POST", url: "/execute", payload });
    expect(res.statusCode).toBe(422);
    await app.close();
  });

  it("422 on a non-URL profile/post param", async () => {
    const app = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { ...validBody, params: { post_url: "not-a-url" } },
    });
    expect(res.statusCode).toBe(422);
    await app.close();
  });
});

describe("POST /execute — contract shapes", () => {
  it("200 success shape on a healthy dry_run", async () => {
    const app = makeApp(4, { authedVisible: true, controlsVisible: true });
    const res = await app.inject({ method: "POST", url: "/execute", payload: validBody });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.ok).toBe(true);
    expect(body.outcome).toBe("succeeded");
    expect(body.session_health).toBe("ok");
    expect(Array.isArray(body.events)).toBe(true);
    expect(body.result.action).toBe("like");
    expect(body.result.clicked).toBe(false); // dry_run
    expect(body.external_evidence).toMatchObject({
      linkedin_account_id: "linkedin-account-1",
      action_attempt_id: "attempt-1",
    });
    await app.close();
  });

  it("200 reauth shape on an expired session (no action taken)", async () => {
    const app = makeApp(4, { healthUrl: "https://www.linkedin.com/login", authedVisible: false });
    const res = await app.inject({ method: "POST", url: "/execute", payload: validBody });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({
      ok: false,
      outcome: "failed_safe",
      session_health: "expired",
      reauth_required: true,
    });
    await app.close();
  });

  it("502 failed shape when the action throws (selector drift)", async () => {
    const app = makeApp(4, { authedVisible: true, controlsVisible: false });
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { ...validBody, dry_run: false },
    });
    expect(res.statusCode).toBe(502);
    const body = res.json();
    expect(body.ok).toBe(false);
    expect(body.outcome).toBe("failed_safe");
    expect(body.failed).toBe(true);
    expect(body.session_health).toBe("ok");
    expect(body.events[0].event_type).toBe("action_failed_safe");
    await app.close();
  });
});

describe("POST /execute — defaults", () => {
  it("dry_run defaults to false and params to {}", async () => {
    const app = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: {
        action: "profile_view",
        user_id: "user-2",
        linkedin_account_id: "linkedin-account-2",
        action_attempt_id: "attempt-2",
        idempotency_key: "linkedin-account-2:attempt-2",
        proxy_url: "http://u:p@gw.example.com:8000",
        storage_state: { cookies: [], origins: [] },
        locale: "en-US",
        timezone_id: "UTC",
        connection_version: 1,
        expected_egress_ip: "203.0.113.10",
        expected_proxy_fingerprint: proxyFingerprint(
          "http://u:p@gw.example.com:8000",
          "203.0.113.10",
        ),
        execute_before: "2099-01-01T19:00:00Z",
        authorization_token: "signed-test-authorization-token-0000000000000000",
        params: { profile_url: "https://www.linkedin.com/in/someone/" },
      },
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().ok).toBe(true);
    await app.close();
  });

  it("409 outcome_unknown after a final click loses confirmation", async () => {
    const app = makeApp(4, { failAfterClickNumber: 1 });
    const res = await app.inject({
      method: "POST",
      url: "/execute",
      payload: { ...validBody, dry_run: false },
    });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toMatchObject({
      ok: false,
      outcome: "outcome_unknown",
      external_evidence: { mutation_attempted: true, mutation_control: "like" },
    });
    await app.close();
  });
});

describe("POST /inbox/sync", () => {
  const inboxBody = {
    linkedin_account_id: "linkedin-account-1",
    proxy_url: "http://u:p@gw.example.com:8000",
    storage_state: { cookies: [], origins: [] },
    locale: "en-US",
    timezone_id: "UTC",
    connection_version: 1,
    expected_egress_ip: "203.0.113.10",
    expected_proxy_fingerprint: proxyFingerprint(
      "http://u:p@gw.example.com:8000",
      "203.0.113.10",
    ),
    max_threads: 25,
  };

  it("rejects requests without an account-scoped proxy contract", async () => {
    const app = makeApp();
    const res = await app.inject({ method: "POST", url: "/inbox/sync", payload: {} });
    expect(res.statusCode).toBe(422);
    await app.close();
  });

  it("returns a read-only message collection for a healthy session", async () => {
    const app = makeApp(4, { authedVisible: true });
    const res = await app.inject({ method: "POST", url: "/inbox/sync", payload: inboxBody });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({
      ok: true,
      session_health: "ok",
      messages: [],
      storage_state: { cookies: [], origins: [] },
      egress_ip: "203.0.113.10",
      egress_timezone: "UTC",
      proxy_fingerprint: proxyFingerprint(
        "http://u:p@gw.example.com:8000",
        "203.0.113.10",
      ),
      connection_version: 1,
    });
    await app.close();
  });

  it("reports reauthentication without reading threads", async () => {
    const app = makeApp(4, { healthUrl: "https://www.linkedin.com/checkpoint/challenge", authedVisible: false });
    const res = await app.inject({ method: "POST", url: "/inbox/sync", payload: inboxBody });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ ok: false, session_health: "challenged", reauth_required: true });
    await app.close();
  });
});

describe("POST /session/validate", () => {
  const validationBody = {
    linkedin_account_id: "linkedin-account-1",
    storage_state: {
      cookies: [{ name: "li_at", value: "database", domain: ".linkedin.com" }],
      origins: [],
    },
    proxy_url: "http://u:p@gw.example.com:8000",
    expected_profile_url: "https://www.linkedin.com/in/test-account/",
    locale: "en-US",
    timezone_id: "UTC",
    connection_version: 1,
  };

  it("loads the submitted state and verifies current identity plus egress", async () => {
    const app = makeApp(4, {
      identityUrl: "https://www.linkedin.com/in/test-account/",
      egressIp: "203.0.113.10",
      egressTimezone: "UTC",
    });
    const res = await app.inject({ method: "POST", url: "/session/validate", payload: validationBody });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({
      ok: true,
      profile_identifier: "test-account",
      egress_ip: "203.0.113.10",
      storage_state: { cookies: [], origins: [] },
    });
    await app.close();
  });

  it("fails closed when the authenticated identity differs", async () => {
    const app = makeApp(4, { identityUrl: "https://www.linkedin.com/in/another-account/" });
    const res = await app.inject({ method: "POST", url: "/session/validate", payload: validationBody });
    expect(res.json()).toMatchObject({ ok: false, error: "linkedin_identity_mismatch" });
    await app.close();
  });

  it("fails closed when a previously verified egress changes", async () => {
    const app = makeApp(4, { egressIp: "203.0.113.11" });
    const res = await app.inject({
      method: "POST",
      url: "/session/validate",
      payload: { ...validationBody, expected_egress_ip: "203.0.113.10" },
    });
    expect(res.json()).toMatchObject({ ok: false, error: "proxy_egress_mismatch" });
    await app.close();
  });
});
