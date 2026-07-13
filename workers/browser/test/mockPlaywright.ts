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
  /** Simulate the browser losing confirmation after the Nth click was applied. */
  failAfterClickNumber?: number;
  refreshedState?: StorageState;
  identityUrl?: string;
  egressIp?: string;
  egressTimezone?: string;
  egressCountry?: string;
}

class MockLocator implements LocatorLike {
  constructor(
    private readonly log: MockLog,
    private readonly visible: boolean,
    private readonly failAfterClickNumber: number,
    private readonly text: string | null = null,
  ) {}
  first(): LocatorLike {
    return this;
  }
  async isVisible(): Promise<boolean> {
    return this.visible;
  }
  async click(): Promise<void> {
    this.log.clicks += 1;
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
    return [];
  }
  locator(_selector: string): LocatorLike {
    return this;
  }
  async textContent(): Promise<string | null> {
    return this.text;
  }
  async getAttribute(_name: string): Promise<string | null> {
    return null;
  }
}

class MockPage implements PageLike {
  private currentUrl: string;
  constructor(
    private readonly log: MockLog,
    private readonly opts: Required<MockOptions>,
  ) {
    this.currentUrl = "about:blank";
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
  getByRole(_role: string, _opts?: { name?: string | RegExp }): LocatorLike {
    return new MockLocator(this.log, this.opts.controlsVisible, this.opts.failAfterClickNumber);
  }
  locator(_selector: string): LocatorLike {
    const egressBody = this.currentUrl.includes("ipapi.co")
      ? JSON.stringify({
          ip: this.opts.egressIp,
          timezone: this.opts.egressTimezone,
          country_code: this.opts.egressCountry,
        })
      : null;
    // The authed probe visibility is driven separately from action controls.
    return new MockLocator(
      this.log,
      this.opts.authedVisible,
      this.opts.failAfterClickNumber,
      egressBody,
    );
  }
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
    failAfterClickNumber: options.failAfterClickNumber ?? -1,
    refreshedState: options.refreshedState ?? { cookies: [], origins: [] },
    identityUrl: options.identityUrl ?? "https://www.linkedin.com/in/test-account/",
    egressIp: options.egressIp ?? "203.0.113.10",
    egressTimezone: options.egressTimezone ?? "UTC",
    egressCountry: options.egressCountry ?? "US",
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
