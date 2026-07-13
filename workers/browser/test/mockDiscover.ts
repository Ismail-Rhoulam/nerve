/**
 * mockDiscover.ts — an in-memory fake of the read-only Playwright surface the
 * DISCOVERY seam harvests. Lets tests drive runDiscover / the /discover route
 * WITHOUT a real browser or any contact with linkedin.com.
 *
 * It models a page that, after the health probe, exposes a configurable set of
 * "rows" per row-selector. Each row carries a profile href + named fields, which
 * the harvester reads via scoped sub-locators. Records navigations + saves so
 * tests can assert "no scrape on a dead session", proxy pinning, save roundtrip.
 */

import type {
  BrowserContextLike,
  BrowserLauncher,
  BrowserLike,
  LocatorLike,
  PageLike,
  PlaywrightProxy,
} from "../src/session.js";
import { SELECTORS } from "../src/actions/selectors.js";

export interface MockRow {
  /** href the profile-link sub-locator returns (null = a non-member/ad row). */
  href: string | null;
  name?: string | null;
  headline?: string | null;
  location?: string | null;
  /** Optional data-urn attribute (account_activity post cards). */
  urn?: string | null;
}

export interface DiscoverMockOptions {
  /** URL the feed health-probe "redirects" to. Defaults to the authed feed. */
  healthUrl?: string;
  /** Whether the authed probe element is visible (drives expired vs ok). */
  authedVisible?: boolean;
  /** Rows keyed by the row-selector the harvester queries with. */
  rowsBySelector?: Record<string, MockRow[]>;
  /** Whether the reactions / "show more" entry buttons are visible. */
  controlsVisible?: boolean;
}

export interface DiscoverMockLog {
  navigations: string[];
  storageSaves: { path: string; indexedDB?: boolean }[];
  contextClosed: boolean;
  browserClosed: boolean;
  launchedWith?: {
    storageStatePath: string;
    proxy: PlaywrightProxy;
    locale: string;
    timezoneId: string;
  };
  newContextWith?: { storageState?: string; proxy?: PlaywrightProxy };
}

/** A field locator returning a fixed text value (visible when non-null). */
class FieldLocator implements LocatorLike {
  constructor(private readonly value: string | null) {}
  first(): LocatorLike {
    return this;
  }
  async isVisible(): Promise<boolean> {
    return this.value !== null;
  }
  async click(): Promise<void> {}
  async pressSequentially(): Promise<void> {}
  async fill(): Promise<void> {}
  async count(): Promise<number> {
    return this.value !== null ? 1 : 0;
  }
  async all(): Promise<LocatorLike[]> {
    return this.value !== null ? [this] : [];
  }
  locator(): LocatorLike {
    return new FieldLocator(null);
  }
  async textContent(): Promise<string | null> {
    return this.value;
  }
  async getAttribute(): Promise<string | null> {
    return null;
  }
}

/** A link locator returning a fixed href via getAttribute('href'). */
class LinkLocator implements LocatorLike {
  constructor(private readonly href: string | null) {}
  first(): LocatorLike {
    return this;
  }
  async isVisible(): Promise<boolean> {
    return this.href !== null;
  }
  async click(): Promise<void> {}
  async pressSequentially(): Promise<void> {}
  async fill(): Promise<void> {}
  async count(): Promise<number> {
    return this.href !== null ? 1 : 0;
  }
  async all(): Promise<LocatorLike[]> {
    return this.href !== null ? [this] : [];
  }
  locator(): LocatorLike {
    return new LinkLocator(null);
  }
  async textContent(): Promise<string | null> {
    return null;
  }
  async getAttribute(name: string): Promise<string | null> {
    return name === "href" ? this.href : null;
  }
}

/** A row locator: resolves the profile link + named fields via scoped sub-locators. */
class RowLocator implements LocatorLike {
  constructor(private readonly row: MockRow) {}
  first(): LocatorLike {
    return this;
  }
  async isVisible(): Promise<boolean> {
    return true;
  }
  async click(): Promise<void> {}
  async pressSequentially(): Promise<void> {}
  async fill(): Promise<void> {}
  async count(): Promise<number> {
    return 1;
  }
  async all(): Promise<LocatorLike[]> {
    return [this];
  }
  locator(selector: string): LocatorLike {
    if (selector === SELECTORS.discover.profileLink) return new LinkLocator(this.row.href);
    if (selector === SELECTORS.discover.nameText) return new FieldLocator(this.row.name ?? null);
    if (selector === SELECTORS.discover.headlineText)
      return new FieldLocator(this.row.headline ?? null);
    if (selector === SELECTORS.discover.locationText)
      return new FieldLocator(this.row.location ?? null);
    if (selector.includes("/feed/update/")) return new LinkLocator(null);
    return new FieldLocator(null);
  }
  async textContent(): Promise<string | null> {
    return this.row.name ?? null;
  }
  async getAttribute(name: string): Promise<string | null> {
    if (name === "data-urn") return this.row.urn ?? null;
    if (name === "href") return this.row.href ?? null;
    return null;
  }
}

