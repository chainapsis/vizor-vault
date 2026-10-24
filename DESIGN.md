---
version: alpha
name: Haze
description: A quiet QR-only offline signing wallet; a ronin within mist.
colors:
  light-ground: "#F8F7F3"
  light-surface: "#F0F1ED"
  light-raised: "#E7ECE8"
  light-heading: "#1F2B2D"
  light-body: "#425457"
  light-secondary: "#5E6C6F"
  light-border: "#CBD4D0"
  dark-ground: "#151B1D"
  dark-surface: "#1D2527"
  dark-raised: "#283235"
  dark-heading: "#F2F1EA"
  dark-body: "#C5CDCD"
  dark-secondary: "#98A5A5"
  dark-border: "#3C484A"
  accent: "#A83861"
  dark-seal: "#D9718F"
  light-positive: "#226C52"
  dark-positive: "#7EC5A0"
  light-warning: "#825B29"
  dark-warning: "#D7B481"
  light-destructive: "#963E49"
  dark-destructive: "#ED9FA7"
typography:
  brand-display: Newsreader
  operational-ui: Geist
  verified-values: Geist Mono
---

# Haze design system

## Product and evidence

Haze is the project codename for the independent offline signer. People meet it as **Vizor Vault**: platform display names, the app title, the Welcome and Home lockups and every companion instruction use that name, and Haze never appears in the product UI. The Dart package and native crates use the vault namespace. Shared Haze-prefixed design components and the Haze design-system name remain internal; they are not product labels. Product instructions call the companion **your wallet app**. Vizor remains the verified executable integration; generic wording does not establish support for another app. Vault never lists or picks wallet apps. Connection surfaces give one concrete step: in the wallet app, choose to connect Vizor Vault, then scan this code. Repository, bundle, channel, custody, fixture and protocol identities remain unchanged. The ronin-in-mist direction supersedes the earlier signet identity study for the application presentation.

The interface has two levels. Welcome is an authored ink scene with broad negative space and a clear invitation to create or restore. Everyday use is a restrained signing instrument: one task, exact numbers and addresses, explicit outcomes, and no balances, prices, activity feed or chain-status claims. The ronin silhouette keeps its traveling hat, robes, sash and sheathed sword. Its main masses and gaps remain clean with restrained dry brush only at extremities. Do not reuse the old Vizor Samurai character or add overt national decoration.

This system is based on the existing Flutter screens and state contracts. Its adoption is not evidence of physical custody, OS authentication, camera acquisition, online settlement, device support or release readiness.

## Typography

A real Flutter specimen compared Newsreader, Fraunces, Instrument Serif and inherited Young Serif with a two-line Welcome headline, the action labels, exact amounts and addresses. Newsreader was selected as a design implementation choice: its open letterforms and quiet weight fit the accepted Welcome composition. Fraunces supplied more weight and personality; Instrument Serif was visibly narrower; Young Serif recalled the inherited Vizor language. This is a rendering-based decision, not a claim that generated image lettering identified an exact font.

- **Brand display:** locally bundled Newsreader72pt Regular, 56/1.08 on ordinary phone layouts. Only Welcome and occasional non-sensitive brand display use it. The exact headline is **Privacy by default**, with an explicit line break after **Privacy** and no final period; existing large-text reflow applies and no subtitle is added.
- **Task headings:** Geist medium, 28/1.2; detail headings22/1.25; section titles18/1.3. Operational Home stays calm and does not repeat the Welcome headline or large scene.
- **Reading and controls:** Geist regular16/1.5 for instructions,14/1.5 for support; Geist medium14/1.3 for actions and13/1.45 for secondary labels. Amounts use Geist medium44/1.12 with tabular figures and a smaller currency unit. At large text they reflow without losing the exact body-size value.
- **Verified values:** Geist Mono13/1.6, LTR for addresses and identifiers. Full values wrap; never ellipsize a value the user must verify.
- **Status display:** Newsreader 40/1.08 for threshold status headlines only, such as **Wallet removed** after verified native removal. Never use it for review, warning or error titles. It scales with text.
- **Lockup:** the ronin mark with **Vizor Vault**, Vizor in medium and Vault in regular body colour. It is a logo: a fixed size (header 21, Welcome 34) with the semantics label "Vizor Vault", so it does not follow text scaling.

