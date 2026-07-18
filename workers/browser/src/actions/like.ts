/**
 * like.ts — atomic action: like/react to a post.
 *
 * Mutating: the single "Like" click is the mutation. Under dry_run we locate the
 * react/like button and confirm it but do NOT click it.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { evidence, finalMutationClick, navigateToTarget, requireEnabled, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function like(ctx: ActionContext): Promise<ActionOutcome> {
  const postUrl = requireParam(ctx.params, "post_url");
  await navigateToTarget(ctx.page, postUrl, ctx.params, TIMEOUTS.settle);

  const likeBtn = ctx.page.getByRole("button", { name: SELECTORS.likeButton }).first();
  if (await likeCompleted(ctx)) return outcome(ctx, postUrl, false, true);

  const present = await likeBtn.isVisible();
  if (!present) {
    throw new Error("like button not visible on post (already liked or selector drift)");
  }

  if (ctx.dryRun) {
    return outcome(ctx, postUrl, true, false);
  }

  await requireEnabled(likeBtn, "like");
  await finalMutationClick(
    ctx,
    postUrl,
    "like",
    () => likeBtn.click({ timeout: TIMEOUTS.action }),
    () => likeCompleted(ctx),
  );
  return outcome(ctx, postUrl, false, false);
}

async function likeCompleted(ctx: ActionContext): Promise<boolean> {
  const unlike = ctx.page.getByRole("button", { name: SELECTORS.unlikeButton }).first();
  if (await unlike.isVisible()) return true;

  const like = ctx.page.getByRole("button", { name: SELECTORS.likeButton }).first();
  return (await like.getAttribute("aria-pressed")) === "true";
}

function outcome(ctx: ActionContext, postUrl: string, dryRun: boolean, alreadyCompleted: boolean): ActionOutcome {
  const externalEvidence = evidence(ctx, postUrl, "like", !dryRun && !alreadyCompleted);
  externalEvidence.read_after_write_verified = !dryRun;
  externalEvidence.already_completed = alreadyCompleted;

  return {
    result: { action: "like", post_url: postUrl, clicked: !dryRun && !alreadyCompleted, already_completed: alreadyCompleted },
    externalEvidence,
    events: [{ event_type: "post_liked", payload: { post_url: postUrl, dry_run: dryRun } }],
  };
}
