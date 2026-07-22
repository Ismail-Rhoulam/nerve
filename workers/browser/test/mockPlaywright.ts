/**
 * mockPlaywright.ts — an in-memory fake of the narrow Playwright surface the
 * worker uses. Lets tests drive runAction/the server WITHOUT a real browser or
 * any contact with linkedin.com. Records what was clicked/typed/saved so tests
 * can assert "no action taken on a dead session", proxy pinning, save-roundtrip.
 */

import type {
  BrowserContextLike,
  BrowserLauncher,
  BrowserLike,
  LocatorLike,
  PageLike,
  PlaywrightProxy,
} from "../src/session.js";
import type { StorageState } from "../src/types.js";
import { readFile } from "node:fs/promises";
import { SELECTORS } from "../src/actions/selectors.js";

export interface MockLog {
  clicks: number;
  typed: string[];
  navigations: string[];
  storageSaves: { path: string; indexedDB?: boolean }[];
  contextClosed: boolean;
  browserClosed: boolean;
  launchedWith?: { storageStatePath: string; proxy: PlaywrightProxy; locale: string; timezoneId: string };
  newContextWith?: {
    storageState?: string;
    proxy?: PlaywrightProxy;
    locale?: string;
    timezoneId?: string;
  };
  loadedStorageState?: StorageState;
}

export interface MockOptions {
  /** URL the feed health-probe "redirects" to. Defaults to the authed feed. */
  healthUrl?: string;
  /** Whether the authed probe element is visible (drives expired vs ok). */
  authedVisible?: boolean;
  /** Whether action buttons/boxes are visible (drives "selector drift" failures). */
  controlsVisible?: boolean;
  controlsEnabled?: boolean;
  alreadyCompleted?: boolean;
  postconditionVisible?: boolean;
  postconditionFailures?: number;
  /** Simulate the browser losing confirmation after the Nth click was applied. */
  failAfterClickNumber?: number;
  refreshedState?: StorageState;
  identityUrl?: string;
  egressIp?: string;
  egressTimezone?: string;
  egressCountry?: string;
  actorProfileUrl?: string;
  targetOwnerProfileUrl?: string;
  threadParticipantProfileUrl?: string;
  collisionBody?: string;
  newEntityOwnerUrl?: string;
  preexistingConnectionState?: "pending" | "connected";
}

class MockLocator implements LocatorLike {
  constructor(
    private readonly log: MockLog,
    private readonly visible: boolean | (() => boolean),
    private readonly failAfterClickNumber: number,
    private readonly text: string | null = null,
    private readonly enabled = true,
    private readonly onClick?: () => void,
    private readonly attribute?: (name: string) => string | null,
    private readonly children?: (selector: string) => LocatorLike,
    private readonly items?: () => LocatorLike[],
  ) {}
  first(): LocatorLike {
    return this;
  }
  async isVisible(): Promise<boolean> {
    return typeof this.visible === "function" ? this.visible() : this.visible;
  }
  async isEnabled(): Promise<boolean> {
    return this.enabled;
  }
  async click(): Promise<void> {
    this.log.clicks += 1;
    this.onClick?.();
    if (this.log.clicks === this.failAfterClickNumber) {
      throw new Error("simulated transport failure after click");
    }
  }
  async pressSequentially(text: string): Promise<void> {
    this.log.typed.push(text);
  }
  async fill(text: string): Promise<void> {
    this.log.typed.push(text);
  }
  // Read-only harvesting primitives — the execute-path mock surfaces none.
  async count(): Promise<number> {
    return 0;
  }
  async all(): Promise<LocatorLike[]> {
    return this.items?.() ?? [];
  }
  locator(selector: string): LocatorLike {
    return this.children?.(selector) ?? this;
  }
  async textContent(): Promise<string | null> {
    return this.text;
  }
  async getAttribute(name: string): Promise<string | null> {
    return this.attribute?.(name) ?? null;
  }
}

