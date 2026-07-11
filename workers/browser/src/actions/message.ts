/** Atomic dispatch of an upstream-approved LinkedIn direct message. */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import {
  evidence,
  finalMutationClick,
  jitter,
  navigateToTarget,
  requireParam,
  type ActionContext,
  type ActionOutcome,
} from "./common.js";

export async function message(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const body = requireParam(ctx.params, "message_body");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const messageButton = ctx.page
    .getByRole("button", { name: SELECTORS.messageButton })
    .first();

  if (!(await messageButton.isVisible())) {
    throw new Error("message button not visible (not connected, unavailable, or selector drift)");
  }
  await messageButton.click({ timeout: TIMEOUTS.action });

  const composer = ctx.page.getByRole("textbox", { name: SELECTORS.messageBox }).first();
  if (!(await composer.isVisible())) {
    throw new Error("message composer not visible after opening the dialog");
  }
  await composer.click({ timeout: TIMEOUTS.action });
  await composer.pressSequentially(body, { delay: jitter(60) });

  if (ctx.dryRun) return outcome(ctx, profileUrl, body, true);

  const sendButton = ctx.page
    .getByRole("button", { name: SELECTORS.sendMessageButton })
    .first();

  await finalMutationClick(ctx, profileUrl, "send_message", () =>
    sendButton.click({ timeout: TIMEOUTS.action }),
  );
  return outcome(ctx, profileUrl, body, false);
}

function outcome(
  ctx: ActionContext,
  profileUrl: string,
  body: string,
  dryRun: boolean,
): ActionOutcome {
  return {
    result: {
      action: "message",
      profile_url: profileUrl,
      message_length: body.length,
      sent: !dryRun,
    },
    externalEvidence: evidence(ctx, profileUrl, "send_message", !dryRun),
    events: [
      {
        event_type: "message_sent",
        payload: { message_length: body.length, dry_run: dryRun },
      },
    ],
  };
}
