/**
 * profileView.ts — atomic action: visit a prospect's profile.
 *
 * A profile view is non-mutating (no click), so it behaves identically under
 * dry_run. A real visit dwells for a human-plausible moment so the visit reads
 * as human; the dwell is jittered (.docs/05 #8 — no fixed timing pattern).
 */

import { TIMEOUTS } from "./selectors.js";
import { evidence, jitter, navigateToTarget, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function profileView(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  // A real visit lingers on the page before moving on.
  await ctx.page.waitForTimeout(jitter(TIMEOUTS.profileDwell));

  return {
    result: { action: "profile_view", profile_url: profileUrl, landed_url: ctx.page.url() },
    externalEvidence: evidence(ctx, profileUrl, null, false),
    events: [
      {
        event_type: "profile_viewed",
        payload: { profile_url: profileUrl, dry_run: ctx.dryRun },
      },
    ],
  };
}
