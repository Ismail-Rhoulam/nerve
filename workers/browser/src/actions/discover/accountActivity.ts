/**
 * accountActivity.ts — discovery method: harvest the PUBLIC profiles of people
 * who engaged with an account's RECENT posts.
 *
 * Read-only: navigates to the account's recent-activity surface, collects up to
 * `max_posts` recent post URLs, then harvests each post's engagers via the
 * postEngagers harvester. Surgical/low-volume: `max_posts` is hard-bounded in
 * the schema and the candidate `max` caps the total returned.
 *
 * The account itself is also reported (a `posted` signal) so Elixir can treat
 * the account as a candidate/source. The worker does not score or dedup.
 */

import type { PageLike } from "../../session.js";
import type { AccountActivityParams, Candidate } from "../../types.js";
import { SELECTORS, TIMEOUTS } from "../selectors.js";
import { jitter } from "../common.js";
import { canonicalizeProfileUrl, extractCandidate } from "./harvest.js";
import { postEngagers } from "./postEngagers.js";

/** LinkedIn's recent-activity surface for a profile is /<vanity>/recent-activity/all/. */
export function recentActivityUrl(accountUrl: string): string {
  const canonical = canonicalizeProfileUrl(accountUrl) ?? accountUrl;
  return canonical.replace(/\/$/, "") + "/recent-activity/all/";
}

export interface AccountActivityResult {
  candidates: Candidate[];
  next_cursor: string | null;
}

export async function accountActivity(
  page: PageLike,
  params: AccountActivityParams,
  max: number,
  dryRun: boolean,
): Promise<AccountActivityResult> {
  const activityUrl = recentActivityUrl(params.account_url);
  await page.goto(activityUrl, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(jitter(TIMEOUTS.settle));

  const collected: Candidate[] = [];
  const seen = new Set<string>();

  // The account itself is a candidate (the source we're mining), with a
  // `posted` signal — Elixir decides whether to enroll it.
  const accountCanonical = canonicalizeProfileUrl(params.account_url);
  if (accountCanonical) {
    collected.push({
      linkedin_url: accountCanonical,
      full_name: null,
      headline: null,
      title: null,
      company: null,
      location: null,
      signal: { type: "posted", source_url: activityUrl, detail: "account_owner" },
    });
    seen.add(accountCanonical);
  }

  // Collect each post card's URL from the activity surface, bounded by max_posts.
  const postUrls = await collectPostUrls(page, params.max_posts);

  // Mine each recent post's engagers. dry_run inspects the first post only and
  // does not paginate within it (the harvester enforces the single-page bound).
  const postsToMine = dryRun ? postUrls.slice(0, 1) : postUrls;
  for (const postUrl of postsToMine) {
    if (collected.length >= max) break;
    const { candidates } = await postEngagers(
      page,
      { post_url: postUrl, include: ["commenters", "reactors"] },
      max - collected.length,
      dryRun,
    );
    for (const c of candidates) {
      if (collected.length >= max) break;
      if (seen.has(c.linkedin_url)) continue;
      seen.add(c.linkedin_url);
      // Re-stamp provenance to the originating post on this account.
      collected.push({ ...c, signal: { ...c.signal, source_url: postUrl } });
    }
    await page.waitForTimeout(jitter(TIMEOUTS.discoverPageDwell));
  }

  const capped = collected.length >= max;
  return { candidates: collected, next_cursor: capped ? activityUrl : null };
}

/**
 * Read up to `maxPosts` recent post URLs off the activity surface. Each post
 * card exposes a permalink anchor; we canonicalize and de-dup them. Read-only.
 */
async function collectPostUrls(page: PageLike, maxPosts: number): Promise<string[]> {
  const cards = await page.locator(SELECTORS.discover.activityPost).all();
  const urls: string[] = [];
  const seen = new Set<string>();

  for (const card of cards) {
    if (urls.length >= maxPosts) break;
    const urn = await card.getAttribute("data-urn").catch(() => null);
    const activityUrl = postUrlFromUrn(urn);
    if (activityUrl && !seen.has(activityUrl)) {
      seen.add(activityUrl);
      urls.push(activityUrl);
      continue;
    }
    // Fallback: a permalink anchor inside the card.
    const link = card.locator("a[href*='/feed/update/']").first();
    if (await link.isVisible().catch(() => false)) {
      const href = await link.getAttribute("href").catch(() => null);
      const normalized = normalizePostHref(href);
      if (normalized && !seen.has(normalized)) {
        seen.add(normalized);
        urls.push(normalized);
      }
    }
  }
  return urls;
}

/** Build a canonical post permalink from an activity URN attribute, if present. */
export function postUrlFromUrn(urn: string | null): string | null {
  if (!urn) return null;
  const match = urn.match(/urn:li:activity:\d+/);
  if (!match) return null;
  return `https://www.linkedin.com/feed/update/${match[0]}/`;
}

/** Normalize a feed-update href to an absolute LinkedIn URL. */
function normalizePostHref(href: string | null): string | null {
  if (!href) return null;
  try {
    return new URL(href, "https://www.linkedin.com").toString();
  } catch {
    return null;
  }
}
