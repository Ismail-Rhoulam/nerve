/**
 * discover.test.ts — the read-only sourcing seam. Mirrors runAction.test.ts's
 * safety property: an expired/challenged SOURCING session is routed to re-auth
 * and NO scrape happens. Also verifies each method returns the candidate shape,
 * `max` is honored, candidates carry the right signal, the sourcing session is
 * saved/closed, the SOURCING proxy is pinned, and Playwright is never real.
 */

import { describe, it, expect } from "vitest";
import { runDiscover } from "../src/runDiscover.js";
import { DiscoverRequestSchema, type Candidate } from "../src/types.js";
import { SELECTORS } from "../src/actions/selectors.js";
import { makeDiscoverMock, type MockRow } from "./mockDiscover.js";
import path from "node:path";

const sessionPath = (sessionId: string) =>
  path.resolve(process.cwd(), "../../.tmp/browser", `discover-${process.pid}`, `${sessionId}.json`);

function req(overrides: Record<string, unknown> = {}) {
  return DiscoverRequestSchema.parse({
    method: "people_search",
    session_id: "sourcing-1",
    proxy_url: "http://sourcer:secret@rotating.example.com:7000",
    params: { keywords: "VP Engineering", filters: {} },
    max: 50,
    dry_run: false,
    ...overrides,
  });
}

function rows(n: number, base = "alice"): MockRow[] {
  return Array.from({ length: n }, (_, i) => ({
    href: `https://www.linkedin.com/in/${base}-${i}/`,
    name: `Person ${i}`,
    headline: `VP Engineering at Co${i}`,
    location: `City ${i}`,
  }));
}

const SEARCH_SEL = SELECTORS.discover.searchResultItem;
const COMMENT_SEL = SELECTORS.discover.commentItem;
const REACTION_SEL = SELECTORS.discover.reactionRow;
const ACTIVITY_SEL = SELECTORS.discover.activityPost;

describe("runDiscover — re-auth routing (no scrape on a dead sourcing session)", () => {
  it("expired session: reauth_required, NO navigation to a harvest surface, session NOT saved", async () => {
    const { launcher, log } = makeDiscoverMock({
      healthUrl: "https://www.linkedin.com/login",
      authedVisible: false,
      rowsBySelector: { [SEARCH_SEL]: rows(5) },
    });

    const res = await runDiscover(req(), { launcher, sessionPath });

    expect(res).toEqual({ ok: false, session_health: "expired", reauth_required: true });
    // Only the health probe navigation happened — no search surface was visited.
    expect(log.navigations).toEqual(["https://www.linkedin.com/feed/"]);
    expect(log.storageSaves).toHaveLength(0); // never persist a dead session
    expect(log.contextClosed).toBe(true); // ALWAYS torn down
    expect(log.browserClosed).toBe(true);
  });

  it("challenged session: reauth_required, no scrape", async () => {
    const { launcher, log } = makeDiscoverMock({
      healthUrl: "https://www.linkedin.com/checkpoint/challenge",
      authedVisible: true,
      rowsBySelector: { [SEARCH_SEL]: rows(5) },
    });

    const res = await runDiscover(req(), { launcher, sessionPath });

    expect(res).toEqual({ ok: false, session_health: "challenged", reauth_required: true });
    expect(log.navigations).toEqual(["https://www.linkedin.com/feed/"]);
    expect(log.storageSaves).toHaveLength(0);
    expect(log.contextClosed && log.browserClosed).toBe(true);
  });
});

