/** Atomic dispatch of an upstream-approved LinkedIn direct message. */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import {
  evidence,
  finalMutationClick,
  jitter,
  navigateToTarget,
  requireEnabled,
  requireParam,
  type ActionContext,
  type ActionOutcome,
} from "./common.js";
import { findNewOwnedTextEntity, requireProfileOwnership, stableReferences } from "./ownership.js";

export async function message(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const body = requireParam(ctx.params, "message_body");
  const actorProfileUrl = requireParam(ctx.params, "actor_profile_url");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const messageButton = ctx.page
    .getByRole("button", { name: SELECTORS.messageButton })
    .first();

  if (!(await messageButton.isVisible())) {
    throw new Error("message button not visible (not connected, unavailable, or selector drift)");
  }
  await messageButton.click({ timeout: TIMEOUTS.action });

  const thread = ctx.page.locator(SELECTORS.messageThread).first();
  if (!(await thread.isVisible())) throw new Error("message thread not visible after opening the dialog");
  await requireProfileOwnership(
    thread.locator(SELECTORS.messageParticipantLink),
    profileUrl,
    "opened message thread does not belong to the intended prospect",
  );
  const baseline = await stableReferences(thread.locator(SELECTORS.outboundMessageItem));

  const composer = ctx.page.getByRole("textbox", { name: SELECTORS.messageBox }).first();
  if (!(await composer.isVisible())) {
    throw new Error("message composer not visible after opening the dialog");
  }
  await composer.click({ timeout: TIMEOUTS.action });
  await composer.pressSequentially(body, { delay: jitter(60) });

  if (ctx.dryRun) return outcome(ctx, profileUrl, body, true, null);

  const sendButton = ctx.page
    .getByRole("button", { name: SELECTORS.sendMessageButton })
    .first();

  await requireEnabled(sendButton, "send message");
  let externalReference: string | null = null;
  await finalMutationClick(
    ctx,
    profileUrl,
    "send_message",
    () => sendButton.click({ timeout: TIMEOUTS.action }),
    async () => {
      externalReference = await findNewOwnedTextEntity(
        thread.locator(SELECTORS.outboundMessageItem),
        baseline,
        body,
        actorProfileUrl,
        SELECTORS.outboundMessageBody,
        SELECTORS.outboundMessageActorLink,
      );
      return externalReference !== null;
    },
  );
  return outcome(ctx, profileUrl, body, false, externalReference);
}

function outcome(
  ctx: ActionContext,
  profileUrl: string,
  body: string,
  dryRun: boolean,
  externalReference: string | null,
): ActionOutcome {
  const externalEvidence = evidence(ctx, profileUrl, "send_message", !dryRun);
  externalEvidence.read_after_write_verified = externalReference !== null;
  externalEvidence.already_completed = false;
  externalEvidence.completion_kind = dryRun ? "dry_run" : "created_by_attempt";
  externalEvidence.verification_scope = "actor+target_thread+new_message";
  if (externalReference) {
    externalEvidence.external_reference = externalReference;
    externalEvidence.verified_at = new Date().toISOString();
  }

  return {
    result: {
      action: "message",
      profile_url: profileUrl,
      message_length: body.length,
      sent: !dryRun,
      already_completed: false,
    },
    externalEvidence,
    events: [
      {
        event_type: "message_sent",
        payload: { message_length: body.length, dry_run: dryRun },
      },
    ],
  };
}
