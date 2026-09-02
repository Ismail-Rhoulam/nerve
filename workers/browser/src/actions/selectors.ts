/**
 * selectors.ts — the brittle surface, in ONE place.
 *
 * LinkedIn's real DOM/labels are confirmed/tuned during the pilot. Every selector
 * the worker depends on lives here so the brittle surface is a single, reviewable
 * block. Prefer role/accessible-name matching (getByRole) at the call sites; these
 * name patterns feed those. CSS-string probes are last-resort fallbacks.
 */

export const SELECTORS = {
  /** Auth-only element used by the session health probe. */
  authedProbe:
    'header .global-nav__me, header [data-control-name="nav.settings_view_profile"], .global-nav__me',

  /** "Like / React" button on a post (accessible-name pattern). */
  likeButton: /^(react|like)\b/i,
  unlikeButton: /^unlike$/i,

  /** "Follow" button on a profile/post. */
  followButton: /^follow$/i,
  followingButton: /^following$/i,

  /** "Connect" button on a profile. */
  connectButton: /^connect$/i,
  pendingInviteButton: /^(pending|invitation sent|withdraw)$/i,

  /** Comment composer textbox accessible name. */
  commentBox: /add a comment|comment|text editor for creating content/i,

  /** "Post" / "Comment" submit button in the composer. */
  postCommentButton: /^(post|comment)$/i,

  /** Ownership-scoped comment verification surface on the targeted post. */
  postRoot:
    "div.feed-shared-update-v2, [data-urn^='urn:li:activity'], article.feed-shared-update-v2",
  postOwnerLink:
    ".update-components-actor__meta-link[href*='/in/'], .feed-shared-actor__container-link[href*='/in/']",
  commentItem:
    "article.comments-comment-entity, .comments-comment-item, [data-id^='urn:li:comment']",
  commentBody:
    ".comments-comment-item__main-content, .comments-comment-item-content-body, .update-components-text",
  commentActorLink:
    ".comments-post-meta__actor-link[href*='/in/'], .comments-comment-meta__description-container[href*='/in/']",

  /** Connection-request modal "Add a note" button. */
  addNoteButton: /^add a note$/i,

  /** Connection-request modal note textbox. */
  noteBox: /add a note to your invitation|message|note/i,

  /** Connection-request modal "Send" / "Send invitation" / "Send without a note". */
  sendInviteButton: /^send(\s+(invitation|without a note))?$/i,

  /** Profile-level entry point for an existing connection's direct-message composer. */
  messageButton: /^message$/i,

  /** Direct-message composer textbox. */
  messageBox: /write a message|type a message|message/i,

  /** Direct-message composer final mutation control. */
  sendMessageButton: /^send$/i,

  /** The active direct-message thread and its ownership/evidence fields. */
  messageThread:
    "div.msg-overlay-conversation-bubble, div.msg-thread, main.scaffold-layout__main",
  messageParticipantLink:
    ".msg-thread__link-to-profile[href*='/in/'], .msg-overlay-bubble-header__details a[href*='/in/']",
  outboundMessageItem:
    "li.msg-s-message-list__event, .msg-s-event-listitem",
  outboundMessageBody:
    ".msg-s-event-listitem__body, .msg-s-message-group__message-bubble",
  outboundMessageActorLink:
    ".msg-s-message-group__profile-link[href*='/in/'], .msg-s-message-group__name[href*='/in/']",

  /* ── Discovery (read-only sourcing) selectors ───────────────────────────────
   * Harvest surfaces only — never a mutating control. Kept as resilient,
   * tunable patterns; CSS-string probes are last-resort fallbacks confirmed
   * against the real DOM during the pilot. */
  discover: {
    /** A single result row in a people-search result list. */
    searchResultItem:
      "li.reusable-search__result-container, div.search-results-container li, [data-chameleon-result-urn]",
    /** "Show more results" / paginate-forward control on a search page. */
    searchNextButton: /^(next|show more results|more)$/i,

    /** The "see who reacted / reactors" entry point on a post. */
    reactionsButton: /reaction|reacted|like[s]?/i,
    /** A reactor row inside the reactions modal. */
    reactionRow: "div.social-details-reactors-tab-body li, .reactions-detail__list li, [data-finite-scroll-hotkey-item]",
    /** A comment item under a post (each carries its author's profile link). */
    commentItem: "article.comments-comment-entity, .comments-comment-item, [data-id^='urn:li:comment']",

    /** A post/update card on an account's activity/recent-activity surface. */
    activityPost: "div.feed-shared-update-v2, [data-urn^='urn:li:activity'], li.profile-creator-shared-feed-update__container",

    /** Any anchor that points at a member profile (/in/<vanity>). The harvester
     * resolves the candidate's profile URL from these, scoped to a row. */
    profileLink: "a[href*='/in/']",
    /** The visible name text inside a profile link / result row. */
    nameText: "span[aria-hidden='true'], .entity-result__title-text, .actor-name",
    /** The headline / subtitle line under a name in a result or engager row. */
    headlineText: ".entity-result__primary-subtitle, .reactions-detail__list-item-subtitle, .feed-shared-actor__description",
    /** The secondary location line in a result row. */
    locationText: ".entity-result__secondary-subtitle, .reactions-detail__list-item-subtitle--secondary",
  },
  inbox: {
    threadRow: "li.msg-conversation-listitem, [data-control-name='view_message']",
    participantLink: "a[href*='/in/']",
    messageItem: "li.msg-s-message-list__event, .msg-s-event-listitem",
    messageBody: ".msg-s-event-listitem__body, .msg-s-message-group__message-bubble",
    messageTime: "time",
  },
} as const;

/** Per-action explicit-wait budget (ms). The worker waits, never sleeps blindly. */
export const TIMEOUTS = {
  /** Default per-action Playwright operation timeout. */
  action: 45_000,
  /** Short dwell after navigation so the SPA settles before we probe. */
  settle: 1_200,
  /** A real profile visit dwells for a human-plausible moment. */
  profileDwell: 1_500,
  /** Dwell between discovery pagination steps so harvesting reads as human. */
  discoverPageDwell: 1_000,
} as const;

/**
 * Discovery is surgical/low-volume (.docs/05): cap the harvest loop so it can
 * NEVER unbounded-scroll regardless of the requested `max`. These bound the
 * number of pagination passes, not the candidate cap (which the caller sets).
 */
export const DISCOVER_LIMITS = {
  /** Max pagination passes per harvest (each pass yields a page of rows). */
  maxPages: 10,
  /** Under dry_run we parse the first page only — no aggressive pagination. */
  dryRunMaxPages: 1,
} as const;
