/**
 * session.ts — the user's session is what persists, not a browser process.
 *
 * Responsibilities:
 *   1. Resolve a per-user storageState path under SESSIONS_DIR (one JSON per user).
 *   2. Load it into Playwright at context creation; save the REFRESHED state back
 *      to the same path after a successful action so rotated cookies carry forward.
 *   3. Health-check the hydrated session BEFORE acting — a hydrated session may be
 *      expired or challenged (checkpoint/captcha). Acting on a dead session is the
 *      fastest way to burn an account (.docs/02-architecture.md, .docs/05-safety.md),
 *      so we classify it and route to re-auth instead.
 *
 * The Playwright surface the rest of the worker touches is narrowed to the small
 * `PageLike` / `BrowserContextLike` interfaces below. Real Playwright satisfies
 * them; tests inject a mock that satisfies them too — no real LinkedIn in tests.
 */

import { mkdir, rename, rm, writeFile } from "node:fs/promises";
import { randomUUID } from "node:crypto";
import path from "node:path";
import { StorageStateSchema, type SessionHealth, type StorageState } from "./types.js";

/** Ephemeral memory-backed workspace. PostgreSQL remains the durable session source. */
export const SESSIONS_DIR = process.env.SESSIONS_DIR ?? "/dev/shm/nerve-sessions";

/** Playwright's per-context proxy config (subset we use). */
export interface PlaywrightProxy {
  server: string;
  username?: string;
  password?: string;
}

/** Minimal Locator surface used by the worker (resilient probes only). */
export interface LocatorLike {
  first(): LocatorLike;
  isVisible(): Promise<boolean>;
  isEnabled?(): Promise<boolean>;
  click(opts?: { timeout?: number }): Promise<void>;
  pressSequentially(text: string, opts?: { delay?: number }): Promise<void>;
  fill(text: string): Promise<void>;
  /** Read-only harvesting primitives (discovery seam — never mutating). */
  count(): Promise<number>;
  all(): Promise<LocatorLike[]>;
  /** Scoped sub-query within this locator (resolve a field inside a row). */
  locator(selector: string): LocatorLike;
  textContent(opts?: { timeout?: number }): Promise<string | null>;
  getAttribute(name: string, opts?: { timeout?: number }): Promise<string | null>;
}

/** Minimal Page surface used by the worker. */
export interface PageLike {
  goto(url: string, opts?: { waitUntil?: string; timeout?: number }): Promise<unknown>;
  url(): string;
  waitForTimeout(ms: number): Promise<void>;
  getByRole(role: string, opts?: { name?: string | RegExp }): LocatorLike;
  getByText?(text: string, opts?: { exact?: boolean }): LocatorLike;
  locator(selector: string): LocatorLike;
}

/** Minimal BrowserContext surface used by the worker. */
export interface BrowserContextLike {
  newPage(): Promise<PageLike>;
  setDefaultTimeout(ms: number): void;
  storageState(opts?: { path?: string; indexedDB?: boolean }): Promise<unknown>;
  close(): Promise<void>;
}

/** Minimal Browser surface used by the worker. */
export interface BrowserLike {
  newContext(opts: {
    storageState?: string;
    proxy?: PlaywrightProxy;
    locale?: string;
    timezoneId?: string;
    viewport?: { width: number; height: number };
  }): Promise<BrowserContextLike>;
  close(): Promise<void>;
}

/** A launcher abstraction so the real Chromium can be swapped for a mock in tests. */
export interface BrowserLauncher {
  launch(opts: {
    channel?: string;
    headless?: boolean;
    args?: string[];
    storageStatePath: string;
    proxy: PlaywrightProxy;
    locale: string;
    timezoneId: string;
  }): Promise<BrowserLike>;
}

/** Resolve the absolute storageState path for a user. */
export function sessionPathFor(userId: string): string {
  if (!isSafeUserId(userId)) {
    throw new Error(`unsafe user_id for session path: ${JSON.stringify(userId)}`);
  }
  return path.join(SESSIONS_DIR, `${userId}.json`);
}

/**
 * Resolve the absolute storageState path for a SOURCING identity (the discovery
 * seam). Kept in a separate `sourcing/` subdirectory so a sourcing session can
 * NEVER collide with — or be confused for — a per-user warming session. A
 * sourcing identity has its own LinkedIn login and its own (rotating) proxy
 * (.docs/06); it must never reuse a warming user's session file.
 */
export function sourcingSessionPathFor(sessionId: string): string {
  if (!isSafeUserId(sessionId)) {
    throw new Error(`unsafe session_id for sourcing session path: ${JSON.stringify(sessionId)}`);
  }
  return path.join(SESSIONS_DIR, "sourcing", `${sessionId}.json`);
}