Review headlines trim only insignificant fractional zeros from integer zatoshis, with the action on its own eyebrow line and the medium-size ZEC unit on the number's baseline. Keep the exact number unbroken: start from the user's scaled preferred headline size and reduce only this numeric headline in measured steps toward about 28 rendered logical points, with a rare minimum of 25.5 for the longest valid amount at 320 with large and bold text. First fit the number and ZEC together; if needed, keep the number intact and put only ZEC on the next line. Within this headline only, keep the ZEC token's family and weight and cap its rendered size at the smaller of its preferred scaled size and 60% of the selected number size. Preserve the user's scaling for all other text; never round, split digits or clip the value. Facts and value-bar legends render all eight decimal places; their insignificant trailing fractional zeros use the secondary text colour and significant digits remain primary. Never round a tiny amount. Semantics expose the complete canonical value without padding. Addresses show only a known human-readable address prefix separately, then four-character groups; transparent Base58 prefixes remain in the first group. Lines break between groups and semantics read the unspaced value. Hashes, digests and heights remain complete. Names that read as one unit, such as Account 0 and Zcash testnet, keep their identity readable at large text.

All text except the lockup scales with the platform preference. No runtime font download. The shipped [Newsreader source](https://github.com/productiontype/Newsreader) is revision cfcb4f7af0e5; its SIL OFL is bundled with the asset. The other comparison candidates are not shipped.

## Color and surfaces

Use the semantic color roles above through the shared Flutter theme. Paper and stone establish appearance; mist surfaces separate groups without heavy cards. Primary action is ink on paper in light appearance and pale paper on stone in dark appearance. Crimson is the seal. It marks that this phone is signing or has signed, and nothing else: it fills **Slide to sign** behind the knob during deliberate approval. Light appearance uses #A83861 and dark uses #D9718F (5.76:1 and 5.56:1 against their grounds); text on the seal uses the ground colour of the same appearance. Never use crimson for selection, links, decoration, or sent and confirmed states. Positive, warning and destructive colors reinforce a normal-text label and distinct icon.

Verify normal-text contrast at4.5:1 and large text/control edges at3:1 in the actual role pairs. Focus uses a clear heading-color ring outside the control rather than a barely visible tint. Disabled, pressed, focused and loading states must differ without moving the layout. Loading never implies authentication or successful signing.

Use flat grouped surfaces, thin tonal rules and quiet address wells. Routine UI has no blurred backdrop, floating-card stack, ornamental brush border or large illustration; Home's horizon band in Imagery is the single exception. QR plates remain pure white with square black modules and the established quiet zone in both appearances.

## Layout and dimensions

Use spacing4,8,12,16,24,32,48 and64. Phone content insets are24, reduced to20 at widths below360; every screen takes its inset from the single `HazeSpacing.pageInset` rule. Task content caps at640-680. Buttons have a minimum56 height; close/icon actions have at least48 targets with24 icons. Routine control radius is14, grouped surfaces16, and the same action shape is used on Welcome. Heights are minimums; text may grow.

Every screen respects native safe areas. Settings is one screen entered from Home's gear or Welcome's Settings action, with a Testnet switch for the same wallet. The switch is disabled until a wallet is ready; setup initializes Mainnet only. First Testnet entry uses one device-credential prompt, cached switches use none. Every cold process starts Mainnet. The remaining groups are Account, Protection, Recovery backup, Passphrase wallet, About and Danger. Edit the account name inline. Address checking, recovery-word consent and removal use the same display name as Home and signing review, including the passphrase-wallet label. Home shows account/network/access chips, one short status and a bottom **Scan request** dock; preserve connection and restored-birthday guidance. A dock reserves body space instead of covering it. Sensitive decisions use one X and a slide, without a consent checkbox. Keep the current controller admission conditions. At large text, the body may scroll while the action remains reachable. Never shrink text, clip values or cover native input with the keyboard.

Focused tasks align titles to the page inset. Signing, account QR reveal, recovery-word reveal and wallet removal use the same bottom X-plus-slide dock, with a 48-point cancel target and no app-bar duplicate. Native recovery entry keeps its existing trailing close target (44 points iOS, 48 dp Android), concealment and cleanup. Other screens keep their navigation. Back pages use a leading Back and centered title. Headers grow and wrap with text. On dense review layouts, the title scrolls with the body instead of consuming a fixed toolbar. The slide uses the full dock width with the X on a separate row, preserving the selected text scale and exact result label. Native preflight infers supported requests; no manual type picker is added.

No scrollbar is permanently visible; long lists keep the platform's transient indicator. The focus-safe 32-point bottom fade appears only when more content follows, never handles input, and stays disabled for scans and QR codes. The shared QR plate fits inside the available body after reserving the dock and safe areas. Scanning starts with **Point your camera at the request** and an empty progress bar; verification keeps a full bar with a visible activity indicator. Use one **Step 1 of 2** heading without repeating the scan title. It preserves square modules and the original quiet zone. While preparing, show an equal-size grey **Preparing QR…** plate without layout shift. Multipart controls use one rounded **Part 1 of 2 · Pause · Next** row. Layout evidence does not establish optical reliability.

## Welcome composition

Compose artwork, the Vizor Vault lockup (vector ronin mark and live wordmark), live headline and controls independently. The generated screen reference is not a UI asset. The logo/headline group sits in the upper reading area. The illustration retains its displaced landscape, water, mist, lower-right ronin and broad ink path. Paper and matching night artwork are locally bundled lossless WebP assets.

**Create wallet** and **Restore wallet** use the shared button system at the bottom: filled primary Create and text/tonal secondary Restore, never outlined. Create enters preparation/protection. Restore probes once noninteractively and starts native restore only for the currently admitted profile. Android prefers measured StrongBox, otherwise measured TEE; software, unknown and unverifiable protection remain blocked. A stale probe after Back, background or route replacement cannot launch recovery. Keep only localized mist behind controls. Narrow and large-text layouts reflow with reachable actions.

A real returned status notice remains an accessible status, not a marketing subtitle. Do not add promotional support copy, security slogans, fabricated backup state or a fake custom unlock keypad.

## Imagery

The Welcome scene is the only artwork. How much of it a screen shows depends on what is at stake there.

- Threshold screens (Welcome, and the moments after creation, restoration or removal) may show the full scene.
- Home at rest shows one horizon band: the distant mountain and mist cropped from the Welcome artwork (852×1846 source, crop x 0–550, y 940–1254 in both the paper and night assets), never cutting the ronin. It fills the space left after all Home content, runs edge to edge, is at most 22% of the viewport height, fades at top and bottom, and is excluded from semantics and pointer input. Omit it at 1.3× text and above, below 640 logical points of height, or when less than 96 points remain. It never adds scroll extent and never sits under a control.
- Reviews, QR codes, authentication, recovery words, address results and every other decision or private surface carry no imagery. There, identity comes from the shared review hierarchy and the crimson seal.

## Shared component and state language

- **Task page:** leading-aligned heading, short instruction, grouped content and one primary next action. Initial, loading, empty, error and recovery states keep the same reading order.
- **Facts/ledger:** exact amount and destination first; related fees, debit and verified change grouped once. Disclosure reduces repetition without hiding material facts.
- **Choice:** a whole-row or chip48 target with text, selected mark and visible focus. Protection choices use neutral mist surfaces and ink checkmarks rather than the default secondary accent. Protection remains based on the existing observed native profile and explicit platform contract.
- **Status:** use one shared panel for errors, blocked states, unlock help, phrase failure and unsupported payments: a mark, direct title, one sentence, one primary action, at most one secondary row and collapsed **Details for support**. Center short device-protection/check/unsupported, opening-wallet, storage-error, unlock-help and **Viewing stopped** content vertically within the usable body between its header and dock. Long content and large text scroll without moving or covering the dock. Account-QR consent, recovery-word consent and idle wallet removal use the same centered usable-body layout, with a fixed X-plus-slide dock and scrollable large-text content. Keep cancelled, expired, rejected and cleanup-blocked outcomes distinct. A denied request says it was not approved; a stopped request does not attribute the stop to user cancellation. Wrong-network, unsupported-address, resource-limit and expiry-height refusals offer Close request and their required preparation step, rather than retrying unchanged input.
- **Signed handoff:** **Done** conceals the QR, terminally retires the request and round through the hidden-frame cleanup barrier, then returns Home without a completion notice or response redisplay action. Response controls and any same-round continuation stay within the request screen before Done. Interruption retains its caution that the wallet app may already have received the response; neither outcome claims receipt, broadcast or cancellation of a signature. Process-scoped interruption notices contain no transaction data.
- **Product copy:** at most two guidance sentences and one warning per screen. Put long explanations and measurements in the shared Details bottom sheet. Keep digests and internal identities off product content. A startup storage fault that requires restarting the app does not offer an in-process recheck. Wallet removal remains inside the recovery guidance and Settings, rather than alongside the storage error actions. Fixed diagnostics appear only in collapsed **Details for support**, separate from recovery instructions; authentication retry pages omit them. Preserve signing bindings internally. Use **wallet**, **Unlock wallet** and **recovery words** consistently and give an ordinary-language next action. A storage-validation fault says **Your wallet data didn't pass its check** and **Keep your recovery backup before continuing.**
- **Request admission:** infer the supported kind through the native preflight and disclose its payment effect. There is no manual type picker. Response Done conceals the QR and returns Home without implying cancellation, receipt or broadcast.
- **Notice:** one shape for information, caution and verified results: a 2-point leading rule and an icon in the tone colour (info secondary, caution warning, verified positive), a title and one sentence. Tone is never the only cue.
- **Fact row:** label at the leading edge and value at the trailing edge; values stack under labels at large text or narrow width. Use this alignment for supporting facts; the main Amount follows the shared Vizor review hierarchy.
- **Navigation row:** icon, title, subtitle and chevron. At 1.5× text and above, drop the leading icon, align the chevron with the title's first line and keep the subtitle one step smaller in the secondary role.
- **Heading mark:** remove decorative bordered heading tiles. Status panels may carry one plain mark. Group secondary actions as uniform rows rather than mixing chips, centered buttons and outlined controls.
- **Scope line:** retain the native transaction/account scope in the review body without duplicating it in the action dock.
- **Private handoff:** native auth and native recovery words stay native. Flutter shows the reason and outcome, never OS credential collection or recovery words.
- **Input:** recovery and passphrase entry use the native system keyboard with secret-input protections, no clipboard and no state restoration; never introduce a Flutter text field for recovery words. Keep the active word pinned above the native word grid and local dictionary suggestions next to the system keyboard. A unique prefix has a dim native-only completion; Return or Space confirms it, with no automatic advance. The underlying iOS text field stays secure to suppress dictation while a native drawing shows the active prefix and completion. Suppress standard keyboard dictation within supported platform APIs without adding a step. Any ordinary non-secret text input uses labels, visible focus, stable validation feedback and safe keyboard scrolling.
- **Navigation:** Home's gear opens the single Settings screen. There is no Security sub-screen. Protection measurements, device observation and preview explanations live in the Details sheet. Recovery, passphrase-wallet actions and removal retain separate deliberate native operations and authentication. Hide unavailable wallet actions when no vault exists. Optional context controls expose only verified metadata.

Cold launch unlocks the stored vault with the phone’s passcode, PIN, pattern or password. That protected read installs only a process-memory viewing context; seeds and plaintext are cleared before Home appears. Review and receiving-address checks use that context without another prompt. Slide to sign and recovery-word viewing keep separate fresh protected access. Account reveal keeps consent and its slide, then uses only the selected native process viewing identity without another OS prompt. Returning from the background does not prompt for app entry again. Viewing readiness grants no signing authority and never reveals account data without explicit consent and slide; it is not stored as a persistent unlocked flag. There is no app-specific PIN or biometric authentication path.

Settings offers **Open a passphrase wallet** through native secure input with two entries and a separate credential read. Keep the fixed **Passphrase wallet (Account 0)** label. Explain on the input screen that a different passphrase opens a different valid wallet, the passphrase is not saved, and recovery requires both the words and the exact passphrase. Actual background/lock ends the context. Add no persistent hidden-wallet identity. Switching networks keeps the same open passphrase wallet. Closing drops both hidden network views and restores the selected base viewing context without warm-entry authentication. Unknown context shows **Wallet unavailable**, disables actions and offers keyless **Check wallet**, without falling back to the base account. Signing still requires fresh approval authentication; account QR still requires its own consent and slide.

Recovery entry and review share one numbered 24-word grid (three columns at normal phone width, fewer columns at large text without shrinking). Accepting word 24 dismisses the keyboard and keeps the same native indices for review. Tap a word to edit only that position and return to the grid. The bottom **Restore wallet** action performs the existing checksum and completion; checksum errors stay on the editable review and require a correction before retry. Restore has no three-word challenge; create and physical-dice create retain it. Creation backup and recovery-word viewing use the same one-screen grid, with the original concealment, cleanup and deadlines.

### Optional physical-dice creation

Device protection keeps **Create wallet** as the primary action. Its Other
options group offers **Create with physical dice** only for creation. The native
flow clearly distinguishes the 24 starting words used for offline recomputation
from the final wallet backup, clears them before entry, and presents six physical
face controls, a count and Undo. Repeated rolls preserve scroll position and
control focus. The 50-to-256-roll range and native distribution rejection remain
explicit; the check does not certify randomness. After mixing, reuse the ordinary
backup and protection flow under its original lifetime. No dice input, starting
words or final phrase belongs in Flutter or a QR payload.

## Motion

Routine motion uses short, purposeful opacity/position feedback. Starting values are140ms for feedback,200ms for disclosure and220ms for safe non-private route changes, with small travel and deceleration. Tune against actual content; repeated input retargets from the current value. Do not retain an outgoing private screen in an AnimatedSwitcher, delay concealment/cleanup or animate QR modules, numbers and addresses.

The exceptional paper reveal occurs once after creation/restoration reports completion AND a fresh inventory confirms locked storage with the exact expected profile. A native completed reply alone cannot start it. Existing-vault bootstrap, limited preview, failed/pending/mismatched inventory, ordinary navigation and signing never trigger it.

The paper reveal lasts about 1.2 seconds and uncovers one stationary Home, with no second surface change. Interruption, background, route change or skip immediately reveals the current valid target. Reduced motion uses an immediate or brief opacity equivalent. Focus and semantics never reach invisible actions. Do not reuse old Samurai artwork or claim physical smoothness without frame-time evidence.

## Screen and validation scope

Apply this system to Welcome; storage/preparation/protection; create and restore handoffs; locked Home and OS unlock context; account sharing; request/address scans; ordinary, multiple-recipient and independent-batch reviews; signing/auth/response/result states; settings/security; phrase/recovery/removal and cleanup-blocked states. The separately authorized selected-network linked-TEX and transparent-operation routes use the same Scan request and bound approval flow; visual adoption never admits another unsupported profile.

Capture real production widgets in light/dark,320×568 and390×844, larger text, focused/keyboard states, reduced motion and interruption/reversal. Preserve deliberate bound approval, immutable review, native-enforced lifetime, native privacy and exact hidden ACK/drain. Finish with source-bound simulator screenshots and representative FrameTiming observations. A static image, host test or build is not a smooth-device, physical-camera, hardware-custody or complete-MVP claim.

## Signing, QR, and recovery contracts

**Payment review.** Use this order: action plus recipient amount; route; proportional value bar; privacy/result box; full destination and message; decision dock. The recipient amount is largest, with an action eyebrow above it and an exact headline that trims only insignificant fractional zeros. ZEC uses the medium text token on the amount baseline. Facts and the value-bar legend keep all eight exact decimals, with insignificant zeros dimmed; full precision and accessibility values are preserved. Source/destination nodes show only native-verified pool tags; transparent counterparts use caution. Divide a verified input into recipients, fees and retained value, with exact legend amounts and one segment per recipient. If only value-balance arithmetic is proven, say **Spending from (checked total)** and omit unproven pools/addresses. Never invent an aggregate input across dependent transactions. Show every full four-character-grouped address open, never ellipsized. Messages use a quiet bubble; raw memo bytes and bindings go under **Details for support**. Retained funds are **Back to you**. Show external debit once in the body. The dock says **Slide to send 0.002 ZEC** using the exact recipient amount. Presentation does not change admission.

**Migration review.** Describe verified internal pool movement as **Move**, with source/destination nodes and **Stays in your wallet. Only the pool changes.** The fee is the only external debit. Preserve each native member's exact effects and dependencies; an operation label never proves all wallet notes were selected. Give no completion-time, broadcast or confirmation claim. Response summaries use actual retained amounts. Private preparation and transfer share the existing ordered operation, not a second post-mining signing flow.

**Scrollable content.** At 390×844 and ordinary text, non-list screens fit without scrolling. Long recipient/transaction lists and large-text layouts may scroll. No permanent scrollbar; lists keep a transient platform indicator. Keep the focus-safe bottom fade only while content follows and never on scans/QR. The decision dock stays outside. Scrolling never records comprehension or grants authority.

**Address results.** Keep Hide and return home in a separate safe-area decision dock at every text size, so the content fade cannot wash out the action. The body retains its transient platform scroll indicator and focus-safe fade; neither may cover the dock. This is a privacy dismissal, not approval of an address or peer. Always show the full address as read-only text, without selection or clipboard actions.

**Pool roles.** Address kind and selected on-chain output pool are separate native facts. Show each destination's actual pool beside its complete address; never infer it from an address prefix. Disclose all owned internal outputs, zero through N, and retain input/output pool totals and verified movement in reachable details. Describe internal-only effects neutrally rather than inventing a payment or migration intent from counts. A missing change output has no fabricated address.

**Batch review.** Every supported operation retains its exact native scope and constituent disclosures. A dependent migration stage is not an independent batch. Each transaction retains its own verified source, recipients, fee and retained outputs; never combine distinct transaction inputs into a fictional batch input. For multiple transactions, show the native aggregate recipient amount, network fee and external debit before the ordered recipient disclosures. Keep every full recipient address, exact amount, memo and verified pool open in the primary body; only transaction mechanics and internal-output details collapse into Transaction details. Long lists may scroll with the single approval dock fixed. Show the native aggregate external debit once at the decision boundary. A signature response never means broadcast, mining or whole-migration completion.

**Linked TEX and transparent operations.** Use the same hierarchy. Verified transparent recipients show **Public recipient. This amount and address will be visible on the blockchain.** Shielding uses **Becomes private.** Its source node shows **Transparent** only when the verified input counts establish that pool. Linked/multiple transactions have member step chips above routes and one result box at the end. Show one combined **Network fee**; temporary input/output, individual fees and dependency details remain reachable. Use only amounts/pools present in the verified projection. Keep one bound approval and fresh authentication for the scanned round, with no picker or new pairing path.

**Approval actions.** Use three button styles: filled primary, text/tonal secondary, destructive. No outlined buttons. Each screen has one primary action. Sensitive decisions use result-labelled slides: **Slide to show QR**, **Slide to view words**, **Slide to remove**, **Slide to send 0.002 ZEC**. Removal is destructive and retains the final native confirmation. Approval binds the immutable owner; OS key-access authentication follows it.

QR exchanges are untimed by default. Settings offers **Close QR screens automatically** with **Applies to new QR exchanges.** Enabling saves immediately; disabling requires one device-credential authorization while the visible setting stays ON. Existing owners and retained responses keep their captured policy. Show **Review closes in m:ss** only when timed and in the final minute, using the unchanged authoritative review deadline. For every unsigned review, show the shared result-labelled slide and one small X, without a top close or large Cancel. Pointer approval starts within the knob's bounded touch target (its visual box plus 8 logical points), reaches the endpoint and releases. After that valid start, horizontal overshoot clamps to full progress and vertical movement may stay within 1.5 track heights above or below the track's center. Release completes only at 95% progress or more within that corridor; reaching the end while still touching never completes. Signing fills with crimson; reveals use neutral ink and removal uses destructive tone. Incomplete input, leaving the vertical corridor, additional pointers, lost focus, background, route replacement or a changed binding cancels intent. Completion is at most once. Keyboard and assistive activation use the same binding and fresh authentication.

Keep the selected text scale: labels wrap and controls grow instead of shrinking or ellipsizing. A cancelled slide returns to rest with reduced-motion support. The slide repeats the recipient amount; external debit and fee appear once in the body. Viewport exposure is not proof of reading; no last-recipient gate is adopted.

Every review keeps the action dock outside the independently scrollable body at ordinary and large text. Full addresses, exact monetary values, pool effects, expiry height and any dependent schedule remain reachable without rounding or ellipsis. Reflow long amounts at the decimal boundary with complete accessibility values and a responsive type style that preserves the selected text scale. While approval is pending, replace the slide with visible operation-specific progress in the same dock footprint and keep the request index and frozen review in place. Use **Request N of M** for successive signing requests. Signing authentication appears over the unchanged review; do not insert a separate Authenticate to sign page. Retain the exact frozen native scope and explain fresh key-access authentication without drawing OS credentials. A timed session uses the accepted native deadline contract; it is not a chain-height countdown and retry never extends the lease. Response controls and a valid next-round transition may reuse the owner only while the request screen still owns the flow. Done conceals the signed response, terminally retires that owner after the hidden-frame barrier and returns Home without a completion card or redisplay entry. Concealment does not prove receipt, verification, durable checkpointing, broadcast or confirmation.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** Only external ownership uses **Receive address verified**. Internal change and not-owned results retain distinct text/icons, full canonical address, account/network and next action. Use **Shielded address** without a hard-coded pool name. Ownership does not verify the wallet app, balances or confirmations. Keep Hide docked and conceal before Home; no clipboard/share export.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to Vizor.

**QR and native handoffs.** QR surfaces identify their direction and payload role through the task title and short instruction without implying network activity. Request scanning says **Scan the request shown in your wallet app.**; signed response says **Scan this response with your wallet app.** Do not repeat the direction beside those instructions. Account QR is one static frame, with no part counter, Pause or Next controls. It gives one plain instruction to scan and connect the account, with only the lower **Hide account QR** dismiss action, preserving exact-id cleanup. Compact large-text scanning puts the camera first, followed by the step and guidance. Request and address scanning use a 6-point continuous bar with rounded track and fill ends. Request scanning shows one continuous progress bar (received unique parts divided by source parts), explicitly estimated and capped below 100% until the native owner reports completion; never draw one segment per part. Animated QR plates carry one control bar of the plate's width directly below them, with the part count, **Pause**/**Play** and **Next** at 48-point targets and no per-part dots. Reserve the same plate and disabled control geometry while preparing, and read or paint no QR frame before the display lease is active. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Request flow.** Home opens the camera directly through **Scan request**, without a type choice or Start scan page. Use **Step 1 of 2**, a rounded inset viewport, one native progress bar and one docked **Cancel** for both scanning and verification. Stop capture and acknowledge the hidden camera before native verification, retaining the same viewport layout. Verification uses the process viewing context with no prompt. Fresh protected access begins only after bound slide approval, over the unchanged review.

**Signed response.** Show **Step 2 of 2**, the stable centered QR plate and **Scan this response with your wallet app.** Keep square black modules and the original white quiet zone. Signing-round responses give each successfully loaded frame a 250ms visible dwell before requesting the next; generic/eager QR players retain their existing 500ms interval. Loading stays serial and hidden or stale frames are erased. Merge guidance into one sentence and keep immutable signed details reachable. Show the countdown only in the last minute. After an accepted non-final round, X, Cancel or Back asks **Cancel remaining requests?** once. Keeping the flow preserves its exact owner, accepted prefix and original lifetime; confirming waits for terminal cleanup and the hidden-frame barrier before leaving. Background, lock and expiry still end the owner without waiting for that prompt. First-round cancellation before an accepted prefix stays direct. One **Done** hides the QR, terminally retires the request and round after the hidden-frame barrier, and only then returns Home without a completion notice or response redisplay entry. Reopening and next-round controls belong only to the request screen before Done. Do not imply receipt, signature verification, checkpointing, broadcast or confirmation. Keep awake/brightness only while the native display lease is visible and restore the previous OS state on every exit.

## Basic screen contracts

| Surface | Hierarchy and state meaning |
| --- | --- |
| Home | Lockup, account/network/access chips, one status line, short ready/connection guidance and quiet connect/address rows. **Scan request** stays in the bottom dock. Restored-wallet scan-now and birthday guidance remain accurate. Keep the horizon only in unused space; never imply connectivity, balance or chain success |
| Preparation/protection | Keep only user tasks: screen lock and staying offline. **This phone can protect your wallet**, one protection chip and Create lead the admitted result. Move exact observations and limited preview into Details. Automatic measured StrongBox/TEE choice follows the existing security policy with no user profile picker; unsupported/unknown protection remains blocked |
| Create/restore | Explain the native word/backup handoff. Completion requires fresh matching stored inventory before entering Home; Flutter never draws recovery words or OS credentials |
| Account reveal | Start every reveal with chips, two sentences and **Slide to show QR**, then native viewing-only disclosure without another OS prompt. Details explains public viewing access, including transparent activity/refunds, without showing raw keys. Center the stable native QR plate and retain deliberate Hide. Created/restored metadata gives exact conservative birthday guidance; missing metadata never blocks custody. Export does not establish pairing |
| Receive check | Stop and freeze capture before fresh native verification. External receive, internal change, not-owned and rejected input have distinct full-address results and next actions |
| Recovery words | Two-sentence exposure guidance, **Slide to view words**, then the existing fresh native read. No checkbox or duplicate top close. Words stay native in one numbered 3×8 grid, with scrolling at large text and unchanged capture/concealment barriers |
| Recovery guidance | Device failure and possible word exposure remain distinct. Connect and verify the fresh account/address before transferring to it; confirm the transfer before retiring old custody |
| Removal | **Remove this wallet?**, one sentence, one caution and **Words may be exposed? Move your funds first ›**. Idle uses X plus destructive **Slide to remove**, followed by the existing final native confirmation. Busy/unconfirmed dismissal is neutral **Close** and retry is neutral **Check removal again**. Keep exact drain/reconciliation; closing does not reverse deletion |
| Settings | One screen: Account, Protection, Recovery backup, Passphrase wallet, About, Danger. Remove Connection and the Privacy paragraph; move protection/privacy explanations into Details. Edit the native vault-bound display name inline; never export it or use it for custody identity. No recovery-word action without a vault, false backup-status claim, unverified cached alias or debug controls. Version reads actual installed package metadata, or shows Unavailable without affecting custody. Removal is last and destructive |

Native privacy, one-use authorization, the original native-enforced phase deadlines and exact concealed-frame acknowledgement/drain remain authoritative on every screen. A visual comparison records theme, viewport, text scale, fixture and source revision separately; widget captures do not replace actual simulator or physical acceptance.

## Do's and Don'ts

- Do derive every reviewed value and ownership claim locally from the parsed request and vault state.
- Do keep the exact immutable scope visible through review, approval, authentication, and signing.
- Do distinguish a single transaction, an independent batch, and a linked TEX plan in both language and structure.
- Do preserve full addresses, exact amounts, per-transaction fees, safe memo rendering, and accessible non-color status cues.
- Don't show balances, fiat prices, history, chain tip, confirmations, sync state, or any other online-wallet dashboard signal.
- Don't use the seal, crimson, or success treatment to imply that a payment was sent or confirmed.
- Don't hide a TEX dependency or present its funding and payment transactions as independent items.
- Don't allow a host summary, generic hash, or blind-sign path to replace locally derived transaction review.
- Don't place reviewer chrome, design-status badges, or simulated native controls inside the product UI.

## Shared components and native recovery presentation

Reuse Haze tokens and shared decision dock, status panel, account/network/access chips, Details sheet, rounded scan viewport with one continuous progress bar, stable QR plate and compact Settings rows. Testnet chips use caution. Text is at least 13 logical pixels before platform scaling. Scans are **Step 1 of 2**, responses **Step 2 of 2**, and **Cancel** stays unchanged during verification in the same viewport. Show the remaining-time countdown only in the final minute, without changing native deadlines.

Recovery words stay native. Keep entry above the system keyboard, local suggestions immediately above it, and accepted words in a fixed numbered 3×8 grid. Tapping a cell edits only that word. Unique-prefix ghost completion is accepted with one Return or Space, never automatically. After all words, review the same grid; checksum failure stays in place with a repair action. Restore adds no three-word challenge or authentication. Creation keeps its native backup challenge. Creation backup and recovery-word viewing use one 3×8 screen. At large text the word list may scroll without shrinking/clipping words. Clipboard, capture, lifetime and erasure protections remain unchanged.

Review motion is limited to a 220 ms ease-out bar fill and a route dot following the slide; reduced motion uses a static frame. Verified numbers, addresses and QR modules do not animate. Voting uses a dashed route, **Delegate** and **No funds are sent**, with existing native round/delegated-power facts. Removal absorbs **Words may be exposed? Move your funds first**, replacing the separate Settings row.
