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
import { evidence, finalMutationClick, jitter, navigateToTarget, requireEnabled, requireParam, type ActionContext, type ActionOutcome } from "./common.js";

export async function connectionRequest(ctx: ActionContext): Promise<ActionOutcome> {
  const profileUrl = requireParam(ctx.params, "profile_url");
  const note = typeof ctx.params.note === "string" ? ctx.params.note : undefined;
  await navigateToTarget(ctx.page, profileUrl, ctx.params, TIMEOUTS.settle);

  const connectBtn = ctx.page.getByRole("button", { name: SELECTORS.connectButton }).first();
  const present = await connectBtn.isVisible();
  if (!present) {
    const state = await existingConnectionState(ctx);
    if (state) return outcome(ctx, profileUrl, note, false, true, state);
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
    return outcome(ctx, profileUrl, note, true, false, "dry_run");
  }

  const sendButton = ctx.page.getByRole("button", { name: SELECTORS.sendInviteButton }).first();
  await requireEnabled(sendButton, "send invitation");
  await finalMutationClick(ctx, profileUrl, "send_invitation", () =>
    sendButton.click({ timeout: TIMEOUTS.action }),
    () => invitationPending(ctx),
  );
  return outcome(ctx, profileUrl, note, false, false, "invitation_created_by_attempt");
}

async function invitationPending(ctx: ActionContext): Promise<boolean> {
  const pending = ctx.page.getByRole("button", { name: SELECTORS.pendingInviteButton }).first();
  return pending.isVisible();
}

async function existingConnectionState(ctx: ActionContext): Promise<"preexisting_pending" | "already_connected" | null> {
  if (await invitationPending(ctx)) return "preexisting_pending";
  if (await ctx.page.getByRole("button", { name: SELECTORS.messageButton }).first().isVisible()) {
    return "already_connected";
  }
  return null;
}

function outcome(ctx: ActionContext, profileUrl: string, note: string | undefined, dryRun: boolean, alreadyCompleted: boolean, completionKind: string): ActionOutcome {
  const externalEvidence = evidence(ctx, profileUrl, "send_invitation", !dryRun && !alreadyCompleted);
  externalEvidence.read_after_write_verified = !dryRun;
  externalEvidence.already_completed = alreadyCompleted;
  externalEvidence.completion_kind = completionKind;
  externalEvidence.verification_scope = "target_profile+invitation_state";

  return {
    result: {
      action: "connection_request",
      profile_url: profileUrl,
      with_note: Boolean(note),
      sent: !dryRun && !alreadyCompleted,
      already_completed: alreadyCompleted,
    },
    externalEvidence,
    events: [
      {
        event_type: alreadyCompleted ? "connection_preexisting" : "connection_requested",
        payload: { profile_url: profileUrl, with_note: Boolean(note), dry_run: dryRun },
      },
    ],
  };
}
