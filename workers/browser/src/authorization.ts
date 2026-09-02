import type { ExecuteRequest } from "./types.js";

const AUTHORIZATION_TIMEOUT_MS = 5_000;

export async function authorizeMutation(
  req: ExecuteRequest,
  appBaseUrl = process.env.APP_INTERNAL_URL ?? "http://127.0.0.1:4000",
): Promise<void> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), AUTHORIZATION_TIMEOUT_MS);

  try {
    const response = await fetch(
      `${appBaseUrl.replace(/\/$/, "")}/internal/browser/authorize`,
      {
        method: "POST",
        headers: {
          authorization: `Bearer ${req.authorization_token}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({ action_attempt_id: req.action_attempt_id }),
        signal: controller.signal,
      },
    );

    if (response.status !== 204) {
      throw new Error(`mutation_authorization_denied:${response.status}`);
    }
  } finally {
    clearTimeout(timeout);
  }
}
