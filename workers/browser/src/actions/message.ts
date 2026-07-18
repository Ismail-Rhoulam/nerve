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

export async function message(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const body = requireParam(ctx.params, "message_body");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  if (await bodyVisible(ctx, body)) return outcome(ctx, profileUrl, body, false, true);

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

  if (ctx.dryRun) return outcome(ctx, profileUrl, body, true, false);

  const sendButton = ctx.page
    .getByRole("button", { name: SELECTORS.sendMessageButton })
    .first();

  await requireEnabled(sendButton, "send message");
  await finalMutationClick(
    ctx,
    profileUrl,
    "send_message",
    () => sendButton.click({ timeout: TIMEOUTS.action }),
    () => bodyVisible(ctx, body),
  );
  return outcome(ctx, profileUrl, body, false, false);
}

async function bodyVisible(ctx: ActionContext, body: string): Promise<boolean> {
  return ctx.page.getByText
    ? ctx.page.getByText(body, { exact: true }).first().isVisible()
    : false;
}

function outcome(
  ctx: ActionContext,
  profileUrl: string,
  body: string,
  dryRun: boolean,
  alreadyCompleted: boolean,
): ActionOutcome {
  const externalEvidence = evidence(ctx, profileUrl, "send_message", !dryRun && !alreadyCompleted);
  externalEvidence.read_after_write_verified = !dryRun;
  externalEvidence.already_completed = alreadyCompleted;

  return {
    result: {
      action: "message",
      profile_url: profileUrl,
      message_length: body.length,
      sent: !dryRun && !alreadyCompleted,
      already_completed: alreadyCompleted,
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
