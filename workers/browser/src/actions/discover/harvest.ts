/**
 * harvest.ts — shared read-only harvesting helpers for the discovery seam.
 *
 * Discovery NEVER mutates LinkedIn state. These helpers only navigate, dwell,
 * read text/attributes off the rendered surface, and (for search) click a
 * read-only "show more results" pagination control. The candidate cap (`max`)
 * and the hard pagination ceiling (DISCOVER_LIMITS) bound every loop so a
 * harvest can never unbounded-scroll — surgical, low volume (.docs/05).
 *
 * All filtering / scoring / dedup is Elixir's job. The worker reports PUBLIC
 * fields as it reads them and fabricates nothing (unread fields are null).
 */

import type { LocatorLike, PageLike } from "../../session.js";
import type { Candidate, CandidateSignal } from "../../types.js";
import { SELECTORS, TIMEOUTS, DISCOVER_LIMITS } from "../selectors.js";
import { jitter } from "../common.js";

/** Canonicalize a LinkedIn profile URL to its stable `/in/<vanity>` form so
 * Elixir's dedup keys on a single shape. Returns null if it isn't a member URL. */
export function canonicalizeProfileUrl(href: string | null): string | null {
  if (!href) return null;
  let url: URL;
  try {
    url = new URL(href, "https://www.linkedin.com");
  } catch {
    return null;
  }
  const match = url.pathname.match(/\/in\/([^/?#]+)/);
  if (!match) return null;
  const vanity = match[1];
  if (!vanity) return null;
  return `https://www.linkedin.com/in/${vanity}/`;
}

/** Trim + collapse whitespace; return null for an empty/absent string. */
export function cleanText(text: string | null): string | null {
  if (text === null) return null;
  const trimmed = text.replace(/\s+/g, " ").trim();
  return trimmed.length > 0 ? trimmed : null;
}

/** Read the first matching child's text within a row, resilient to absence. */
async function readField(row: LocatorLike, selector: string): Promise<string | null> {
  const node = row.locator(selector).first();
  if (!(await node.isVisible().catch(() => false))) return null;
  return cleanText(await node.textContent().catch(() => null));
}

/**
 * Extract ONE candidate from a result/engager row. Returns null when the row
 * carries no resolvable member profile link (e.g. an ad/promo row) — the caller
 * skips it rather than emitting a candidate with no identity.
 */
export async function extractCandidate(
  row: LocatorLike,
  signal: CandidateSignal,
): Promise<Candidate | null> {
  const link = row.locator(SELECTORS.discover.profileLink).first();
  if (!(await link.isVisible().catch(() => false))) return null;

  const href = await link.getAttribute("href").catch(() => null);
  const linkedinUrl = canonicalizeProfileUrl(href);
  if (!linkedinUrl) return null;

  const fullName = await readField(row, SELECTORS.discover.nameText);
  const headline = await readField(row, SELECTORS.discover.headlineText);
  const location = await readField(row, SELECTORS.discover.locationText);

  return {
    linkedin_url: linkedinUrl,
    full_name: fullName,
    headline,
    // title/company are not separately exposed on list surfaces; Elixir parses
    // them from the headline (or a later profile visit). The worker stays thin.
    title: null,
    company: null,
    location,
    signal,
  };
}

export interface HarvestRowsOptions {
  /** Hard cap on candidates returned (the caller's `max`). */
  max: number;
  /** dry_run parses the first page only — no aggressive pagination. */
  dryRun: boolean;
  /** Selector for the row container to harvest on each page. */
  rowSelector: string;
  /** The signal stamped on every candidate from this surface. */
  signal: CandidateSignal;
  /** Optional read-only "load more" advance; returns false when exhausted. */
  advance?: () => Promise<boolean>;
}

export interface HarvestResult {
  candidates: Candidate[];
  /** True when the harvest stopped because `max` was hit (more may remain). */
  capped: boolean;
}

/**
 * Page through a result surface, extracting candidates row-by-row, until either
 * `max` is reached, the surface is exhausted, or the hard pagination ceiling is
 * hit. Never unbounded-scrolls: the page-pass count is bounded by DISCOVER_LIMITS
 * (and to a single pass under dry_run).
 */
export async function harvestRows(
  page: PageLike,
  opts: HarvestRowsOptions,
): Promise<HarvestResult> {
  const candidates: Candidate[] = [];
  const seenOnSurface = new Set<string>(); // within-surface only; cross-surface dedup is Elixir's
  const maxPages = opts.dryRun ? DISCOVER_LIMITS.dryRunMaxPages : DISCOVER_LIMITS.maxPages;

  for (let pageNum = 0; pageNum < maxPages; pageNum += 1) {
    const rows = await page.locator(opts.rowSelector).all();
    for (const row of rows) {
      if (candidates.length >= opts.max) {
        return { candidates, capped: true };
      }
      const candidate = await extractCandidate(row, opts.signal);
      if (!candidate) continue;
      // Guard against the same row appearing twice across pagination passes.
      if (seenOnSurface.has(candidate.linkedin_url)) continue;
      seenOnSurface.add(candidate.linkedin_url);
      candidates.push(candidate);
    }

    if (candidates.length >= opts.max) {
      return { candidates, capped: true };
    }
    if (opts.dryRun || !opts.advance) break;

    const advanced = await opts.advance();
    if (!advanced) break;
    await page.waitForTimeout(jitter(TIMEOUTS.discoverPageDwell));
  }

  return { candidates, capped: candidates.length >= opts.max };
}

/**
 * Build a read-only "load more results" advance for a search surface: click the
 * paginate-forward control if present/visible, settle, and report whether it
 * advanced. This control loads more results — it does NOT mutate any account
 * state, so it is safe within the read-only sourcing contract.
 */
export function searchAdvance(page: PageLike): () => Promise<boolean> {
  return async () => {
    const next = page.getByRole("button", { name: SELECTORS.discover.searchNextButton }).first();
    if (!(await next.isVisible().catch(() => false))) return false;
    await next.click({ timeout: TIMEOUTS.action }).catch(() => undefined);
    return true;
  };
}
