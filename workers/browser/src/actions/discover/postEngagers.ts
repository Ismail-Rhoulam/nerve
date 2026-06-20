/**
 * postEngagers.ts — discovery method: harvest the PUBLIC profiles of people who
 * engaged with a single post (commenters and/or reactors).
 *
 * Read-only: navigates to the post, optionally opens the (read-only) reactions
 * surface, and harvests engager rows. Commenters carry a `commented` signal,
 * reactors a `reacted` signal — Elixir uses the signal as warmth input (.docs/04).
 * The post URL is the provenance stamped on every candidate.
 */

import type { PageLike } from "../../session.js";
import type { Candidate, EngagerInclude, PostEngagersParams } from "../../types.js";
import { SELECTORS, TIMEOUTS } from "../selectors.js";
import { jitter } from "../common.js";
import { harvestRows } from "./harvest.js";

export interface PostEngagersResult {
  candidates: Candidate[];
  next_cursor: string | null;
}

export async function postEngagers(
  page: PageLike,
  params: PostEngagersParams,
  max: number,
  dryRun: boolean,
): Promise<PostEngagersResult> {
  await page.goto(params.post_url, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(jitter(TIMEOUTS.settle));

  const include = new Set<EngagerInclude>(params.include);
  const collected: Candidate[] = [];
  const seen = new Set<string>();
  let capped = false;

  // Commenters: each comment item carries its author's profile link inline.
  if (include.has("commenters") && collected.length < max) {
    const { candidates, capped: c } = await harvestRows(page, {
      max: max - collected.length,
      dryRun,
      rowSelector: SELECTORS.discover.commentItem,
      signal: { type: "commented", source_url: params.post_url, detail: "post_comment" },
    });
    mergeUnique(collected, seen, candidates);
    capped = capped || c;
  }

  // Reactors: open the (read-only) reactions surface, then harvest rows.
  if (include.has("reactors") && collected.length < max) {
    const opened = await openReactions(page);
    if (opened) {
      const { candidates, capped: c } = await harvestRows(page, {
        max: max - collected.length,
        dryRun,
        rowSelector: SELECTORS.discover.reactionRow,
        signal: { type: "reacted", source_url: params.post_url, detail: "post_reaction" },
      });
      mergeUnique(collected, seen, candidates);
      capped = capped || c;
    }
  }

  return { candidates: collected, next_cursor: capped ? params.post_url : null };
}

/**
 * Open the post's reactions surface (the "see who reacted" entry point). This
 * only expands a read-only list — it never reacts to the post. Returns false if
 * the control is absent (no reactions / selector drift), so the caller skips it.
 */
async function openReactions(page: PageLike): Promise<boolean> {
  const button = page.getByRole("button", { name: SELECTORS.discover.reactionsButton }).first();
  if (!(await button.isVisible().catch(() => false))) return false;
  await button.click({ timeout: TIMEOUTS.action }).catch(() => undefined);
  await page.waitForTimeout(jitter(TIMEOUTS.settle));
  return true;
}

/** Append candidates not already collected (within-surface dedup only). */
function mergeUnique(into: Candidate[], seen: Set<string>, more: Candidate[]): void {
  for (const c of more) {
    if (seen.has(c.linkedin_url)) continue;
    seen.add(c.linkedin_url);
    into.push(c);
  }
}
