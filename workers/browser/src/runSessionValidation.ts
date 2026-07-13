import { createHash } from "node:crypto";
import { isIP } from "node:net";
import { resolveProxy } from "./proxy.js";
import {
  checkSessionHealth,
  installSessionState,
  saveSession,
  sessionPathFor,
  type BrowserContextLike,
  type BrowserLauncher,
  type BrowserLike,
} from "./session.js";
import type { SessionValidationRequest, SessionValidationResponse } from "./types.js";

const EGRESS_CHECK_URL = process.env.EGRESS_CHECK_URL ?? "https://ipapi.co/json/";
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
      storage_state: storageState,
    };
  } finally {
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
  }
}

async function readEgressIdentity(page: Awaited<ReturnType<BrowserContextLike["newPage"]>>) {
  await page.goto(EGRESS_CHECK_URL, { waitUntil: "domcontentloaded", timeout: 45_000 });
  const raw = await page.locator("body").first().textContent({ timeout: 10_000 });
  if (!raw) throw new Error("proxy egress response was empty");

  const body = JSON.parse(raw) as Record<string, unknown>;
  const ip = typeof body.ip === "string" ? body.ip : "";
  const timezone = typeof body.timezone === "string" ? body.timezone : "";
  const country = typeof body.country_code === "string" ? body.country_code : null;
  if (!isIP(ip) || !timezone) throw new Error("proxy egress response was invalid");
  return { ip, timezone, country };
}

function canonicalProfile(value: string): { identifier: string; url: string } | null {
  const url = new URL(value);
  if (!["linkedin.com", "www.linkedin.com"].includes(url.hostname.toLowerCase())) return null;
  const match = url.pathname.match(/^\/in\/([^/?#]+)\/?$/);
  if (!match?.[1]) return null;
  const identifier = decodeURIComponent(match[1]).toLowerCase();
  return { identifier, url: `https://www.linkedin.com/in/${encodeURIComponent(identifier)}/` };
}

function proxyFingerprint(proxyUrl: string, egressIp: string): string {
  const url = new URL(proxyUrl);
  const port = url.port || (url.protocol === "https:" ? "443" : "80");
  const endpoint = `${url.protocol}//${url.username}@${url.hostname.toLowerCase()}:${port}|${egressIp}`;
  return createHash("sha256").update(endpoint).digest("hex");
}