/**
 * user_id becomes a filename — reject anything that could traverse the directory
 * or inject path separators. Elixir issues opaque ids; this is defense in depth.
 */
export function isSafeUserId(userId: string): boolean {
  return /^[A-Za-z0-9_-]{1,128}$/.test(userId);
}

/** Ensure the sessions directory (and the sourcing subdir) exist (idempotent). */
export async function ensureSessionsDir(dir: string = SESSIONS_DIR): Promise<void> {
  await mkdir(dir, { recursive: true });
  // The discovery seam stores sourcing identities under `<dir>/sourcing/`.
  await mkdir(path.join(dir, "sourcing"), { recursive: true });
}

/**
 * Save the refreshed session back to the same path with indexedDB opt-in, so any
 * LinkedIn token that migrated to IndexedDB carries forward (skipping it silently
 * re-auths on the next action).
 */
export async function saveSession(
  context: BrowserContextLike,
  storageStatePath: string,
): Promise<StorageState> {
  const state = StorageStateSchema.parse(await context.storageState({ indexedDB: true }));
  await installSessionState(storageStatePath, state);
  return state;
}

/**
 * Install the encrypted database value as the exact storageState Playwright will
 * hydrate. The temporary file lives beside the destination so rename is atomic.
 */
export async function installSessionState(
  storageStatePath: string,
  storageState: StorageState,
): Promise<void> {
  const state = StorageStateSchema.parse(storageState);
  await mkdir(path.dirname(storageStatePath), { recursive: true });
  const temporaryPath = `${storageStatePath}.${randomUUID()}.tmp`;
  await writeFile(temporaryPath, JSON.stringify(state), { encoding: "utf8", mode: 0o600 });
  try {
    await rename(temporaryPath, storageStatePath);
  } catch (error) {
    const code = error instanceof Error && "code" in error ? error.code : undefined;
    if (process.platform !== "win32" || !["EEXIST", "EPERM"].includes(String(code))) throw error;

    // Linux (the production runtime) uses the atomic replacement above. Windows
    // needs this local development fallback when the destination already exists.
    await rm(storageStatePath, { force: true });
    await rename(temporaryPath, storageStatePath);
  } finally {
    await rm(temporaryPath, { force: true });
  }
}

/** Remove decrypted authentication material after every account operation. */
export async function removeSessionState(storageStatePath: string): Promise<void> {
  await rm(storageStatePath, { force: true });
}

/**
 * The real Playwright launcher. Imported lazily so unit tests (which inject a
 * mock launcher) never load the Playwright module or require a browser binary.
 * Launches real Chrome (channel 'chrome') — real branding/UA/codecs — with the
 * RAM-capping args, and creates the context with the user's storageState + proxy.
 */
export const playwrightLauncher: BrowserLauncher = {
  async launch(opts) {
    const { chromium } = await import("playwright");
    const browser = await chromium.launch({
      channel: opts.channel ?? "chrome",
      headless: opts.headless ?? true,
      ...(opts.args ? { args: opts.args } : {}),
    });
    // Adapt the real Browser to BrowserLike (its newContext already matches).
    return browser as unknown as BrowserLike;
  },
};

const AUTHED_PROBE =
  'header .global-nav__me, header [data-control-name="nav.settings_view_profile"], .global-nav__me';
const FEED_URL = "https://www.linkedin.com/feed/";

/**
 * Health-check the hydrated session BEFORE any action. Returns a classified
 * verdict so Elixir can distinguish a plain expiry from a checkpoint/challenge:
 *   - "ok"         — authed feed reached, an auth-only element is visible
 *   - "challenged" — redirected to a checkpoint/challenge (captcha/2FA wall)
 *   - "expired"    — redirected to login, or no auth element present
 *
 * Uses `isVisible()` (immediate yes/no), NOT `expect().toBeVisible()` which
 * auto-retries and turns a dead session into a 30s timeout that hides the cause.
 */
export async function checkSessionHealth(page: PageLike): Promise<SessionHealth> {
  await page.goto(FEED_URL, { waitUntil: "domcontentloaded" });
  const url = page.url();

  if (/\/(checkpoint|challenge)(\/|\?|$)/.test(url)) {
    return "challenged";
  }
  if (/\/(restricted|account-restricted|account\/restricted)(\/|\?|$)/.test(url)) {
    return "restricted";
  }
  if (/\/(login|uas\/login|authwall|signup)(\/|\?|$)/.test(url)) {
    return "expired";
  }

  const authed = await page.locator(AUTHED_PROBE).first().isVisible();
  return authed ? "ok" : "expired";
}
