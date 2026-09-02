/**
 * session.test.ts — per-user session path resolution + storageState save roundtrip
 * + health-check classification. The session JSON is the unit Elixir owns per user;
 * a save must land at the SAME path the action loaded, with indexedDB opt-in.
 */

import { describe, it, expect, afterEach } from "vitest";
import { mkdtemp, readFile, writeFile, rm, readdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import {
  checkSessionHealth,
  ensureSessionsDir,
  installSessionState,
  isSafeUserId,
  saveSession,
  sessionPathFor,
  type BrowserContextLike,
  type PageLike,
  type LocatorLike,
} from "../src/session.js";

const tempDirs: string[] = [];
afterEach(async () => {
  await Promise.all(tempDirs.splice(0).map((d) => rm(d, { recursive: true, force: true })));
});

describe("session paths", () => {
  it("resolves <SESSIONS_DIR>/<user_id>.json", () => {
    const p = sessionPathFor("user-abc_123");
    expect(p.endsWith(path.join("", "user-abc_123.json"))).toBe(true);
  });

  it("rejects path-traversal / unsafe user ids", () => {
    expect(isSafeUserId("../etc/passwd")).toBe(false);
    expect(isSafeUserId("a/b")).toBe(false);
    expect(isSafeUserId("a.b")).toBe(false);
    expect(isSafeUserId("")).toBe(false);
    expect(isSafeUserId("ok_USER-1")).toBe(true);
    expect(() => sessionPathFor("../escape")).toThrow();
  });
});

describe("storageState save roundtrip", () => {
  it("uses collision-resistant temporary files for simultaneous writes", async () => {
    const dir = await mkdtemp(path.join(tmpdir(), "nerve-sessions-"));
    tempDirs.push(dir);
    const storagePath = path.join(dir, "account-1.json");
    const first = { cookies: [{ name: "li_at", value: "one" }], origins: [] };
    const second = { cookies: [{ name: "li_at", value: "two" }], origins: [] };

    await Promise.all([
      installSessionState(storagePath, first),
      installSessionState(storagePath, second),
    ]);

    const saved = JSON.parse(await readFile(storagePath, "utf8"));
    expect(["one", "two"]).toContain(saved.cookies[0].value);
    expect((await readdir(dir)).filter((name) => name.endsWith(".tmp"))).toEqual([]);
  });

  it("saves to the same path it would load from, indexedDB opt-in", async () => {
    const dir = await mkdtemp(path.join(tmpdir(), "nerve-sessions-"));
    tempDirs.push(dir);
    await ensureSessionsDir(dir);

    const storagePath = path.join(dir, "user-1.json");
    // Seed an initial session (as if Elixir provisioned it).
    await writeFile(storagePath, JSON.stringify({ cookies: [], origins: [] }), "utf8");

    // A mock context whose storageState() writes the "refreshed" session to the path.
    const fakeContext: BrowserContextLike = {
      async newPage() {
        throw new Error("not used");
      },
      setDefaultTimeout() {},
      async storageState(opts) {
        expect(opts?.indexedDB).toBe(true);
        return {
          cookies: [{ name: "li_at", value: "v2-rotated", domain: ".linkedin.com" }],
          origins: [],
        };
      },
      async close() {},
    };

    await saveSession(fakeContext, storagePath);

    const after = JSON.parse(await readFile(storagePath, "utf8"));
    expect(after.cookies[0].value).toBe("v2-rotated");
  });
});

/** Minimal page that reports a fixed final URL and probe visibility. */
function fakePage(finalUrl: string, authedVisible: boolean): PageLike {
  const probe: LocatorLike = {
    first() {
      return probe;
    },
    async isVisible() {
      return authedVisible;
    },
    async click() {},
    async pressSequentially() {},
    async fill() {},
    async count() {
      return 0;
    },
    async all() {
      return [];
    },
    locator() {
      return probe;
    },
    async textContent() {
      return null;
    },
    async getAttribute() {
      return null;
    },
  };
  return {
    async goto() {
      return null;
    },
    url() {
      return finalUrl;
    },
    async waitForTimeout() {},
    getByRole() {
      return probe;
    },
    locator() {
      return probe;
    },
  };
}

describe("session health classification", () => {
  it("ok when the authed feed loads and the probe is visible", async () => {
    const health = await checkSessionHealth(fakePage("https://www.linkedin.com/feed/", true));
    expect(health).toBe("ok");
  });

  it("expired on a login redirect", async () => {
    const health = await checkSessionHealth(fakePage("https://www.linkedin.com/login", true));
    expect(health).toBe("expired");
  });

  it("expired when no auth element is visible", async () => {
    const health = await checkSessionHealth(fakePage("https://www.linkedin.com/feed/", false));
    expect(health).toBe("expired");
  });

  it("challenged on a checkpoint/challenge redirect", async () => {
    expect(await checkSessionHealth(fakePage("https://www.linkedin.com/checkpoint/challenge", true))).toBe(
      "challenged",
    );
    expect(await checkSessionHealth(fakePage("https://www.linkedin.com/challenge/", true))).toBe(
      "challenged",
    );
  });
});
