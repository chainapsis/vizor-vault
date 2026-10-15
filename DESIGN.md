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

Haze is the project codename for the independent offline signer. People meet it as **Vizor Vault**: platform display names, the app title, the Welcome and Home lockups and every companion instruction use that name, and Haze never appears in the product UI. Code identifiers, the Dart package and this design system keep the Haze name. The current executable integration is Vizor; other companions are a product possibility, not a verified capability. Screens after pairing call the companion **your wallet app** and never assume which app it is, because the signer cannot verify who prepared a request. Vault never lists or picks wallet apps. Any wallet app that supports connecting Vizor Vault (a shared connection SDK is planned) connects the same way, so first-contact surfaces give one generic step: in your wallet app, choose to connect Vizor Vault, then scan this code. Repository, bundle, channel, native crate, fixture and protocol identities remain unchanged. The ronin-in-mist direction supersedes the earlier signet identity study for the application presentation.

The interface has two levels. Welcome is an authored ink scene with broad negative space and a clear invitation to create or restore. Everyday use is a restrained signing instrument: one task, exact numbers and addresses, explicit outcomes, and no balances, prices, activity feed or chain-status claims. The ronin silhouette keeps its traveling hat, robes, sash and sheathed sword. Its main masses and gaps remain clean with restrained dry brush only at extremities. Do not reuse the old Vizor Samurai character or add overt national decoration.

This system is based on the existing Flutter screens and state contracts. Its adoption is not evidence of physical custody, OS authentication, camera acquisition, online settlement, device support or release readiness.

## Typography

A real Flutter specimen compared Newsreader, Fraunces, Instrument Serif and inherited Young Serif with **Your own path.**, the action labels, exact amounts and addresses. Newsreader was selected as a design implementation choice: its open letterforms and quiet weight fit the accepted Welcome composition. Fraunces supplied more weight and personality; Instrument Serif was visibly narrower; Young Serif recalled the inherited Vizor language. This is a rendering-based decision, not a claim that generated image lettering identified an exact font.

- **Brand display:** locally bundled Newsreader72pt Regular, 56/1.08 on ordinary phone layouts. Only Welcome and occasional non-sensitive brand display use it. The exact headline is **Your own path.**; responsive line breaks are allowed and no subtitle is added.
- **Task headings:** Geist medium, 28/1.2; detail headings22/1.25; section titles18/1.3. Operational Home stays calm and does not repeat the Welcome headline or large scene.
- **Reading and controls:** Geist regular16/1.5 for instructions,14/1.5 for support; Geist medium14/1.3 for actions and13/1.45 for secondary labels. Amounts use Geist medium44/1.12 with tabular figures and a smaller currency unit. At large text they reflow without losing the exact body-size value.
- **Verified values:** Geist Mono13/1.6, LTR for addresses and identifiers. Full values wrap; never ellipsize a value the user must verify.
- **Status display:** Newsreader 40/1.08 for threshold status headlines only, such as **Signed locally**. Never use it for review, warning or error titles. It scales with text.
- **Lockup:** the ronin mark with **Vizor Vault**, Vizor in medium and Vault in regular body colour. It is a logo: a fixed size (header 21, Welcome 34) with the semantics label "Vizor Vault", so it does not follow text scaling.

Exact amounts keep all eight fractional digits. The trailing zeros that Vizor trims are drawn in the secondary role, which clears 4.5:1 on ground, surface and raised surfaces in both appearances, so both apps show the same significant digits. Semantics read the complete value. Addresses show their human-readable prefix and then four-character groups separated by a space, alternating heading and secondary roles; lines break only between groups and semantics read the unspaced value. Do not group hashes, digests or heights. Names that read as one unit, such as Account 0 and Zcash testnet, use non-breaking spaces.

