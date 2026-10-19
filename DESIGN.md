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

Haze is the project codename for the independent offline signer. People meet it as **Vizor Vault**: platform display names, the app title, the Welcome and Home lockups and every companion instruction use that name, and Haze never appears in the product UI. The Dart package and native crates use the current seal namespace. Shared Haze-prefixed design components and the Haze design-system name remain internal; they are not product labels. Product instructions call the companion **your wallet app**. Vizor remains the verified executable integration; generic wording does not establish support for another app. Vault never lists or picks wallet apps. Connection surfaces give one concrete step: in the wallet app, choose to connect Vizor Vault, then scan this code. Repository, bundle, channel, native crate, fixture and protocol identities remain unchanged. The ronin-in-mist direction supersedes the earlier signet identity study for the application presentation.

The interface has two levels. Welcome is an authored ink scene with broad negative space and a clear invitation to create or restore. Everyday use is a restrained signing instrument: one task, exact numbers and addresses, explicit outcomes, and no balances, prices, activity feed or chain-status claims. The ronin silhouette keeps its traveling hat, robes, sash and sheathed sword. Its main masses and gaps remain clean with restrained dry brush only at extremities. Do not reuse the old Vizor Samurai character or add overt national decoration.

This system is based on the existing Flutter screens and state contracts. Its adoption is not evidence of physical custody, OS authentication, camera acquisition, online settlement, device support or release readiness.

## Typography

A real Flutter specimen compared Newsreader, Fraunces, Instrument Serif and inherited Young Serif with **Your own path.**, the action labels, exact amounts and addresses. Newsreader was selected as a design implementation choice: its open letterforms and quiet weight fit the accepted Welcome composition. Fraunces supplied more weight and personality; Instrument Serif was visibly narrower; Young Serif recalled the inherited Vizor language. This is a rendering-based decision, not a claim that generated image lettering identified an exact font.

- **Brand display:** locally bundled Newsreader72pt Regular, 56/1.08 on ordinary phone layouts. Only Welcome and occasional non-sensitive brand display use it. The exact headline is **Your own path.**; responsive line breaks are allowed and no subtitle is added.
- **Task headings:** Geist medium, 28/1.2; detail headings22/1.25; section titles18/1.3. Operational Home stays calm and does not repeat the Welcome headline or large scene.
- **Reading and controls:** Geist regular16/1.5 for instructions,14/1.5 for support; Geist medium14/1.3 for actions and13/1.45 for secondary labels. Amounts use Geist medium44/1.12 with tabular figures and a smaller currency unit. At large text they reflow without losing the exact body-size value.
- **Verified values:** Geist Mono13/1.6, LTR for addresses and identifiers. Full values wrap; never ellipsize a value the user must verify.
- **Status display:** Newsreader 40/1.08 for threshold status headlines only, such as **Wallet removed** after verified native removal. Never use it for review, warning or error titles. It scales with text.
- **Lockup:** the ronin mark with **Vizor Vault**, Vizor in medium and Vault in regular body colour. It is a logo: a fixed size (header 21, Welcome 34) with the semantics label "Vizor Vault", so it does not follow text scaling.

Review amounts render all eight decimal places from integer zatoshis. Insignificant trailing fractional zeros use the secondary text colour; significant digits remain primary. Never round a tiny amount. Semantics expose the complete canonical value without padding. Addresses show only a known human-readable address prefix separately, then four-character groups; transparent Base58 prefixes remain in the first group. Lines break between groups and semantics read the unspaced value. Hashes, digests and heights remain complete. Names that read as one unit, such as Account 0 and Zcash testnet, keep their identity readable at large text.

