import type { LocatorLike } from "../session.js";

const STABLE_REFERENCE_ATTRIBUTES = [
  "data-event-urn",
  "data-message-id",
  "data-id",
  "data-urn",
  "id",
] as const;

export async function requireProfileOwnership(
  links: LocatorLike,
  expectedProfileUrl: string,
  error: string,
): Promise<void> {
  const expected = canonicalProfile(expectedProfileUrl);
  const candidates = await links.all();

  for (const candidate of candidates.length > 0 ? candidates : [links.first()]) {
    const href = await candidate.getAttribute("href");
    if (href && canonicalProfile(href) === expected) return;
  }

  throw new Error(error);
}

export async function stableReferences(items: LocatorLike): Promise<Set<string>> {
  const references = new Set<string>();
  for (const item of await items.all()) {
    const reference = await stableReference(item);
    if (reference) references.add(reference);
  }
  return references;
}

export async function findNewOwnedTextEntity(
  items: LocatorLike,
  baseline: Set<string>,
  expectedBody: string,
  expectedActorProfileUrl: string,
  bodySelector: string,
  actorSelector: string,
): Promise<string | null> {
  const expectedActor = canonicalProfile(expectedActorProfileUrl);

  for (const item of await items.all()) {
    const reference = await stableReference(item);
    if (!reference || baseline.has(reference)) continue;

    const body = normalizeText(await item.locator(bodySelector).first().textContent());
    if (body !== normalizeText(expectedBody)) continue;

    const actorLinks = await item.locator(actorSelector).all();
    for (const actorLink of actorLinks) {
      const href = await actorLink.getAttribute("href");
      if (href && canonicalProfile(href) === expectedActor) return reference;
    }
  }

  return null;
}

function canonicalProfile(value: string): string {
  const url = new URL(value, "https://www.linkedin.com");
  return `${url.origin.toLowerCase()}${url.pathname.replace(/\/$/, "").toLowerCase()}`;
}

async function stableReference(item: LocatorLike): Promise<string | null> {
  for (const attribute of STABLE_REFERENCE_ATTRIBUTES) {
    const value = await item.getAttribute(attribute);
    if (value) return `${attribute}:${value}`;
  }
  return null;
}

function normalizeText(value: string | null): string {
  return (value ?? "").replace(/\s+/g, " ").trim();
}
