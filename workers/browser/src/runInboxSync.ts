import { resolveProxy } from "./proxy.js";
import { proxyFingerprint, readEgressIdentity } from "./egress.js";
import {
  checkSessionHealth,
  installSessionState,
  removeSessionState,
  saveSession,
  sessionPathFor,
  type BrowserLauncher,
  type BrowserLike,
  type BrowserContextLike,
} from "./session.js";
import { SELECTORS, TIMEOUTS } from "./actions/selectors.js";
import type { InboxMessage, InboxSyncRequest, InboxSyncResponse } from "./types.js";

const MESSAGING_URL = "https://www.linkedin.com/messaging/";

export interface RunInboxSyncDeps {
  launcher: BrowserLauncher;
  sessionPath?: (linkedinAccountId: string) => string;
}

export async function runInboxSync(req: InboxSyncRequest, deps: RunInboxSyncDeps): Promise<InboxSyncResponse> {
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
    context = await browser.newContext({ storageState: storageStatePath, proxy, locale: req.locale, timezoneId: req.timezone_id });
    context.setDefaultTimeout(TIMEOUTS.action);
    const page = await context.newPage();
    const health = await checkSessionHealth(page);
    if (health !== "ok") return { ok: false, session_health: health, reauth_required: true };

    const egress = await readEgressIdentity(page);
    const fingerprint = proxyFingerprint(req.proxy_url, egress.ip);
    if (egress.ip !== req.expected_egress_ip) throw new Error("proxy_egress_mismatch");
    if (fingerprint !== req.expected_proxy_fingerprint) {
      throw new Error("proxy_fingerprint_mismatch");
    }
    if (egress.timezone !== req.timezone_id) throw new Error("proxy_timezone_mismatch");

    await page.goto(MESSAGING_URL, { waitUntil: "domcontentloaded", timeout: TIMEOUTS.action });
    await page.waitForTimeout(TIMEOUTS.settle);
    const rows = await page.locator(SELECTORS.inbox.threadRow).all();
    const messages: InboxMessage[] = [];

    for (const row of rows.slice(0, req.max_threads)) {
      const profileUrl = await row.locator(SELECTORS.inbox.participantLink).first().getAttribute("href");
      if (!profileUrl) continue;
      await row.click({ timeout: TIMEOUTS.action });
      await page.waitForTimeout(TIMEOUTS.settle);
      const items = await page.locator(SELECTORS.inbox.messageItem).all();
      const latest = items.at(-1);
      if (!latest) continue;
      const body = (await latest.locator(SELECTORS.inbox.messageBody).first().textContent())?.trim();
      if (!body) continue;
      const occurredAt = (await latest.locator(SELECTORS.inbox.messageTime).first().getAttribute("datetime")) ?? new Date().toISOString();
      const externalRef = (await latest.getAttribute("data-event-urn")) ?? `${profileUrl}:${occurredAt}:${body.length}`;
      messages.push({ external_ref: externalRef, participant_profile_url: new URL(profileUrl, "https://www.linkedin.com").toString(), body, occurred_at: occurredAt });
    }

    const storageState = await saveSession(context, storageStatePath);
    return {
      ok: true,
      session_health: "ok",
      messages,
      storage_state: storageState,
      egress_ip: egress.ip,
      egress_timezone: egress.timezone,
      proxy_fingerprint: fingerprint,
      connection_version: req.connection_version,
    };
  } finally {
    if (context) await context.close().catch(() => undefined);
    if (browser) await browser.close().catch(() => undefined);
    await removeSessionState(storageStatePath).catch(() => undefined);
  }
}