class MockPage implements PageLike {
  private currentUrl: string;
  private completed: boolean;
  private mutationApplied = false;
  private remainingPostconditionFailures: number;
  constructor(
    private readonly log: MockLog,
    private readonly opts: Required<MockOptions>,
  ) {
    this.currentUrl = "about:blank";
    this.completed = opts.alreadyCompleted;
    this.remainingPostconditionFailures = opts.postconditionFailures;
  }
  async goto(url: string): Promise<unknown> {
    this.log.navigations.push(url);
    // The health probe navigates to /feed/; emulate the configured redirect.
    if (url.includes("/feed/")) this.currentUrl = this.opts.healthUrl;
    else if (url.includes("/in/me/")) this.currentUrl = this.opts.identityUrl;
    else this.currentUrl = url;
    return null;
  }
  url(): string {
    return this.currentUrl;
  }
  async waitForTimeout(): Promise<void> {
    // Instant in tests — no real waiting.
  }
  getByRole(_role: string, roleOpts?: { name?: string | RegExp }): LocatorLike {
    const key = selectorKey(roleOpts?.name);
    const postcondition = ["unlike", "following", "pending"].includes(key);
    const finalMutation = ["like", "follow", "send_invite", "post_comment", "send_message"].includes(key);

    const visible = key === "connect"
      ? () => this.opts.controlsVisible && !this.completed
      : key === "pending"
        ? () => (this.mutationApplied || this.opts.preexistingConnectionState === "pending") && this.postconditionVisible()
      : postcondition
        ? () => this.postconditionVisible()
        : this.opts.controlsVisible;

    return new MockLocator(
      this.log,
      visible,
      this.opts.failAfterClickNumber,
      null,
      this.opts.controlsEnabled,
      finalMutation ? () => {
        this.completed = true;
        this.mutationApplied = true;
      } : undefined,
      key === "like"
        ? (name) => name === "aria-pressed" && this.postconditionVisible() ? "true" : null
        : undefined,
    );
  }
  getByText(text: string): LocatorLike {
    return new MockLocator(
      this.log,
      () => this.completed && this.postconditionVisible() && (this.opts.alreadyCompleted || this.log.typed.includes(text)),
      this.opts.failAfterClickNumber,
      text,
    );
  }
  locator(_selector: string): LocatorLike {
    const selector = _selector;
    const egressBody = this.currentUrl.includes("ipapi.co")
      ? JSON.stringify({
          ip: this.opts.egressIp,
          timezone: this.opts.egressTimezone,
          country_code: this.opts.egressCountry,
        })
      : null;
    if (selector === SELECTORS.postRoot) return this.entityRoot("comment");
    if (selector === SELECTORS.messageThread) return this.entityRoot("message");
    // The authed probe visibility is driven separately from action controls.
    return new MockLocator(
      this.log,
      this.opts.authedVisible,
      this.opts.failAfterClickNumber,
      egressBody,
    );
  }

  private entityRoot(kind: "comment" | "message"): LocatorLike {
    return new MockLocator(
      this.log,
      this.opts.controlsVisible,
      this.opts.failAfterClickNumber,
      null,
      true,
      undefined,
      undefined,
      (selector) => this.entityChild(kind, selector),
    );
  }

  private entityChild(kind: "comment" | "message", selector: string): LocatorLike {
    const ownerSelector = kind === "comment" ? SELECTORS.postOwnerLink : SELECTORS.messageParticipantLink;
    if (selector === ownerSelector) {
      const href = kind === "comment"
        ? this.opts.targetOwnerProfileUrl
        : this.opts.threadParticipantProfileUrl;
      return this.profileLink(href);
    }

    const itemSelector = kind === "comment" ? SELECTORS.commentItem : SELECTORS.outboundMessageItem;
    if (selector === itemSelector) {
      return new MockLocator(
        this.log,
        true,
        this.opts.failAfterClickNumber,
        null,
        true,
        undefined,
        undefined,
        undefined,
        () => this.entityItems(kind),
      );
    }

    return new MockLocator(this.log, false, this.opts.failAfterClickNumber);
  }

  private entityItems(kind: "comment" | "message"): LocatorLike[] {
    const items: LocatorLike[] = [];
    if (this.opts.collisionBody) {
      items.push(this.entityItem(kind, "urn:li:old:1", this.opts.collisionBody, this.opts.actorProfileUrl));
    }
    if (this.completed && this.postconditionVisible()) {
      const body = this.log.typed[this.log.typed.length - 1] ?? "";
      items.push(this.entityItem(kind, "urn:li:new:1", body, this.opts.newEntityOwnerUrl));
    }
    return items;
  }

  private entityItem(kind: "comment" | "message", reference: string, body: string, actorUrl: string): LocatorLike {
    const bodySelector = kind === "comment" ? SELECTORS.commentBody : SELECTORS.outboundMessageBody;
    const actorSelector = kind === "comment" ? SELECTORS.commentActorLink : SELECTORS.outboundMessageActorLink;
    return new MockLocator(
      this.log,
      true,
      this.opts.failAfterClickNumber,
      null,
      true,
      undefined,
      (name) => name === "data-id" ? reference : null,
      (selector) => {
        if (selector === bodySelector) {
          return new MockLocator(this.log, true, this.opts.failAfterClickNumber, body);
        }
        if (selector === actorSelector) return this.profileLink(actorUrl);
        return new MockLocator(this.log, false, this.opts.failAfterClickNumber);
      },
    );
  }

  private profileLink(href: string): LocatorLike {
    return new MockLocator(
      this.log,
      true,
      this.opts.failAfterClickNumber,
      null,
      true,
      undefined,
      (name) => name === "href" ? href : null,
      undefined,
      () => [this.profileLinkLeaf(href)],
    );
  }