All text except the lockup scales with the platform preference. No runtime font download. The shipped [Newsreader source](https://github.com/productiontype/Newsreader) is revision cfcb4f7af0e5; its SIL OFL is bundled with the asset. The other comparison candidates are not shipped.

## Color and surfaces

Use the semantic color roles above through the shared Flutter theme. Paper and stone establish appearance; mist surfaces separate groups without heavy cards. Primary action is ink on paper in light appearance and pale paper on stone in dark appearance. Crimson is the seal. It marks that this phone is signing or has signed, and nothing else: it fills **Slide to sign** behind the knob during deliberate approval. Light appearance uses #A83861 and dark uses #D9718F (5.76:1 and 5.56:1 against their grounds); text on the seal uses the ground colour of the same appearance. Never use crimson for selection, links, decoration, or sent and confirmed states. Positive, warning and destructive colors reinforce a normal-text label and distinct icon.

Verify normal-text contrast at4.5:1 and large text/control edges at3:1 in the actual role pairs. Focus uses a clear heading-color ring outside the control rather than a barely visible tint. Disabled, pressed, focused and loading states must differ without moving the layout. Loading never implies authentication or successful signing.

Use flat grouped surfaces, thin tonal rules and quiet address wells. Routine UI has no blurred backdrop, floating-card stack, ornamental brush border or large illustration; Home's horizon band in Imagery is the single exception. QR plates remain pure white with square black modules and the established quiet zone in both appearances.

## Layout and dimensions

Use spacing4,8,12,16,24,32,48 and64. Phone content insets are24, reduced to20 at widths below360; every screen takes its inset from the single `HazeSpacing.pageInset` rule. Task content caps at640-680. Buttons have a minimum56 height; close/icon actions have at least48 targets with24 icons. Routine control radius is14, grouped surfaces16, and Welcome's primary action is a full-width pill. Heights are minimums; text may grow.

Every screen respects native safe areas. The operational shell has no persistent navigation bar; the **Settings** page is entered from Home’s small settings control. It contains a Security entry, the local Account name control, App information and Privacy. Security groups recovery and destructive removal with protection observations. Each focused task places its primary action in a bottom safe-area dock that reserves body space rather than covering content. Established vaults lead with **Sign a payment** and **Scan request**, followed by **Connect a wallet app**. Preserve the current creation flow: while connection introduction is pending after verified creation/restoration, the same card leads with **Connect your wallet app** and a **Connect** primary; **Scan request** remains directly available below it. A restored wallet says that an already connected wallet app can scan immediately. Restoring on this phone does not establish a new birthday; created/restored setup metadata remains authoritative for account QR guidance. At larger text, keep the primary control docked and move longer summaries into the scrollable body; the label may wrap and the control grows. A single consent checkbox belongs directly above its action in the same dock, with an 8-point gap; both remain visible together while explanations scroll. When the safe viewport has fewer than 380 logical points per unit of text scaling, remove repeated body headings and decorative heading icons from consent screens. Put the account task title in the app bar and keep at least three lines of the initial privacy warning visible above the dock. Use a concise explicit consent label with the full privacy explanation and private-place commitments retained in the scrollable body; do not reduce text scaling, type sizes or hit targets. Multi-step preparation checklists, profile choices and errors stay in content. Preserve the controller's existing enabling conditions. Keyboard overlap must not cover the focused field or its recovery/next action. No font shrinking, fixed-height text clipping or horizontal address scrolling.

Focused tasks align their title to the page inset. Signing review has its one dismiss X beside the slide; other dismissible tasks put it at the trailing edge. Native recovery setup follows the same trailing close convention with a 44-point target on iOS, a 48-dp target on Android and a spoken cancellation label; its existing concealment and cleanup remain authoritative. Back-navigation pages retain a leading Back and a centered title with symmetric reserved space. Headers scale their toolbar with text size and wrap titles onto two lines instead of truncating the task. Core signing infers a supported request kind through the bounded native preflight. It has no manual request-type selector and never reinterprets an unsupported payload as a supported profile.

Scrollable text content retains the thin scrollbar and focus-safe32px bottom fade. Hide the fade at the end; it never handles pointer input. No More below strip. Disable the fade for active camera and account/response QR surfaces throughout scrolling; the thin scrollbar remains. Scan-critical imagery is never covered by a fade, badge, glow or distortion. Bound account and response QR plates by the available body width and height after reserving the action dock and native safe areas, so the complete square code and quiet zone fit within the visible viewport. Keep modules square and preserve their original quiet zone; layout evidence does not establish physical scan reliability.

## Welcome composition

Compose artwork, the Vizor Vault lockup (vector ronin mark and live wordmark), live headline and controls independently. The generated screen reference is not a UI asset. The logo/headline group sits in the upper reading area. The illustration retains its displaced landscape, water, mist, lower-right ronin and broad ink path. Paper and matching night artwork are locally bundled lossless WebP assets.

**Create a wallet** and **Restore a wallet** occupy the bottom thumb area within safe insets. Create enters the preparation checklist and explicit protection screen. Restore skips the checklist, performs one noninteractive capability probe and proceeds directly to native restore only for explicitly available StrongBox or the current iOS device-passcode profile. TEE-only and every unsupported, unknown, unverified, software or malformed result stays on the protection screen for deliberate choice or retry. A changed intent must be deliberate, and stale probe results after Back, background or another route cannot launch native recovery. Keep only localized mist behind the controls, not a full-screen readability wash. At narrow widths or larger text, the entire composition reflows and scrolls while actions remain reachable.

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
- **Status:** one restrained mark at the leading edge, direct headline, one explanation and a concrete next action, all aligned to one edge. A returned status such as **Signing stopped** is read first, before the task heading. Distinguish cancelled, expired, rejected, cleanup-blocked and signed locally.
- **Unconfirmed signed handoff:** hiding or interrupting a signed response erases the QR and review immediately, then preserves only a public warning that the wallet app may already have received it. Keep a quiet, useful next action on Home and before a new scan: check the wallet app before signing the transaction again. **My wallet scanned it** does not establish receipt, and hiding never cancels a signature. This process-scoped status contains no transaction data.
- **Product copy:** keep request digests, review/effect hashes and other diagnostic identities out of product screens. Fixed storage inspection codes may appear only inside a collapsed **Details for support** disclosure, outside the primary explanation and recovery instructions; authentication retry screens omit them. Preserve the exact internal signing bindings. Describe an unavailable action and its next safe step in ordinary language; do not expose implementation terms or turn a generic request failure into a custody warning.
- **Request admission:** infer the supported kind through the native preflight and disclose its payment effect. There is no manual type picker. Response Done conceals the QR and returns Home without implying cancellation, receipt or broadcast.
- **Notice:** one shape for information, caution and verified results: a 2-point leading rule and an icon in the tone colour (info secondary, caution warning, verified positive), a title and one sentence. Tone is never the only cue.
- **Fact row:** label at the leading edge and value at the trailing edge; values stack under labels at large text or narrow width. Use this alignment for supporting facts; the main Amount follows the shared Vizor review hierarchy.
- **Navigation row:** icon, title, subtitle and chevron. At 1.5× text and above, drop the leading icon, align the chevron with the title's first line and keep the subtitle one step smaller in the secondary role.
- **Heading mark:** task pages show their icon in the bordered tile; status pages show a plain mark. Secondary actions on a task page sit in one **Other options** group of uniform rows, never as a mix of chips, centred buttons and outlined buttons.
- **Scope line:** retain the native transaction/account scope in the review body without duplicating it in the action dock.
- **Private handoff:** native auth and native recovery words stay native. Flutter shows the reason and outcome, never OS credential collection or recovery words.
- **Input:** recovery and passphrase entry use the native system keyboard with secret-input protections, no clipboard and no state restoration; never introduce a Flutter text field for recovery words. On iOS, mask the word currently being typed while keeping accepted words and local BIP39 suggestions visible. Suppress standard keyboard dictation within supported platform APIs without adding a step. Any ordinary non-secret text input uses labels, visible focus, stable validation feedback and safe keyboard scrolling.
- **Navigation:** enter the merged Settings page from Home's gear. Its Security entry opens a subordinate page for recovery, removal and the current native protection observation and reinspection; Back returns to Settings, then Home. Preserve Home's scroll position. Optional account/context controls expose only verified metadata.

Cold launch unlocks the stored vault with the phone’s passcode, PIN, pattern or password. That protected read installs only a process-memory viewing context; seeds and plaintext are cleared before Home appears. Review and receiving-address checks use that context without another prompt. Slide to sign, account reveal after consent and recovery-word viewing each keep their separate fresh protected access. Returning from the background does not prompt for app entry again. Viewing readiness grants no signing or export authority, and is never stored as a persistent unlocked flag. There is no app-specific PIN or biometric authentication path.

Security offers **Open a passphrase wallet** through native secure input, with two entries and a separate device-credential read. The selected wallet uses the fixed **Passphrase wallet (Account 0)** label. Explain that the passphrase is not saved, leaving or locking the app closes this wallet, and recovery requires both the recovery words and the exact passphrase. Do not add a persistent hidden-wallet name, presence marker or account list. Closing restores the base viewing context without a warm entry prompt. Unknown context state shows **Wallet unavailable**, disables wallet actions and offers a keyless **Check wallet** retry; it must not display the base account as a fallback. Opening does not authorize a later signature or account QR reveal.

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

Use the historical asymmetric three-patch paper reveal as a visual reference only. The Home underneath stays stationary; a bounded paper layer is erased by offset radial gradients. A starting760ms duration is provisional until runtime review and FrameTiming measurement. Interruption, background, route change or user skip reveals the current valid target immediately and releases input. Reduced motion/accessibility navigation uses an immediate or brief opacity-only equivalent with no mandatory wait. Focus and semantics must not reach an invisible action beneath the paper. Completion re-enables traversal without forcing focus onto an action. The bounded gradient layer requires runtime frame-time measurement before smoothness claims. No old Samurai artwork is reused.

## Screen and validation scope

Apply this system to Welcome; storage/preparation/protection; create and restore handoffs; locked Home and OS unlock context; account sharing; request/address scans; ordinary, multiple-recipient and independent-batch reviews; signing/auth/response/result states; settings/security; phrase/recovery/removal and cleanup-blocked states. The separately authorized selected-network linked-TEX and transparent-operation routes use the same Scan request and bound approval flow; visual adoption never admits another unsupported profile.

Capture real production widgets in light/dark,320×568 and390×844, larger text, focused/keyboard states, reduced motion and interruption/reversal. Preserve deliberate bound approval, immutable review, native-enforced lifetime, native privacy and exact hidden ACK/drain. Finish with source-bound simulator screenshots and representative FrameTiming observations. A static image, host test or build is not a smooth-device, physical-camera, hardware-custody or complete-MVP claim.

## Signing, QR, and recovery contracts

**Payment review.** Follow the value-flow arrangement from `rowan/vault-design-pass`, adapted to the current native-verified review. Show the actual selected input value and verified source pools, every recipient with its amount, pool and full address open in place, one **Network fee**, then every verified retained output or **No change returned**. Owned external payments remain recipients; internal outputs remain retained funds, including zero-valued outputs. Never infer a pool, ownership or intent from an untrusted label or address prefix. Preserve raw memo bytes and exact native bindings under **Details for support**. If a projection proves only value-balance arithmetic rather than an input sum, use **Validated value in** and omit an unproven source pool or address. The native non-owned external payments plus fee appear once as **Total leaving Account 0**, in the ordinary decision dock or in the scrollable body at large text. This arrangement supersedes the earlier Vizor-mirror row ordering and does not enable an unsupported native profile.

**Migration review.** A single transaction with positive required Orchard inputs, only zero-valued preauthorized padding elsewhere, and one owned internal Ironwood output uses **Review migration**. This title describes verified effects; it does not authenticate the producer's operation name or prove that every spendable wallet note was selected. Use the common verified value flow, with the destination labelled **Migration output** and marked as retained in this account. The actual fee is the only external debit. The response summary repeats the exact retained output amount. The offline Vault shows no completion-time estimate or broadcast/confirmation guidance. Mixed inputs, external payments, multiple destinations and dependent scopes retain their separate generic reviews; internal-only response summaries use the sum of actual retained outputs, never a zero external-payment placeholder. Private scheduled migration remains deferred.

**Scrollable content.** Use a subtle 32px bottom fade inside the content viewport and a thin scrollbar. The fade ignores pointer events, disappears at the content end, and yields to focused controls and their full choice labels. Keep navigation and decision areas outside it. Do not add reading-position text or a section-progress strip. At large text, long summaries remain in the scrollable body while the primary action stays in its bottom safe-area dock. A scroll indication never records comprehension or changes signing authority.

**Address results.** Keep Hide and return home in a separate safe-area decision dock at every text size, so the content fade cannot wash out the action. The body retains its independent scrollbar and focus-safe fade; neither may cover the dock. This is a privacy dismissal, not approval of an address or peer. Always show the full address as read-only text, without selection or clipboard actions.

**Pool roles.** Address kind and selected on-chain output pool are separate native facts. Show each destination's actual pool beside its complete address; never infer it from an address prefix. Disclose all owned internal outputs, zero through N, and retain input/output pool totals and verified movement in reachable details. Describe internal-only effects neutrally rather than inventing a payment or migration intent from counts. A missing change output has no fabricated address.

**Batch review.** Every supported operation retains its exact native scope and constituent disclosures. A dependent migration stage is not an independent batch. Each transaction retains its own verified source, recipients, fee and retained outputs; never combine distinct transaction inputs into a fictional batch input. Show the native aggregate external debit once at the decision boundary. A signature response never means broadcast, mining or whole-migration completion.

**Linked TEX and transparent operations.** Use the same verified value-flow hierarchy, full recipient addresses and one **Network fee** combining linked fees. Show **This recipient is public** for a verified transparent recipient. Retained funds use only verified amounts, pools and any address actually supplied by the native projection. Keep the two-transaction dependency, temporary output/input, individual transaction fees and expiry under **Details for support**. Do not invent an input pool or address when the verified projection does not carry it. Retain the common X and Slide to sign dock, fresh protected signing access and response handoff; no profile picker or separate pairing path is added.

**Approval actions.** Give each screen one filled primary action. Use quiet buttons or rows for secondary navigation, discard, and supporting detail. Approval applies to the immutable review already shown; the following OS authentication surface controls key access and does not approve transaction content.

For every unsigned supported review, use one **Slide to sign** control with a small square **X** beside it in the safe-area decision dock. Do not repeat an app-bar close action or a large Cancel button. Pointer approval begins on the knob and completes only after a deliberate drag to the endpoint and release. The crimson seal fills behind the knob. Incomplete input, leaving the track, additional pointers, lost focus, backgrounding, route changes or a changed request/account owner cancels pending intent. Bind completion to the exact immutable review and active owner, and invoke approval at most once. Multiple-recipient and independent-batch approval retain their exact native scope and aggregate values. Keyboard and standard assistive-technology activation use the same bound approval and fresh native-authentication path.

Keep the selected text scale: the slide label may wrap and the control may grow rather than shrink or ellipsize its text. A cancelled slide returns to rest with reduced-motion support. At ordinary text the dock carries the one native external debit and its included fee above the X and slide. At large text, move that summary into the scrollable body and leave the approval control docked; never render the debit twice. Viewport exposure is not proof of reading; no last-recipient exposure gate is adopted.

Every review keeps the action dock outside the independently scrollable body at ordinary and large text. Full addresses, exact monetary values, pool effects, expiry height and any dependent schedule remain reachable without rounding or ellipsis. Reflow long amounts at the decimal boundary with complete accessibility values and a responsive type style that preserves the selected text scale. Signing authentication appears over the unchanged review; do not insert a separate Authenticate to sign page. Retain the exact frozen native scope and explain fresh key-access authentication without drawing OS credentials. Session time comes from the accepted native deadline contract; it is not a chain-height countdown and retry never extends the lease. Hiding a signed response is presentation-only: it retains the same native response and original deadline for redisplay and does not prove receipt, verification, durable checkpointing, broadcast or confirmation. A valid next request advances the retained state without a separate acknowledgement step; real background or expiry closes native ownership.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** Only external ownership may use **Receive address verified**. Give internal change and not-owned results distinct text and icons, the full canonical address, the fixed account/network/pool and a clear next action. Ownership does not verify Vizor or establish balances or confirmations. Hide private results before returning home; never add clipboard or share export to this flow.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to Vizor.

**QR and native handoffs.** QR surfaces identify their direction and payload role without implying network activity: **From your wallet app** identifies request scanning, while **To your wallet app** sits under account and response QR plates. Roomier scanning layouts put the direction label above the preview; compact large-text layouts put the camera first, followed by the label and guidance. Request scanning shows one continuous progress bar (received unique parts divided by source parts), explicitly estimated and capped below 100% until the native owner reports completion; never draw one segment per part. Animated QR plates carry one control bar of the plate's width directly below them, with the part count, **Pause**/**Play** and **Next** at 48-point targets and no per-part dots. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Request flow.** Home keeps **Scan request** and opens the camera directly, with no request-type choice or Start scan page. The scanner shows **From your wallet app**, **Scan the request shown in your wallet app**, native decoder progress (or explicitly estimated progress), an X and the donor’s quiet **Cancel scan** action. These share the same exact cleanup owner. This requires a real keyless bounded preflight and native kind inference. Stop capture and acknowledge the hidden camera before **Verifying request**. Native validation uses the process viewing context with no prompt; a Dart-only reordering must not invent admission. Fresh protected access starts only after approval. Review uses **Review payment** (or the verified shielding/migration title), the shared disclosures, X plus slide, and the OS prompt over that same review.

**Signed response.** Use **Show to your wallet app**, **Step 2 of 2**, the real QR and **Scan this response with your wallet app.** Preserve a white four-module quiet zone and square black modules in every theme. Follow the QR with a short verified Amount/To summary; complete immutable signed details remain reachable. Use one **My wallet scanned it** action that hides the QR and returns Home while retaining the same native response and original deadline for redisplay. Do not insert Signed locally, a receipt acknowledgement or a second completion page. This action does not prove receipt, original-signature verification, durable checkpointing, broadcast, mining or migration completion. A canonically valid next request advances the retained state without an extra acknowledgement step; real background or expiry closes native ownership. Keep the QR awake/bright only while its native display lease is visible, and restore prior OS display state on exit, background, cancellation and error.

## Basic screen contracts

| Surface | Hierarchy and state meaning |
| --- | --- |
| Home | The Vizor Vault lockup and one account context line (Account 0 · Zcash testnet), then the donor card: **Connect your wallet app** with **Connect** while the current connection introduction is pending, or **Sign a payment** with **Scan request** for an established vault. Preserve direct scan and receive verification access in both states and restored-wallet scan-now guidance. It never treats a restore month as the wallet birthday. At rest the horizon band may follow in the remaining space. Never imply radio, pairing, balance or chain success |
| Preparation/protection | Radio preparation is a user checklist. Distinguish disposable assessment, selected measured profile and the stored native profile; display the exact profile and require deliberate TEE selection rather than a silent weaker fallback |
| Create/restore | Explain the native word/backup handoff. Completion requires fresh matching stored inventory before entering Home; Flutter never draws recovery words or OS credentials |
| Account reveal | Entered from **Connect a wallet app**. Every reveal, including Show again, starts with the viewing-access warning and acknowledgement before fresh protected access. Use **your wallet app** in connection instructions. Put the actual account QR first, show its exact scope, and provide deliberate **Hide account QR**; export does not prove pairing. Native presentation metadata records whether this phone created or restored the vault and the local setup month. Created metadata may guide Vizor's birthday month. Restored metadata must direct the user to the original wallet date or an earlier date, never the restore month. Missing, corrupt or mismatched historical metadata uses conservative unknown guidance and never blocks custody, signing or recovery |
| Receive check | Stop and freeze capture before fresh native verification. External receive, internal change, not-owned and rejected input have distinct full-address results and next actions |
| Recovery words | One private-viewing task heading, clear exposure warning and acknowledgement, then native access. Keep the protected words, paging and concealment in native controls |
| Recovery guidance | Device failure and possible word exposure remain distinct. Connect and verify the fresh account/address before transferring to it; confirm the transfer before retiring old custody |
| Removal | Explain loss of this phone's signing access before native final intent. **Review removal on this phone** is the filled primary action while idle; **Keep wallet** is the secondary dismissal, and the close X has the same meaning. While removal is busy or unconfirmed, the X and the neutral outlined dock action read **Close**; **Check removal again** uses neutral styling. The idle primary opens the existing native final intent; it does not itself remove custody. Preserve exact drain and reconciliation while removal is pending; do not imply that closing reverses committed deletion |
| Settings | Use the donor’s Security grouping. Settings contains **Security**, **Account name**, **App information** (Account, selected Network, QR-only scope) and Privacy. Security contains the current recovery backup actions, destructive removal last, and native protection observations with **Inspect again**. Preserve current vault-state eligibility: no recovery-word action without a vault, and no promise to reveal words in a refused staged state. The local account name defaults to Account 0 and appears as Main (Account 0) on Home and Signing with. It is display-only, uses native vault-bound no-backup storage, and is never exported or used for identity, key derivation or approval. Do not show an unverified cached alias after a failed read, invent a backup-status claim or add unsupported maintenance/debug controls |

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
