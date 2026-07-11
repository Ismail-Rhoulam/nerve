/**
 * like.ts — atomic action: like/react to a post.
 *
 * Mutating: the single "Like" click is the mutation. Under dry_run we locate the
 * react/like button and confirm it but do NOT click it.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { evidence, finalMutationClick, navigateToTarget, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function like(ctx: ActionContext): Promise<ActionOutcome> {
  const postUrl = requireParam(ctx.params, "post_url");
  await navigateToTarget(ctx.page, postUrl, ctx.params, TIMEOUTS.settle);

  const likeBtn = ctx.page.getByRole("button", { name: SELECTORS.likeButton }).first();
  const present = await likeBtn.isVisible();
  if (!present) {
    throw new Error("like button not visible on post (already liked or selector drift)");
  }

  if (ctx.dryRun) {
    return outcome(ctx, postUrl, true);
  }

  await finalMutationClick(ctx, postUrl, "like", () => likeBtn.click({ timeout: TIMEOUTS.action }));
  return outcome(ctx, postUrl, false);
}

function outcome(ctx: ActionContext, postUrl: string, dryRun: boolean): ActionOutcome {
  return {
    result: { action: "like", post_url: postUrl, clicked: !dryRun },
    externalEvidence: evidence(ctx, postUrl, "like", !dryRun),
    events: [{ event_type: "post_liked", payload: { post_url: postUrl, dry_run: dryRun } }],
  };
}
