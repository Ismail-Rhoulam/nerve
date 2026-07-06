/**
 * message.ts - atomic action: send an ALREADY-HUMAN-APPROVED LinkedIn DM.
 *
 * The worker never drafts or decides to message. Elixir passes the approved body
 * after the Outreach approval gate. Under dry_run we open the composer and type
 * the message, but do NOT click Send.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { jitter, navigateToTarget, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function message(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const body = requireParam(ctx.params, "message_body");
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const messageBtn = ctx.page.getByRole("button", { name: SELECTORS.messageButton }).first();
  if (!(await messageBtn.isVisible())) {
    throw new Error("message button not visible on profile (not connected, selector drift, or messaging unavailable)");
  }
  await messageBtn.click({ timeout: TIMEOUTS.action });

  const box = ctx.page.getByRole("textbox", { name: SELECTORS.messageBox }).first();
  if (!(await box.isVisible())) {
    throw new Error("message composer not visible after opening the profile message dialog");
  }
  await box.click({ timeout: TIMEOUTS.action });
  await box.pressSequentially(body, { delay: jitter(60) });

  if (ctx.dryRun) {
    return outcome(profileUrl, body, true);
  }

  await ctx.page.getByRole("button", { name: SELECTORS.sendMessageButton }).first().click({
    timeout: TIMEOUTS.action,
  });
  return outcome(profileUrl, body, false);
}

function outcome(profileUrl: string, body: string, dryRun: boolean): ActionOutcome {
  return {
    result: {
      action: "message",
      profile_url: profileUrl,
      message_length: body.length,
      sent: !dryRun,
    },
    events: [
      {
        event_type: "message_sent",
        payload: { message_length: body.length, dry_run: dryRun },
      },
    ],
  };
}
