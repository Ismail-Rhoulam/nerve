import { proxyFingerprint, readEgressIdentity } from "./egress.js";
import { resolveProxy } from "./proxy.js";
import {
  checkSessionHealth,
  installSessionState,
  removeSessionState,
  saveSession,
  sessionPathFor,
  type BrowserContextLike,
  type BrowserLauncher,
  type BrowserLike,
} from "./session.js";
import type { SessionValidationRequest, SessionValidationResponse } from "./types.js";

const CURRENT_IDENTITY_URL = "https://www.linkedin.com/in/me/";

export interface RunSessionValidationDeps {
  launcher: BrowserLauncher;
  sessionPath?: (linkedinAccountId: string) => string;
}

export async function runSessionValidation(
  req: SessionValidationRequest,
  deps: RunSessionValidationDeps,
): Promise<SessionValidationResponse> {
  const storageStatePath = (deps.sessionPath ?? sessionPathFor)(req.linkedin_account_id);
  const proxy = resolveProxy(req.proxy_url);
  let browser: BrowserLike | undefined;
  let context: BrowserContextLike | undefined;

  try {
    await installSessionState(storageStatePath, req.storage_state);
    browser = await deps.launcher.launch({
      channel: "chrome",
      headless: true,
      storageStatePath,
      proxy,
      locale: req.locale,
      timezoneId: req.timezone_id,
    });
    context = await browser.newContext({
      storageState: storageStatePath,
      proxy,
      locale: req.locale,
      timezoneId: req.timezone_id,
      viewport: { width: 1280, height: 800 },
    });
    context.setDefaultTimeout(45_000);
    const page = await context.newPage();
    const health = await checkSessionHealth(page);

    if (health !== "ok") {
      return { ok: false, session_health: health, error: `session_${health}`, reauth_required: true };
    }

    const egress = await readEgressIdentity(page);
    const fingerprint = proxyFingerprint(req.proxy_url, egress.ip);

    if (req.expected_egress_ip && req.expected_egress_ip !== egress.ip) {
      return { ok: false, session_health: "ok", error: "proxy_egress_mismatch" };
    }
    if (req.expected_proxy_fingerprint && req.expected_proxy_fingerprint !== fingerprint) {
      return { ok: false, session_health: "ok", error: "proxy_fingerprint_mismatch" };
    }
    if (egress.timezone !== req.timezone_id) {
      return { ok: false, session_health: "ok", error: "proxy_timezone_mismatch" };
    }

    await page.goto(CURRENT_IDENTITY_URL, { waitUntil: "domcontentloaded", timeout: 45_000 });
    const actual = canonicalProfile(page.url());
    const expected = canonicalProfile(req.expected_profile_url);
    if (!actual || !expected || actual.identifier !== expected.identifier) {
      return { ok: false, session_health: "ok", error: "linkedin_identity_mismatch" };
    }

    const storageState = await saveSession(context, storageStatePath);
    return {
      ok: true,
      session_health: "ok",
      authenticated_profile_url: actual.url,
      profile_identifier: actual.identifier,
      egress_ip: egress.ip,
      egress_timezone: egress.timezone,
      egress_country: egress.country,
      proxy_fingerprint: fingerprint,
      connection_version: req.connection_version,
      storage_state: storageState,
    };
  } finally {
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
    await removeSessionState(storageStatePath).catch(() => {});
  }
}

function canonicalProfile(value: string): { identifier: string; url: string } | null {
  const url = new URL(value);
  if (!["linkedin.com", "www.linkedin.com"].includes(url.hostname.toLowerCase())) return null;
  const match = url.pathname.match(/^\/in\/([^/?#]+)\/?$/);
  if (!match?.[1]) return null;
  const identifier = decodeURIComponent(match[1]).toLowerCase();
  return { identifier, url: `https://www.linkedin.com/in/${encodeURIComponent(identifier)}/` };
}
