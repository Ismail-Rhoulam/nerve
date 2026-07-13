import { describe, expect, it } from "vitest";
import { withAccountMutex } from "../src/accountMutex.js";

describe("per-account session serialization", () => {
  it("never overlaps a concurrent action and inbox sync for the same account", async () => {
    const events: string[] = [];
    let releaseAction!: () => void;
    const actionGate = new Promise<void>((resolve) => { releaseAction = resolve; });

    const action = withAccountMutex("account-1", async () => {
      events.push("action:start");
      await actionGate;
      events.push("action:end");
    });

    const inbox = withAccountMutex("account-1", async () => {
      events.push("inbox:start");
      events.push("inbox:end");
    });

    await Promise.resolve();
    await Promise.resolve();
    expect(events).toEqual(["action:start"]);

    releaseAction();
    await Promise.all([action, inbox]);
    expect(events).toEqual(["action:start", "action:end", "inbox:start", "inbox:end"]);
  });
});
