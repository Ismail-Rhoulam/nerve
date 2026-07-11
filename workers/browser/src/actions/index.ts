/**
 * actions/index.ts — exhaustive dispatch from the validated `action` to its
 * atomic handler. The `never` default makes the build fail if a new Action enum
 * member is added without a handler here (one job → one atomic action).
 */

import type { Action } from "../types.js";
import { profileView } from "./profileView.js";
import { follow } from "./follow.js";
import { like } from "./like.js";
import { comment } from "./comment.js";
import { connectionRequest } from "./connectionRequest.js";
import { message } from "./message.js";
import type { ActionContext, ActionOutcome } from "./common.js";

export type { ActionContext, ActionOutcome } from "./common.js";

export function dispatchAction(action: Action, ctx: ActionContext): Promise<ActionOutcome> {
  switch (action) {
    case "profile_view":
      return profileView(ctx);
    case "follow":
      return follow(ctx);
    case "like":
      return like(ctx);
    case "comment":
      return comment(ctx);
    case "connection_request":
      return connectionRequest(ctx);
    case "message":
      return message(ctx);
    default: {
      const _exhaustive: never = action;
      throw new Error(`unhandled action: ${String(_exhaustive)}`);
    }
  }
}