describe("runDiscover — people_search", () => {
  it("returns candidates in the contract shape with a search_match signal", async () => {
    const { launcher, log } = makeDiscoverMock({ rowsBySelector: { [SEARCH_SEL]: rows(3) } });
    const res = await runDiscover(req({ params: { keywords: "VP Sales", filters: {} } }), {
      launcher,
      sessionPath,
    });

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    expect(res.session_health).toBe("ok");
    expect(res.candidates).toHaveLength(3);
    const c = res.candidates[0] as Candidate;
    expect(c.linkedin_url).toBe("https://www.linkedin.com/in/alice-0/");
    expect(c.full_name).toBe("Person 0");
    expect(c.headline).toBe("VP Engineering at Co0");
    expect(c.location).toBe("City 0");
    expect(c.title).toBeNull(); // worker does not parse title/company off a list row
    expect(c.company).toBeNull();
    expect(c.signal.type).toBe("search_match");
    expect(c.signal.source_url).toContain("/search/results/people/");
    // refreshed sourcing session persisted + browser torn down
    expect(log.storageSaves).toHaveLength(1);
    expect(log.storageSaves[0]?.indexedDB).toBe(true);
    expect(log.newContextWith?.storageState).toBe(sessionPath("sourcing-1"));
    expect(log.contextClosed && log.browserClosed).toBe(true);
  });

  it("honors `max`: never returns more than the cap and sets next_cursor", async () => {
    const { launcher } = makeDiscoverMock({ rowsBySelector: { [SEARCH_SEL]: rows(100) } });
    const res = await runDiscover(req({ max: 10 }), { launcher, sessionPath });

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    expect(res.candidates).toHaveLength(10); // capped at max, not unbounded
    expect(res.next_cursor).not.toBeNull(); // more remained → cursor present
  });

  it("dry_run: parses the first page only and does not advance pagination", async () => {
    const { launcher, log } = makeDiscoverMock({ rowsBySelector: { [SEARCH_SEL]: rows(5) } });
    const res = await runDiscover(req({ dry_run: true }), { launcher, sessionPath });

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    expect(res.candidates.length).toBeGreaterThan(0);
    // Exactly one harvest navigation (the search URL) beyond the health probe;
    // no pagination clicks added extra navigations.
    expect(log.navigations).toEqual([
      "https://www.linkedin.com/feed/",
      expect.stringContaining("/search/results/people/"),
    ]);
  });

  it("skips rows with no resolvable member profile link (ads/promo)", async () => {
    const mixed: MockRow[] = [
      { href: null, name: "Promoted" },
      { href: "https://www.linkedin.com/in/real-1/", name: "Real Person" },
      { href: "https://www.linkedin.com/company/acme/", name: "A Company" }, // not /in/
    ];
    const { launcher } = makeDiscoverMock({ rowsBySelector: { [SEARCH_SEL]: mixed } });
    const res = await runDiscover(req(), { launcher, sessionPath });

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    expect(res.candidates).toHaveLength(1);
    expect(res.candidates[0]?.linkedin_url).toBe("https://www.linkedin.com/in/real-1/");
  });
});

describe("runDiscover — post_engagers", () => {
  it("commenters carry a `commented` signal stamped with the post URL", async () => {
    const postUrl = "https://www.linkedin.com/feed/update/urn:li:activity:111/";
    const { launcher } = makeDiscoverMock({
      rowsBySelector: { [COMMENT_SEL]: rows(2, "commenter") },
    });
    const res = await runDiscover(
      req({
        method: "post_engagers",
        params: { post_url: postUrl, include: ["commenters"] },
      }),
      { launcher, sessionPath },
    );

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    expect(res.candidates).toHaveLength(2);
    expect(res.candidates.every((c) => c.signal.type === "commented")).toBe(true);
    expect(res.candidates[0]?.signal.source_url).toBe(postUrl);
  });

  it("reactors carry a `reacted` signal; both lists merge under include=[both]", async () => {
    const postUrl = "https://www.linkedin.com/feed/update/urn:li:activity:222/";
    const { launcher } = makeDiscoverMock({
      controlsVisible: true, // reactions entry button visible
      rowsBySelector: {
        [COMMENT_SEL]: rows(1, "commenter"),
        [REACTION_SEL]: rows(2, "reactor"),
      },
    });
    const res = await runDiscover(
      req({
        method: "post_engagers",
        params: { post_url: postUrl, include: ["commenters", "reactors"] },
      }),
      { launcher, sessionPath },
    );

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    const types = res.candidates.map((c) => c.signal.type);
    expect(types).toContain("commented");
    expect(types).toContain("reacted");
    expect(res.candidates).toHaveLength(3);
  });
});

describe("runDiscover — account_activity", () => {
  it("returns the account (posted signal) plus engagers from recent posts", async () => {
    const accountUrl = "https://www.linkedin.com/in/founder/";
    const { launcher, log } = makeDiscoverMock({
      controlsVisible: true,
      rowsBySelector: {
        [ACTIVITY_SEL]: [{ href: null, urn: "urn:li:activity:900" }],
        [COMMENT_SEL]: rows(2, "engager"),
        [REACTION_SEL]: [],
      },
    });
    const res = await runDiscover(
      req({ method: "account_activity", params: { account_url: accountUrl, max_posts: 1 } }),
      { launcher, sessionPath },
    );

    expect(res.ok).toBe(true);
    if (!res.ok) return;
    const account = res.candidates.find((c) => c.signal.type === "posted");
    expect(account?.linkedin_url).toBe(accountUrl);
    expect(res.candidates.some((c) => c.signal.type === "commented")).toBe(true);
    // navigated to the recent-activity surface
    expect(log.navigations).toContain(`${accountUrl}recent-activity/all/`);
  });
});

describe("runDiscover — proxy & session isolation (sourcing, never warming)", () => {
  it("pins the SOURCING rotating proxy and uses the sourcing storageState path", async () => {
    const { launcher, log } = makeDiscoverMock({ rowsBySelector: { [SEARCH_SEL]: rows(1) } });
    await runDiscover(req(), { launcher, sessionPath });

    expect(log.launchedWith?.proxy.server).toBe("http://rotating.example.com:7000");
    expect(log.launchedWith?.proxy.username).toBe("sourcer");
    expect(log.newContextWith?.proxy?.server).toBe("http://rotating.example.com:7000");
    // sourcing storageState file — NOT a warming user's session
    expect(log.newContextWith?.storageState).toBe(sessionPath("sourcing-1"));
  });
});
