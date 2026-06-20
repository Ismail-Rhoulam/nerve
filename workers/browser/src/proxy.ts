/**
 * proxy.ts — resolve the per-user residential proxy from the `proxy_url` Elixir
 * passes. The gateway endpoint pins this user's dedicated residential IP
 * (.docs/05-safety.md principle 5: dedicated proxy per user, NEVER shared).
 *
 * The worker does not own or pool proxies — it receives one already-assigned
 * gateway URL per job and converts it into Playwright's per-context `proxy`
 * option so the IP travels with the JOB, not the worker host. Each /execute
 * carries exactly one user's proxy_url, so cross-user sharing is structurally
 * impossible here: there is no shared proxy registry to leak across users.
 */

import type { PlaywrightProxy } from "./session.js";

/**
 * Parse a proxy gateway URL into Playwright's per-context proxy config.
 *
 * Accepted forms (the gateway decides which it issues; we support credentials
 * embedded in the URL, the common residential-gateway shape):
 *   http://user:pass@gateway.example.com:8000
 *   https://gateway.example.com:8000          (no creds in URL)
 *   socks5://user:pass@gateway.example.com:1080
 *
 * Playwright wants `server` WITHOUT credentials, with `username`/`password`
 * supplied separately, so we split them out here.
 */
export function resolveProxy(proxyUrl: string): PlaywrightProxy {
  let parsed: URL;
  try {
    parsed = new URL(proxyUrl);
  } catch {
    throw new Error(`invalid proxy_url (not a URL): ${redact(proxyUrl)}`);
  }

  const scheme = parsed.protocol.replace(":", "").toLowerCase();
  if (!SUPPORTED_SCHEMES.has(scheme)) {
    throw new Error(
      `unsupported proxy scheme '${scheme}' in proxy_url (allowed: ${[...SUPPORTED_SCHEMES].join(", ")})`,
    );
  }
  if (!parsed.hostname) {
    throw new Error(`proxy_url missing host: ${redact(proxyUrl)}`);
  }

  const port = parsed.port ? `:${parsed.port}` : "";
  const server = `${scheme}://${parsed.hostname}${port}`;

  const username = parsed.username ? decodeURIComponent(parsed.username) : undefined;
  const password = parsed.password ? decodeURIComponent(parsed.password) : undefined;

  const proxy: PlaywrightProxy = { server };
  if (username) proxy.username = username;
  if (password) proxy.password = password;
  return proxy;
}

const SUPPORTED_SCHEMES = new Set(["http", "https", "socks5"]);

/** Strip credentials from a proxy URL so they never reach a log line. */
export function redact(proxyUrl: string): string {
  try {
    const u = new URL(proxyUrl);
    if (u.username || u.password) {
      u.username = "***";
      u.password = "***";
    }
    return u.toString();
  } catch {
    return "<unparseable-proxy-url>";
  }
}
