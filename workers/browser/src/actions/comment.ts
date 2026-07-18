/**
 * comment.ts — atomic action: post an ALREADY-HUMAN-APPROVED comment on a post.
 *
 * The worker only TYPES the approved `comment_body`; it never drafts and never
 * decides to post. The human approval gate lives upstream in Elixir
 * (Outreach context, .docs/02). Typed with pressSequentially (real keydown/keyup
 * per char), not fill(), so it reads as human.
 *
 * Mutating: the single "Post" click submits. Under dry_run we type the comment
 * into the box but do NOT click Post.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { evidence, finalMutationClick, jitter, navigateToTarget, requireEnabled, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function comment(ctx: ActionContext): Promise<ActionOutcome> {
  const postUrl = requireParam(ctx.params, "post_url");
  const body = requireParam(ctx.params, "comment_body");
  await navigateToTarget(ctx.page, postUrl, ctx.params, TIMEOUTS.settle);

  if (await bodyVisible(ctx, body)) return outcome(ctx, postUrl, body, false, true);

  const box = ctx.page.getByRole("textbox", { name: SELECTORS.commentBox }).first();
  const present = await box.isVisible();
  if (!present) {
    throw new Error("comment box not visible on post (selector drift or commenting disabled)");
  }

  await box.click({ timeout: TIMEOUTS.action });
  await box.pressSequentially(body, { delay: jitter(60) });

  if (ctx.dryRun) {
    return outcome(ctx, postUrl, body, true, false);
  }

  const postButton = ctx.page.getByRole("button", { name: SELECTORS.postCommentButton }).first();
  await requireEnabled(postButton, "post comment");
  await finalMutationClick(ctx, postUrl, "post_comment", () =>
    postButton.click({ timeout: TIMEOUTS.action }),
    () => bodyVisible(ctx, body),
  );
  return outcome(ctx, postUrl, body, false, false);
}

async function bodyVisible(ctx: ActionContext, body: string): Promise<boolean> {
  return ctx.page.getByText
    ? ctx.page.getByText(body, { exact: true }).first().isVisible()
    : false;
}

function outcome(ctx: ActionContext, postUrl: string, body: string, dryRun: boolean, alreadyCompleted: boolean): ActionOutcome {
  const externalEvidence = evidence(ctx, postUrl, "post_comment", !dryRun && !alreadyCompleted);
  externalEvidence.read_after_write_verified = !dryRun;
  externalEvidence.already_completed = alreadyCompleted;

  return {
    result: { action: "comment", post_url: postUrl, comment_length: body.length, posted: !dryRun && !alreadyCompleted, already_completed: alreadyCompleted },
    externalEvidence,
    events: [
      {
        event_type: "comment_posted",
        // Comment text is approved content, but we still keep the event payload
        // PII-lean: length + post_url, not the body. Elixir's PII Gate is the
        // final valve into Plane B (.docs/03); the worker stays conservative.
        payload: { post_url: postUrl, comment_length: body.length, dry_run: dryRun },
      },
    ],
  };
}