  private profileLinkLeaf(href: string): LocatorLike {
    return new MockLocator(
      this.log,
      true,
      this.opts.failAfterClickNumber,
      null,
      true,
      undefined,
      (name) => name === "href" ? href : null,
    );
  }

  private postconditionVisible(): boolean {
    if (!this.completed || !this.opts.postconditionVisible) return false;
    if (this.remainingPostconditionFailures > 0) {
      this.remainingPostconditionFailures -= 1;
      return false;
    }
    return true;
  }
}

function selectorKey(name?: string | RegExp): string {
  const source = name instanceof RegExp ? name.source : String(name ?? "");
  if (source.includes("unlike")) return "unlike";
  if (source.includes("following")) return "following";
  if (source.includes("pending")) return "pending";
  if (source.includes("react|like")) return "like";
  if (source === "^follow$") return "follow";
  if (source === "^connect$") return "connect";
  if (source.includes("invitation|without a note")) return "send_invite";
  if (source.includes("post|comment")) return "post_comment";
  if (source === "^send$") return "send_message";
  return "control";
}

class MockContext implements BrowserContextLike {
  constructor(
    private readonly log: MockLog,
    private readonly opts: Required<MockOptions>,
  ) {}
  async newPage(): Promise<PageLike> {
    return new MockPage(this.log, this.opts);
  }
  setDefaultTimeout(): void {
    /* no-op */
  }
  async storageState(opts?: { path?: string; indexedDB?: boolean }): Promise<unknown> {
    this.log.storageSaves.push({
      path: opts?.path ?? "",
      ...(opts?.indexedDB !== undefined ? { indexedDB: opts.indexedDB } : {}),
    });
    return this.opts.refreshedState;
  }
  async close(): Promise<void> {
    this.log.contextClosed = true;
  }
}

class MockBrowser implements BrowserLike {
  constructor(
    private readonly log: MockLog,
    private readonly opts: Required<MockOptions>,
  ) {}
  async newContext(opts: {
    storageState?: string;
    proxy?: PlaywrightProxy;
    locale?: string;
    timezoneId?: string;
  }): Promise<BrowserContextLike> {
    this.log.newContextWith = {
      ...(opts.storageState !== undefined ? { storageState: opts.storageState } : {}),
      ...(opts.proxy !== undefined ? { proxy: opts.proxy } : {}),
      ...(opts.locale !== undefined ? { locale: opts.locale } : {}),
      ...(opts.timezoneId !== undefined ? { timezoneId: opts.timezoneId } : {}),
    };
    if (opts.storageState) {
      this.log.loadedStorageState = JSON.parse(await readFile(opts.storageState, "utf8"));
    }
    return new MockContext(this.log, this.opts);
  }
  async close(): Promise<void> {
    this.log.browserClosed = true;
  }
}

export function makeMockLauncher(options: MockOptions = {}): { launcher: BrowserLauncher; log: MockLog } {
  const opts: Required<MockOptions> = {
    healthUrl: options.healthUrl ?? "https://www.linkedin.com/feed/",
    authedVisible: options.authedVisible ?? true,
    controlsVisible: options.controlsVisible ?? true,
    controlsEnabled: options.controlsEnabled ?? true,
    alreadyCompleted: options.alreadyCompleted ?? false,
    postconditionVisible: options.postconditionVisible ?? true,
    postconditionFailures: options.postconditionFailures ?? 0,
    failAfterClickNumber: options.failAfterClickNumber ?? -1,
    refreshedState: options.refreshedState ?? { cookies: [], origins: [] },
    identityUrl: options.identityUrl ?? "https://www.linkedin.com/in/test-account/",
    egressIp: options.egressIp ?? "203.0.113.10",
    egressTimezone: options.egressTimezone ?? "UTC",
    egressCountry: options.egressCountry ?? "US",
    actorProfileUrl: options.actorProfileUrl ?? "https://www.linkedin.com/in/test-account/",
    targetOwnerProfileUrl: options.targetOwnerProfileUrl ?? "https://www.linkedin.com/in/jane/",
    threadParticipantProfileUrl: options.threadParticipantProfileUrl ?? "https://www.linkedin.com/in/jane/",
    collisionBody: options.collisionBody ?? "",
    newEntityOwnerUrl: options.newEntityOwnerUrl ?? options.actorProfileUrl ?? "https://www.linkedin.com/in/test-account/",
    preexistingConnectionState: options.preexistingConnectionState ?? "pending",
  };
  const log: MockLog = {
    clicks: 0,
    typed: [],
    navigations: [],
    storageSaves: [],
    contextClosed: false,
    browserClosed: false,
  };
  const launcher: BrowserLauncher = {
    async launch(launchOpts) {
      log.launchedWith = {
        storageStatePath: launchOpts.storageStatePath,
        proxy: launchOpts.proxy,
        locale: launchOpts.locale,
        timezoneId: launchOpts.timezoneId,
      };
      return new MockBrowser(log, opts);
    },
  };
  return { launcher, log };
}
