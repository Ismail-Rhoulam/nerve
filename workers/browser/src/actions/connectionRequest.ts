/**
 * connectionRequest.ts — atomic action: send a connection request (optionally
 * with an already-human-approved note).
 *
 * Mutating: the single "Send" click dispatches the invitation. Under dry_run we
 * open the modal and type any note but do NOT click Send. The weekly 20-request
 * sub-cap (.docs/05 #3) is enforced in Elixir's ActionCap — NOT here; the worker
 * stays thin and never gates on caps.
 */

import { SELECTORS, TIMEOUTS } from "./selectors.js";
import { evidence, finalMutationClick, jitter, navigateToTarget, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function connectionRequest(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const note = typeof ctx.params.note === "string" ? ctx.params.note : undefined;
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const connectBtn = ctx.page.getByRole("button", { name: SELECTORS.connectButton }).first();
  const present = await connectBtn.isVisible();
  if (!present) {
    throw new Error("connect button not visible on profile (already connected/pending or selector drift)");
  }
  await connectBtn.click({ timeout: TIMEOUTS.action });

  // Optional approved note: open "Add a note", type it (no Send yet).
  if (note && note.length > 0) {
    const addNote = ctx.page.getByRole("button", { name: SELECTORS.addNoteButton }).first();
    if (await addNote.isVisible()) {
      await addNote.click({ timeout: TIMEOUTS.action });
      const noteBox = ctx.page.getByRole("textbox", { name: SELECTORS.noteBox }).first();
      await noteBox.click({ timeout: TIMEOUTS.action });
      await noteBox.pressSequentially(note, { delay: jitter(60) });
    }
  }

  if (ctx.dryRun) {
    return outcome(ctx, profileUrl, note, true);
  }

  const sendButton = ctx.page.getByRole("button", { name: SELECTORS.sendInviteButton }).first();
  await finalMutationClick(ctx, profileUrl, "send_invitation", () =>
    sendButton.click({ timeout: TIMEOUTS.action }),
  );
  return outcome(ctx, profileUrl, note, false);
}

function outcome(ctx: ActionContext, profileUrl: string, note: string | undefined, dryRun: boolean): ActionOutcome {
  return {
    result: {
      action: "connection_request",
      profile_url: profileUrl,
      with_note: Boolean(note),
      sent: !dryRun,
    },
    externalEvidence: evidence(ctx, profileUrl, "send_invitation", !dryRun),
    events: [
      {
        event_type: "connection_requested",
        payload: { profile_url: profileUrl, with_note: Boolean(note), dry_run: dryRun },
      },
    ],
  };
}