/** A selector-keyed collection locator: .all() returns one RowLocator per row. */
class CollectionLocator implements LocatorLike {
  constructor(private readonly rows: MockRow[]) {}
  first(): LocatorLike {
    const head = this.rows[0];
    return head ? new RowLocator(head) : new FieldLocator(null);
  }
  async isVisible(): Promise<boolean> {
    return this.rows.length > 0;
  }
  async click(): Promise<void> {}
  async pressSequentially(): Promise<void> {}
  async fill(): Promise<void> {}
  async count(): Promise<number> {
    return this.rows.length;
  }
  async all(): Promise<LocatorLike[]> {
    return this.rows.map((r) => new RowLocator(r));
  }
  locator(): LocatorLike {
    return new FieldLocator(null);
  }
  async textContent(): Promise<string | null> {
    return null;
  }
  async getAttribute(): Promise<string | null> {
    return null;
  }
}

class DiscoverMockPage implements PageLike {
  private currentUrl = "about:blank";
  constructor(
    private readonly log: DiscoverMockLog,
    private readonly opts: Required<DiscoverMockOptions>,
  ) {}
  async goto(url: string): Promise<unknown> {
    this.log.navigations.push(url);
    this.currentUrl = url.includes("/feed/") && !url.includes("/feed/update/")
      ? this.opts.healthUrl
      : url;
    return null;
  }
  url(): string {
    return this.currentUrl;
  }
  async waitForTimeout(): Promise<void> {}
  getByRole(_role: string, _opts?: { name?: string | RegExp }): LocatorLike {
    // Reactions / "show more" control: visibility gated by controlsVisible.
    return new FieldLocator(this.opts.controlsVisible ? "control" : null);
  }
  locator(selector: string): LocatorLike {
    // The authed probe is the health check; route it to authedVisible.
    if (selector === SELECTORS.authedProbe) {
      return new FieldLocator(this.opts.authedVisible ? "probe" : null);
    }
    const rows = this.opts.rowsBySelector[selector] ?? [];
    return new CollectionLocator(rows);
  }
}

class DiscoverMockContext implements BrowserContextLike {
  constructor(
    private readonly log: DiscoverMockLog,
    private readonly opts: Required<DiscoverMockOptions>,
  ) {}
  async newPage(): Promise<PageLike> {
    return new DiscoverMockPage(this.log, this.opts);
  }
  setDefaultTimeout(): void {}
  async storageState(opts?: { path?: string; indexedDB?: boolean }): Promise<unknown> {
    this.log.storageSaves.push({
      path: opts?.path ?? "",
      ...(opts?.indexedDB !== undefined ? { indexedDB: opts.indexedDB } : {}),
    });
    return { cookies: [], origins: [] };
  }
  async close(): Promise<void> {
    this.log.contextClosed = true;
  }
}

class DiscoverMockBrowser implements BrowserLike {
  constructor(
    private readonly log: DiscoverMockLog,
    private readonly opts: Required<DiscoverMockOptions>,
  ) {}
  async newContext(opts: {
    storageState?: string;
    proxy?: PlaywrightProxy;
  }): Promise<BrowserContextLike> {
    this.log.newContextWith = {
      ...(opts.storageState !== undefined ? { storageState: opts.storageState } : {}),
      ...(opts.proxy !== undefined ? { proxy: opts.proxy } : {}),
    };
    return new DiscoverMockContext(this.log, this.opts);
  }
  async close(): Promise<void> {
    this.log.browserClosed = true;
  }
}

export function makeDiscoverMock(options: DiscoverMockOptions = {}): {
  launcher: BrowserLauncher;
  log: DiscoverMockLog;
} {
  const opts: Required<DiscoverMockOptions> = {
    healthUrl: options.healthUrl ?? "https://www.linkedin.com/feed/",
    authedVisible: options.authedVisible ?? true,
    rowsBySelector: options.rowsBySelector ?? {},
    controlsVisible: options.controlsVisible ?? true,
  };
  const log: DiscoverMockLog = {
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
      return new DiscoverMockBrowser(log, opts);
    },
  };
  return { launcher, log };
}
