/**
 * follow.ts — atomic action: follow a prospect from their profile.
 *
 * Mutating: the single "Follow" click is the mutation. Under dry_run we locate
 * the button and confirm it is present/visible but do NOT click it.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { evidence, finalMutationClick, navigateToTarget, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function follow(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const followBtn = ctx.page.getByRole("button", { name: SELECTORS.followButton }).first();
  const present = await followBtn.isVisible();
  if (!present) {
    throw new Error("follow button not visible on profile (already following or selector drift)");
  }

  if (ctx.dryRun) {
    return outcome(ctx, profileUrl, true);
  }

  await finalMutationClick(ctx, profileUrl, "follow", () => followBtn.click({ timeout: TIMEOUTS.action }));
  return outcome(ctx, profileUrl, false);
}

function outcome(ctx: ActionContext, profileUrl: string, dryRun: boolean): ActionOutcome {
  return {
    result: { action: "follow", profile_url: profileUrl, clicked: !dryRun },
    externalEvidence: evidence(ctx, profileUrl, "follow", !dryRun),
    events: [{ event_type: "followed", payload: { profile_url: profileUrl, dry_run: dryRun } }],
  };
}
