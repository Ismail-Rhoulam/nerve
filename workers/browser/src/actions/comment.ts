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
import { findNewOwnedTextEntity, requireProfileOwnership, stableReferences } from "./ownership.js";

export async function comment(ctx: ActionContext): Promise<ActionOutcome> {
  const postUrl = requireParam(ctx.params, "post_url");
  const body = requireParam(ctx.params, "comment_body");
  const actorProfileUrl = requireParam(ctx.params, "actor_profile_url");
  const targetOwnerProfileUrl = requireParam(ctx.params, "target_owner_profile_url");
  await navigateToTarget(ctx.page, postUrl, ctx.params, TIMEOUTS.settle);

  const post = ctx.page.locator(SELECTORS.postRoot).first();
  if (!(await post.isVisible())) throw new Error("target post is not visible");
  await requireProfileOwnership(
    post.locator(SELECTORS.postOwnerLink),
    targetOwnerProfileUrl,
    "target post owner does not match the approved prospect",
  );
  const baseline = await stableReferences(post.locator(SELECTORS.commentItem));

  const box = ctx.page.getByRole("textbox", { name: SELECTORS.commentBox }).first();
  const present = await box.isVisible();
  if (!present) {
    throw new Error("comment box not visible on post (selector drift or commenting disabled)");
  }

  await box.click({ timeout: TIMEOUTS.action });
  await box.pressSequentially(body, { delay: jitter(60) });

  if (ctx.dryRun) {
    return outcome(ctx, postUrl, body, true, null);
  }

  const postButton = ctx.page.getByRole("button", { name: SELECTORS.postCommentButton }).first();
  await requireEnabled(postButton, "post comment");
  let externalReference: string | null = null;
  await finalMutationClick(
    ctx,
    postUrl,
    "post_comment",
    () => postButton.click({ timeout: TIMEOUTS.action }),
    async () => {
      externalReference = await findNewOwnedTextEntity(
        post.locator(SELECTORS.commentItem),
        baseline,
        body,
        actorProfileUrl,
        SELECTORS.commentBody,
        SELECTORS.commentActorLink,
      );
      return externalReference !== null;
    },
  );
  return outcome(ctx, postUrl, body, false, externalReference);
}

function outcome(ctx: ActionContext, postUrl: string, body: string, dryRun: boolean, externalReference: string | null): ActionOutcome {
  const externalEvidence = evidence(ctx, postUrl, "post_comment", !dryRun);
  externalEvidence.read_after_write_verified = externalReference !== null;
  externalEvidence.already_completed = false;
  externalEvidence.completion_kind = dryRun ? "dry_run" : "created_by_attempt";
  externalEvidence.verification_scope = "actor+target_post+new_comment";
  if (externalReference) {
    externalEvidence.external_reference = externalReference;
    externalEvidence.verified_at = new Date().toISOString();
  }

  return {
    result: { action: "comment", post_url: postUrl, comment_length: body.length, posted: !dryRun, already_completed: false },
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
