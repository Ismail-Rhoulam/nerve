import { createHash } from "node:crypto";
import { isIP } from "node:net";
import type { PageLike } from "./session.js";

const EGRESS_CHECK_URL = process.env.EGRESS_CHECK_URL ?? "https://ipapi.co/json/";

export interface EgressIdentity {
  ip: string;
  timezone: string;
  country: string | null;
}

export type EgressFailureCode =
  | "proxy_egress_mismatch"
  | "proxy_fingerprint_mismatch"
  | "proxy_timezone_mismatch";

export class PreDispatchEgressError extends Error {
  constructor(
    readonly code: EgressFailureCode,
    readonly identity: EgressIdentity,
    readonly fingerprint: string,
  ) {
    super(code);
    this.name = "PreDispatchEgressError";
  }
}

export async function readEgressIdentity(page: PageLike): Promise<EgressIdentity> {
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

export function proxyFingerprint(proxyUrl: string, egressIp: string): string {
  const url = new URL(proxyUrl);
  const endpoint =
    `${url.protocol}//${url.username}@${url.hostname.toLowerCase()}:${url.port}|${egressIp}`;
  return createHash("sha256").update(endpoint).digest("hex");
}