All text except the lockup scales with the platform preference. No runtime font download. The shipped [Newsreader source](https://github.com/productiontype/Newsreader) is revision cfcb4f7af0e5; its SIL OFL is bundled with the asset. The other comparison candidates are not shipped.

## Color and surfaces

Use the semantic color roles above through the shared Flutter theme. Paper and stone establish appearance; mist surfaces separate groups without heavy cards. Primary action is ink on paper in light appearance and pale paper on stone in dark appearance. Crimson is the seal. It marks that this phone is signing or has signed, and nothing else: it fills **Hold to sign** while held and forms the **Signed locally** seal. Light appearance uses #A83861 and dark uses #D9718F (5.76:1 and 5.56:1 against their grounds); text on the seal uses the ground colour of the same appearance. Never use crimson for selection, links, decoration, or sent and confirmed states. Positive, warning and destructive colors reinforce a normal-text label and distinct icon.

Verify normal-text contrast at4.5:1 and large text/control edges at3:1 in the actual role pairs. Focus uses a clear heading-color ring outside the control rather than a barely visible tint. Disabled, pressed, focused and loading states must differ without moving the layout. Loading never implies authentication or successful signing.

Use flat grouped surfaces, thin tonal rules and quiet address wells. Routine UI has no blurred backdrop, floating-card stack, ornamental brush border or large illustration; Home's horizon band in Imagery is the single exception. QR plates remain pure white with square black modules and the established quiet zone in both appearances.

## Layout and dimensions

Use spacing4,8,12,16,24,32,48 and64. Phone content insets are24, reduced to20 at widths below360; every screen takes its inset from the single `HazeSpacing.pageInset` rule. Task content caps at640-680. Buttons have a minimum56 height; close/icon actions have at least48 targets with24 icons. Routine control radius is14, grouped surfaces16, and Welcome's primary action is a full-width pill. Heights are minimums; text may grow.

Every screen respects native safe areas. The operational shell has no persistent navigation bar; Settings and Security are focused pages entered from Home’s small settings control. Each focused task places its primary action in a bottom safe-area dock that reserves body space rather than covering content. Home retains Scan request within its central signing card; it is a task launcher, not a proceed-or-cancel decision page. Under the same constrained-viewport rule as consent screens, Home drops its decorative scan aperture so Scan request stays in the first viewport. Settings and Security remain navigation lists. At larger text, keep the primary control docked and move longer summaries into the scrollable body; the label may wrap and the control grows. A single consent checkbox belongs directly above its action in the same dock, with an 8-point gap; both remain visible together while explanations scroll. When the safe viewport has fewer than 380 logical points per unit of text scaling, remove repeated body headings and decorative heading icons from consent screens. Put the account task title in the app bar and keep at least three lines of the initial privacy warning visible above the dock. Use a concise explicit consent label with the full privacy explanation and private-place commitments retained in the scrollable body; do not reduce text scaling, type sizes or hit targets. Multi-step preparation checklists, profile choices and errors stay in content. Preserve the controller's existing enabling conditions. Keyboard overlap must not cover the focused field or its recovery/next action. No font shrinking, fixed-height text clipping or horizontal address scrolling.

Focused tasks align their title to the page inset and put the dismiss X at the trailing edge. Native recovery setup follows the same trailing close convention with a 44-point target on iOS, a 48-dp target on Android and a spoken cancellation label; its existing concealment and cleanup remain authoritative. Back-navigation pages retain a leading Back and a centered title with symmetric reserved space. Headers scale their toolbar with text size and wrap titles onto two lines instead of truncating the task. Request-type selection uses three vertical, full-row radio choices so every label remains readable at large text. Choosing a type retains the explicit frozen scan profile; it does not auto-detect a different payload format.

Scrollable text content retains the thin scrollbar and focus-safe32px bottom fade. Hide the fade at the end; it never handles pointer input. No More below strip. Disable the fade for active camera and account/response QR surfaces throughout scrolling; the thin scrollbar remains. Scan-critical imagery is never covered by a fade, badge, glow or distortion. Bound account and response QR plates by the available body width and height after reserving the action dock and native safe areas, so the complete square code and quiet zone fit within the visible viewport. Keep modules square and preserve their original quiet zone; layout evidence does not establish physical scan reliability.

## Welcome composition

Compose artwork, the Vizor Vault lockup (vector ronin mark and live wordmark), live headline and controls independently. The generated screen reference is not a UI asset. The logo/headline group sits in the upper reading area. The illustration retains its displaced landscape, water, mist, lower-right ronin and broad ink path. Paper and matching night artwork are locally bundled lossless WebP assets.

**Create a wallet** and **Restore a wallet** occupy a pinned bottom area within safe insets. They remain visible without scrolling even at 320×568 and 200% text; only the brand area scrolls when space is constrained. A short role statement identifies the offline QR signer beside the actions. At large text sizes, omit the decorative display headline instead of cropping it; preserve the role statement, product lockup and actions. Both choices enter the existing preparation/protection path and carry an explicit setup intent to the native create or restore action; neither skips protection admission. A changed intent must be deliberate. Keep only localized mist behind the controls, not a full-screen readability wash.

A real returned status notice remains an accessible status, not a marketing subtitle. Do not add promotional support copy, security slogans, fabricated backup state or a fake custom unlock keypad.

## Imagery

The Welcome scene is the only artwork. How much of it a screen shows depends on what is at stake there.

- Threshold screens (Welcome, and the moments after creation, restoration or removal) may show the full scene.
- Home at rest shows one horizon band: the distant mountain and mist cropped from the Welcome artwork (852×1846 source, crop x 0–550, y 940–1254 in both the paper and night assets), never cutting the ronin. It fills the space left after all Home content, runs edge to edge, is at most 22% of the viewport height, fades at top and bottom, and is excluded from semantics and pointer input. Omit it at 1.3× text and above, below 640 logical points of height, or when less than 96 points remain. It never adds scroll extent and never sits under a control.
- Reviews, QR codes, authentication, recovery words, address results and every other decision or private surface carry no imagery. There, identity comes only from the value rail and the crimson seal.

## Shared component and state language

- **Task page:** leading-aligned heading, short instruction, grouped content and one primary next action. Initial, loading, empty, error and recovery states keep the same reading order.
- **Facts/ledger:** exact amount and destination first; related fees, debit and verified change grouped once. Disclosure reduces repetition without hiding material facts.
- **Choice:** a whole-row or chip48 target with text, selected mark and visible focus. Protection choices use neutral mist surfaces and ink checkmarks rather than the default secondary accent. Protection remains based on the existing observed native profile and explicit platform contract.
- **Status:** one restrained mark at the leading edge, direct headline, one explanation and a concrete next action, all aligned to one edge. A returned status such as **Signing stopped** is read first, before the task heading. Distinguish cancelled, expired, rejected, cleanup-blocked and signed locally.
- **Unconfirmed signed handoff:** hiding or interrupting a signed response erases the QR and review immediately, then preserves only a public warning that the wallet app may already have received it. Show that warning on Home and before a new scan, including after repeated route closes. Positive **My wallet scanned it** acknowledgement completes the ordinary handoff; hiding is never labelled cancellation of the signature. The warning is process-scoped and contains no transaction data.
- **Request choice:** when several signing profiles are admitted, explain their payment effect and ask the user to match the requesting wallet's type. A build admitting only ordinary payments has no redundant mode selector. Once a response exists, the app-bar exit is **Hide signed response**, with a concealment icon; it does not imply cancellation of a payment.
- **Notice:** one shape for information, caution and verified results: a 2-point leading rule and an icon in the tone colour (info secondary, caution warning, verified positive), a title and one sentence. Tone is never the only cue.
- **Fact row:** label at the leading edge and value at the trailing edge; values stack under labels at large text or narrow width. Every review's value rows use it, so amounts share one trailing edge.
- **Navigation row:** icon, title, subtitle and chevron. At 1.5× text and above, drop the leading icon, align the chevron with the title's first line and keep the subtitle one step smaller in the secondary role.
- **Heading mark:** task pages show their icon in the bordered tile; status pages show a plain mark. Secondary actions on a task page sit in one **Other options** group of uniform rows, never as a mix of chips, centred buttons and outlined buttons.
- **Scope line:** the same chips and wording above a review and in its decision dock.
- **Private handoff:** native auth and native recovery words stay native. Flutter shows the reason and outcome, never OS credential collection or recovery words.
- **Input:** preserve the existing input contract. Native recovery entry and phrase viewing keep their no-IME, no-clipboard, no-state-restoration boundary; never introduce a Flutter text field for recovery words. Any ordinary non-secret text input uses labels, visible focus, stable validation feedback and safe keyboard scrolling.
- **Navigation:** enter Settings from Home's gear and Security from Settings. Back returns from Security to Settings, then Home. Preserve child state and Home's scroll position. Optional account/context controls expose only verified metadata.

Returning to an existing vault is a normal unlock task, not a device inspection. Cold launch and return from actual background automatically request platform authentication before Home. Android uses a separate, keyless system entry prompt; iOS explicitly evaluates device-owner authentication, then checks protected metadata with the same fresh context. Cancellation stays on a calm **Vault locked** screen with **Unlock vault** as the primary retry and a quiet **Trouble unlocking?** recovery-help link. Do not put direct removal on a healthy locked screen. Successful platform authentication leads to Home. Verified public metadata may be reused for foreground navigation, but actual backgrounding invalidates it. It never grants key access: every protected operation keeps its own native authentication. A new PIN, biometric bypass or persistent unlocked credential is outside this design. Missing, inconsistent or corrupt custody retains its separate recovery-safe fault screen.

## Motion

Routine motion uses short, purposeful opacity/position feedback. Starting values are140ms for feedback,200ms for disclosure and220ms for safe non-private route changes, with small travel and deceleration. Tune against actual content; repeated input retargets from the current value. Do not retain an outgoing private screen in an AnimatedSwitcher, delay concealment/cleanup or animate QR modules, numbers and addresses.

The exceptional paper reveal occurs once after creation/restoration reports completion AND a fresh inventory confirms locked storage with the exact expected profile. A native completed reply alone cannot start it. Existing-vault bootstrap, limited preview, failed/pending/mismatched inventory, ordinary navigation and signing never trigger it.

Use the historical asymmetric three-patch paper reveal as a visual reference only. The Home underneath stays stationary; a bounded paper layer is erased by offset radial gradients. A starting760ms duration is provisional until runtime review and FrameTiming measurement. Interruption, background, route change or user skip reveals the current valid target immediately and releases input. Reduced motion/accessibility navigation uses an immediate or brief opacity-only equivalent with no mandatory wait. Focus and semantics must not reach an invisible action beneath the paper. Completion re-enables traversal without forcing focus onto an action. The bounded gradient layer requires runtime frame-time measurement before smoothness claims. No old Samurai artwork is reused.

## Screen and validation scope

Apply this system to Welcome; storage/preparation/protection; create and restore handoffs; locked Home and OS unlock context; account sharing; request/address scans; ordinary, multiple-recipient and independent-batch reviews; signing/auth/response/result states; settings/security; phrase/recovery/removal and cleanup-blocked states. Linked TEX remains a separate unfinished profile and must not be enabled by the redesign.

Capture real production widgets in light/dark,320×568 and390×844, larger text, focused/keyboard states, reduced motion and interruption/reversal. Preserve held-approval timing, immutable review, original120-second lifetime, native privacy and exact hidden ACK/drain. Finish with source-bound simulator screenshots and representative FrameTiming observations. A static image, host test or build is not a smooth-device, physical-camera, hardware-custody or complete-MVP claim.

## Signing, QR, and recovery contracts

**Payment review.** Show a vertical value flow from **From Account 0** and the exact **Selected input** to the recipient outputs, **Network fee**, and **Change retained**. The selected input is the sum of this transaction’s validated inputs, never a claimed account balance. Full recipient addresses remain readable in place; recipient amount, address and memo belong to the same node. A multiple-recipient transaction starts with its first recipient expanded and the other exact recipient amounts visible in expandable rows. Memo text and all 512 bytes remain inspectable per recipient. Complete values wrap without selection or clipboard actions. Recipient amounts honor the ambient text scale; the currency may move to its own line. At very large supported values, reflow only at the decimal boundary while keeping every integer and fractional digit and the complete accessibility value; never round, shrink to fit or ellipsize an amount. Use quiet atomic scope labels so a narrow viewport moves whole facts to the next row instead of splitting a concatenated transaction/count sentence.

**Scrollable content.** Use a subtle 32px bottom fade inside the content viewport and a thin scrollbar. The fade ignores pointer events, disappears at the content end, and yields to focused controls and their full choice labels. Keep navigation and decision areas outside it. Do not add reading-position text or a section-progress strip. At large text, long summaries remain in the scrollable body while the primary action stays in its bottom safe-area dock. A scroll indication never records comprehension or changes signing authority.

**Address results.** Keep Hide and return home in a separate safe-area decision dock at every text size, so the content fade cannot wash out the action. The body retains its independent scrollbar and focus-safe fade; neither may cover the dock. This is a privacy dismissal, not approval of an address or peer. Always show the full address as read-only text, without selection or clipboard actions.

**Pool roles.** Put **Input pool**, **Recipient output**, and **Change output** beside the corresponding flow node. The current native profile validates one shielded Ironwood pool on testnet; the three labels project that same validated field onto each role. They do not imply separate pool metadata or mixed-pool support. Never infer a pool from an address prefix, account-wide guess or prototype example. Keep complete addresses and the exact retained-change amount available, including explicit zero change.

**Batch review.** State whether the items are independent or linked. Show the exact batch scope before approval and make every constituent transaction reachable for full review. For independent batches, show **Total leaving Account 0** including all fees, then **Recipients receive** and **Network fees**, followed by ordered, individually inspectable value flows. Never combine distinct transaction inputs into one fictional batch input. For TEX, use the dependency rail and step language; payment steps, QR rounds, and camera frames are distinct concepts.

**Approval actions.** Give each screen one filled primary action. Use quiet buttons or rows for secondary navigation, discard, and supporting detail. Approval applies to the immutable review already shown; the following OS authentication surface controls key access and does not approve transaction content.

For every unsigned supported review, use the top **X** as the cancellation action and a full-width **Hold to sign** control. Require 1200ms of continuous primary-pointer or Space/Enter input; show crimson seal progress, with the label redrawn in the on-seal colour over the filled part, and **Release to cancel** while held. Release, leaving the control, interrupted input, lost focus, backgrounding, route changes or a changed request/account owner cancels pending intent. Bind completion to the exact immutable review and active owner, and invoke approval at most once. Multiple-recipient and independent-batch approval retain the full scope and exact native aggregate values; independent batches also bind their batch digest and each item digest. Standard assistive-technology activation is an intentional equivalent through the same bound approval and native-authentication path, without a separate confirmation surface.

The hold control reserves space for its longest label before interaction. Its minimum height is 56px, with 16px horizontal label padding; it grows with text and wraps without moving during a hold. At the decision target, retain the exact total leaving the account and distinguish one transaction with multiple recipients from independent transactions. The independent-batch hero uses **Total leaving Account 0** including fees. Each flow distinguishes the recipient amount from its fee and retained change; **Total leaving Account 0** always includes the fee.

Every review uses a compact decision area at ordinary text. At large text, retain the exact total leaving Account 0, included network fee and complete expanded scope in the scrollable body, with the hold control alone in the bottom safe-area dock. Scrolling never moves that control or records comprehension. The ordinary decision avoids repeating the single-transaction scope. The dedicated **Authenticate to sign** waiting view retains the immutable scope and exact values, including **Single payment · 1 transaction** for an ordinary payment. It explains the real system prompt without drawing OS credentials or implying authentication has completed. At normal text, the compact bottom decision area reserves its own space. At large text, the values remain inspectable in the scrollable body and the primary action remains at the bottom. Signing responses use a compact acknowledgment-only dock at large text, with Discard response in the body and the existing trailing close action preserved. Neither layout changes the approved snapshot or original native deadline.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** Only external ownership may use **Receive address verified**. Give internal change and not-owned results distinct text and icons, the full canonical address, the fixed account/network/pool and a clear next action. Ownership does not verify the wallet app or establish balances or confirmations. Hide private results before returning home; never add clipboard or share export to this flow.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to the wallet app.

**QR and native handoffs.** QR surfaces identify their direction and payload role without implying network activity: **From your wallet app** identifies request scanning, while **To your wallet app** sits under account and response QR plates. Roomier scanning layouts put the direction label above the preview; compact large-text layouts put the camera first, followed by the label and guidance. Request scanning shows one continuous progress bar (received unique parts divided by source parts), capped at 95% until the native owner reports completion; never draw one segment per part. Animated QR plates carry one control bar of the plate's width directly below them, with the part count, **Pause**/**Play** and **Next** at 48-point targets and no per-part dots. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Signed response.** Put the real QR first, with a white four-module quiet zone and square black modules in every theme. Preserve its scan geometry instead of reproducing the prototype placeholder. Follow it with compact transaction/account/network context and scan guidance; full immutable signed payment details remain expandable. Put **To your wallet app** under the QR plate. Use **My wallet scanned it** as the single filled handoff acknowledgement and a quiet **Discard response** action. Share this hierarchy across ordinary, multiple-recipient and independent-batch responses. Keep completion reachable in the first normal-text viewport. At large text, keep **My wallet scanned it** in the bottom safe-area dock and **Discard response** in the scrollable body, preserving the trailing close action. Clear the QR and finish exact native cleanup before showing **Signed locally** and **Back to home**. **Signed locally** shows the crimson seal (the ronin mark knocked out of a rounded square, stamped once and static under reduced motion) above the status headline, both on the leading edge. It means this phone signed, never sent or confirmed. The acknowledgement cannot prove that the wallet app received, submitted or confirmed a payment, and hiding the QR cannot revoke an already copied response.

## Basic screen contracts

| Surface | Hierarchy and state meaning |
| --- | --- |
| Home | The Vizor Vault lockup and one account context line (Account 0 · Zcash testnet), then a grouped **Sign a payment** task with a 56px scan aperture, supporting **Scan a payment request from your wallet app.**, and primary **Scan request**. Account 0 and Testnet provide quiet context; omit the technical pool and repeated custody slogans. Account reveal and receive verification are secondary. At rest the horizon band may follow in the remaining space. Never imply radio, pairing, balance or chain success |
| Preparation/protection | Explain the offline signer and online wallet roles before key creation. Completing the radio/private-space checklist starts one device-protection check and shows progress on its destination. Do not ask for a second inspection or offer a vault-less preview as production navigation. An unsupported phone can retry the check or go Back. Distinguish disposable assessment, selected measured profile and the stored native profile; explain StrongBox versus TEE and require deliberate TEE selection rather than a silent weaker fallback. The single iOS Keychain method is a fact, not a redundant choice |
| Create/restore | Explain the native word/backup handoff. Completion requires fresh matching stored inventory before entering Home; Flutter never draws recovery words or OS credentials |
| Account reveal | Entered from **Connect a wallet app**. Warning and acknowledgement precede fresh protected access; the consent says the wallet app that scans the code gets viewing access and gives that one generic connection step. Put the actual account QR first, show its exact scope, and provide deliberate Hide; export does not prove pairing |
| Receive check | Stop and freeze capture before fresh native verification. External receive, internal change, not-owned and rejected input have distinct full-address results and next actions |
| Recovery words | One private-viewing task heading, clear exposure warning and acknowledgement, then native access. Keep the protected words, paging and concealment in native controls |
| Recovery guidance | Device failure and possible word exposure remain distinct. Connect and verify the fresh account/address before transferring to it; confirm the transfer before retiring old custody |
| Removal | Explain loss of this phone's signing access before native final intent. Before an attempt, **Keep wallet** stays reachable alongside the native-review action. During a pending or unconfirmed attempt, remove ordinary close/keep controls and show **Checking removal status** or **Check removal again**. Native confirmation retains its cancellation authority before commitment; Flutter never implies that leaving reverses confirmed deletion. Preserve exact drain/reconciliation and verified-empty success |
| Security/settings | Show actual stored protection and its limits, recovery actions and observable inventory. Pair **View recovery words** with **Compare with your paper backup** without inventing a backup-status claim. Keep **Protection details** collapsed. A disposable capability check is separate from the vault's stored profile and never upgrades it. Explain the user's responsibility to keep system radios off; the app cannot verify them. QA labels such as physical validation pending and blanket test-account instructions belong in acceptance records, not ordinary navigation. Real network restrictions and unsupported protection remain explicit; no unsupported maintenance or debug controls |

Native privacy, one-use authorization, the original 120-second lifetime and exact concealed-frame acknowledgement/drain remain authoritative on every screen. A visual comparison records theme, viewport, text scale, fixture and source revision separately; widget captures do not replace actual simulator or physical acceptance.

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
