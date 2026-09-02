/**
 * discoverServer.test.ts — the HTTP contract Elixir's sourcing dispatch depends on:
 *   POST /discover -> 200 ok+candidates | 200 reauth | 422 schema-invalid | 502 failed
 * Uses Fastify's `.inject` (no real socket) and the discovery mock (no real browser).
 * Also asserts the read-only harvest runs inside the shared slot pool and releases it.
 */

import { describe, it, expect } from "vitest";
import { buildServer, type ServerConfig } from "../src/server.js";
import { SELECTORS } from "../src/actions/selectors.js";
import { makeDiscoverMock, type DiscoverMockOptions, type MockRow } from "./mockDiscover.js";
import path from "node:path";

const SEARCH_SEL = SELECTORS.discover.searchResultItem;

function rows(n: number): MockRow[] {
  return Array.from({ length: n }, (_, i) => ({
    href: `https://www.linkedin.com/in/p-${i}/`,
    name: `P ${i}`,
    headline: `Title ${i}`,
  }));
}

function makeApp(mockOpts: DiscoverMockOptions = {}, slots = 4) {
  const { launcher, log } = makeDiscoverMock(mockOpts);
  const config: ServerConfig = {
    slots,
    host: "127.0.0.1",
    port: 0,
    launcher,
    sourcingSessionPath: (sessionId) =>
      path.resolve(
        process.cwd(),
        "../../.tmp/browser",
        `discover-server-${process.pid}`,
        `${sessionId}.json`,
      ),
  };
  return { app: buildServer(config), log };
}

const validBody = {
  method: "people_search",
  session_id: "sourcing-1",
  proxy_url: "http://sourcer:secret@rotating.example.com:7000",
  params: { keywords: "VP Engineering", filters: { title: ["VP"], geo: ["us"] } },
  max: 25,
  dry_run: true,
};

describe("POST /discover — schema validation", () => {
  it("422 on an unknown method", async () => {
    const { app } = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/discover",
      payload: { ...validBody, method: "scrape_everything" },
    });
    expect(res.statusCode).toBe(422);
    expect(res.json().error).toBe("invalid_request");
    await app.close();
  });

  it("422 when params don't match the method (post_engagers needs post_url)", async () => {
    const { app } = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/discover",
      payload: {
        method: "post_engagers",
        session_id: "sourcing-1",
        proxy_url: "http://gw.example.com:7000",
        params: { keywords: "oops" }, // wrong shape for post_engagers
      },
    });
    expect(res.statusCode).toBe(422);
    await app.close();
  });

  it("422 on a missing required field (no proxy_url)", async () => {
    const { app } = makeApp();
    const res = await app.inject({
      method: "POST",
      url: "/discover",
      payload: { method: "people_search", session_id: "s", params: { keywords: "x" } },
    });
    expect(res.statusCode).toBe(422);
    await app.close();
  });
});

describe("POST /discover — contract shapes", () => {
  it("200 ok shape with candidates on a healthy harvest", async () => {
    const { app } = makeApp({ rowsBySelector: { [SEARCH_SEL]: rows(3) } });
    const res = await app.inject({ method: "POST", url: "/discover", payload: validBody });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.ok).toBe(true);
    expect(body.session_health).toBe("ok");
    expect(Array.isArray(body.candidates)).toBe(true);
    expect(body.candidates).toHaveLength(3);
    expect(body.candidates[0].linkedin_url).toBe("https://www.linkedin.com/in/p-0/");
    expect(body.candidates[0].signal.type).toBe("search_match");
    expect(body).toHaveProperty("next_cursor");
    await app.close();
  });

  it("200 reauth shape on an expired session (no scrape)", async () => {
    const { app } = makeApp({
      healthUrl: "https://www.linkedin.com/login",
      authedVisible: false,
      rowsBySelector: { [SEARCH_SEL]: rows(5) },
    });
    const res = await app.inject({ method: "POST", url: "/discover", payload: validBody });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({
      ok: false,
      session_health: "expired",
      reauth_required: true,
    });
    await app.close();
  });

  it("honors max in the HTTP response and sets next_cursor when more remain", async () => {
    const { app } = makeApp({ rowsBySelector: { [SEARCH_SEL]: rows(100) } });
    const res = await app.inject({
      method: "POST",
      url: "/discover",
      payload: { ...validBody, max: 5 },
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.candidates).toHaveLength(5);
    expect(body.next_cursor).not.toBeNull();
    await app.close();
  });

  it("502 when the harvest throws (e.g. a bad sourcing proxy_url)", async () => {
    // An unparseable proxy_url makes resolveProxy throw inside runDiscover →
    // genuine failure → 502 so Elixir/Oban retries.
    const { app } = makeApp({ rowsBySelector: { [SEARCH_SEL]: rows(1) } });
    const res = await app.inject({
      method: "POST",
      url: "/discover",
      payload: { ...validBody, proxy_url: "::::not-a-url" },
    });
    expect(res.statusCode).toBe(502);
    expect(res.json().error).toBe("discovery_failed");
    await app.close();
  });
});

describe("POST /discover — slot pool", () => {
  it("releases the slot after a discover (a later /discover still succeeds)", async () => {
    const { app } = makeApp({ rowsBySelector: { [SEARCH_SEL]: rows(1) } }, 1);
    const first = await app.inject({ method: "POST", url: "/discover", payload: validBody });
    expect(first.statusCode).toBe(200);
    // If the slot leaked, a 1-slot pool would deadlock here.
    const second = await app.inject({ method: "POST", url: "/discover", payload: validBody });
    expect(second.statusCode).toBe(200);
    // The shared pool is still reported idle on /metrics.
    const metrics = await app.inject({ method: "GET", url: "/metrics" });
    expect(metrics.json().slots_busy).toBe(0);
    await app.close();
  });
});
