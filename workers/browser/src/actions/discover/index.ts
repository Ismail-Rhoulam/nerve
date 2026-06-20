/**
 * actions/discover/index.ts — exhaustive dispatch from the validated discovery
 * `method` to its read-only harvester. The `never` default makes the build fail
 * if a new DiscoverMethod is added without a handler here.
 *
 * Mirrors actions/index.ts (one job → one surface), but every handler is
 * READ-ONLY: navigate + harvest PUBLIC fields, never a mutating click. Filtering,
 * scoring and dedup all live in Elixir — the worker stays thin.
 */

import type { PageLike } from "../../session.js";
import type { Candidate, DiscoverRequest } from "../../types.js";
import { peopleSearch } from "./peopleSearch.js";
import { postEngagers } from "./postEngagers.js";
import { accountActivity } from "./accountActivity.js";

export interface DiscoverOutcome {
  candidates: Candidate[];
  next_cursor: string | null;
}

/**
 * Run the requested discovery method against a healthy sourcing session's page.
 * `req` is the already-validated discriminated union, so each branch's params
 * are correctly typed without re-parsing.
 */
export function dispatchDiscover(page: PageLike, req: DiscoverRequest): Promise<DiscoverOutcome> {
  switch (req.method) {
    case "post_engagers":
      return postEngagers(page, req.params, req.max, req.dry_run);
    case "account_activity":
      return accountActivity(page, req.params, req.max, req.dry_run);
    case "people_search":
      return peopleSearch(page, req.params, req.max, req.dry_run);
    default: {
      const _exhaustive: never = req;
      throw new Error(`unhandled discover method: ${String(_exhaustive)}`);
    }
  }
}
