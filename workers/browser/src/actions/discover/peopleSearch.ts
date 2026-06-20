/**
 * peopleSearch.ts — discovery method: harvest PUBLIC profiles off a LinkedIn
 * people-search result surface, given keywords + ICP filter facets.
 *
 * Read-only: navigates to a search URL the worker builds from the params, then
 * harvests result rows. The worker does NOT score or rank — it returns matches
 * stamped with a `search_match` signal and Elixir applies Fit/Warmth (.docs/04).
 */

import type { PageLike } from "../../session.js";
import type { Candidate, PeopleSearchParams } from "../../types.js";
import { SELECTORS, TIMEOUTS } from "../selectors.js";
import { jitter } from "../common.js";
import { harvestRows, searchAdvance } from "./harvest.js";

const PEOPLE_SEARCH_BASE = "https://www.linkedin.com/search/results/people/";

/**
 * Build the people-search URL from keywords + structured filters. Filters are
 * passed as repeated query params LinkedIn's search surface understands; the
 * facet values themselves are opaque to the worker (Elixir supplies them).
 */
export function buildPeopleSearchUrl(params: PeopleSearchParams): string {
  const url = new URL(PEOPLE_SEARCH_BASE);
  url.searchParams.set("keywords", params.keywords);
  url.searchParams.set("origin", "GLOBAL_SEARCH_HEADER");

  const f = params.filters;
  appendFacet(url, "title", f.title);
  appendFacet(url, "industry", f.industry);
  appendFacet(url, "geoUrn", f.geo);
  appendFacet(url, "companySize", f.company_size);
  return url.toString();
}

function appendFacet(url: URL, key: string, values: string[]): void {
  for (const v of values) {
    const trimmed = v.trim();
    if (trimmed.length > 0) url.searchParams.append(key, trimmed);
  }
}

export interface PeopleSearchResult {
  candidates: Candidate[];
  next_cursor: string | null;
}

export async function peopleSearch(
  page: PageLike,
  params: PeopleSearchParams,
  max: number,
  dryRun: boolean,
): Promise<PeopleSearchResult> {
  const searchUrl = buildPeopleSearchUrl(params);
  await page.goto(searchUrl, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(jitter(TIMEOUTS.settle));

  const { candidates, capped } = await harvestRows(page, {
    max,
    dryRun,
    rowSelector: SELECTORS.discover.searchResultItem,
    signal: { type: "search_match", source_url: searchUrl, detail: params.keywords },
    advance: searchAdvance(page),
  });

  return { candidates, next_cursor: capped ? searchUrl : null };
}
