---
version: alpha
name: Vault
description: A quiet QR-only offline signing wallet in the Vizor ink style.
colors:
  light-ground: "#F7F7F7"
  light-surface: "#FFFFFF"
  light-heading: "#141818"
  light-body: "#4D5252"
  light-secondary: "#626767"
  light-border: "#EBEBEB"
  light-primary: "#2E3232"
  light-on-primary: "#F7F7F7"
  dark-ground: "#1B1F1F"
  dark-surface: "#232828"
  dark-heading: "#FFFFFF"
  dark-body: "#C2C3C3"
  dark-secondary: "#A3A4A4"
  dark-border: "#2D3232"
  dark-primary: "#F7F7F7"
  dark-on-primary: "#1B1F1F"
  insignificant-zero: "#858686"
  accent: "#A83861"
  dark-seal: "#D9718F"
  light-positive: "#226C52"
  dark-positive: "#7EC5A0"
  light-positive-text: "#007F49"
  dark-positive-text: "#7EC5A0"
  light-warning: "#825B29"
  dark-warning: "#D7B481"
  light-destructive: "#963E49"
  dark-destructive: "#ED9FA7"
  light-plum-foreground: "#772E89"
  dark-plum-foreground: "#C48AD4"
typography:
  brand-display: Young Serif
  task-display: Young Serif
  operational-ui: Geist
  verified-values: Geist Mono
---

# Vault design system

## Product and evidence

Use layout instead of redundant subtitles, descriptions, chips, or repeated labels; preserve required security warnings, each error's cause and next action, and exact approval amounts.

Vault is the internal name for the independent offline signer. People meet it as **Vizor Vault**: platform display names, the app title, the Welcome and Home lockups and every companion instruction use that name. The Dart package and native crates use the vault namespace. Shared Vault-prefixed design components and the Vault design-system name use the same internal namespace; they are not product labels. Product instructions call the companion **your wallet app**. Vizor remains the verified executable integration; generic wording does not establish support for another app. Vault never lists or picks wallet apps. Connection surfaces give one concrete step: in the wallet app, choose to connect Vizor Vault, then scan this code. Keep the bundle, channel and custody namespace aligned with the app ID. Preserve the QR protocol and frozen fixture identities. The approved Vizor ink direction replaces the earlier ronin Welcome and horizon artwork; the user-approved seal app icon and final Welcome illustration supersede the earlier studies; Home uses the SVG-authored dial.

The interface has two levels. Figma-migrated Welcome is a full-screen #0F0F0F invitation to create or restore, using the supplied Vizor logo and text instead of the former knight illustration. Everyday use is a restrained signing instrument: one task, exact numbers and addresses, explicit outcomes, and no balances, prices, activity feed or chain-status claims. Home places one SVG-authored safe dial inside its dark instrument card, with the two existing wallet actions below. The seal application icon retains its separately approved artwork.

This system is based on the existing Flutter screens and state contracts. Its adoption is not evidence of physical custody, OS authentication, camera acquisition, online settlement, device support or release readiness.

## Typography

The 24 backup words are the **Seed Phrase**. Each item is a **word**.

**Reading size.** Reading text and control labels are at least 16. Word numbers, badges and supporting identifiers retain their dedicated roles.

Typography follows the approved Vizor visual language: locally bundled Young Serif for serif roles throughout the app, including the Welcome headline, task headings, headline amounts and status titles, with Geist and Geist Mono retained for reading and verified values. Welcome uses its approved two-line identity and subtitle over the full-screen draft illustration. These visual rules leave custody and authentication unchanged.

Young Serif is the Google Fonts `ofl/youngserif/YoungSerif-Regular.ttf` build at commit `447b80922b0da6c69353c337337590dd8e24217a`, pinned with its SHA-256 and OFL in `app/assets/fonts/YoungSerif-source.md`. Flutter and both native platforms load the same bundled bytes; board parity renders must use this file rather than a remote CSS font or a different upstream build.

- **Brand display:** Figma-migrated Welcome uses the supplied Vizor logo and Geist Medium20 Vault lockup on #0F0F0F, followed by **Vault in your hands** in bundled Young Serif Regular56/1.02 with -1.68 tracking. Its New Vault and Import Vault actions use Geist Medium16 and preserve the existing create/restore destinations. The Seed Phrase and Confirm backup screens use the shared title bar and the native recovery styles below. The native recovery bar wraps its title in both appearances and grows for large text.
- **Screen title bars:** Geist SemiBold 18/26, letter spacing -0.24, centered on the screen ground in a minimum74-point bar. The existing title and action meanings are unchanged. Back uses the exported24-point chevron in a44×50 slot12points from the leading edge; X task-close actions keep their position and labels. Titles wrap between symmetric control clearances. The bar grows to fit larger text. Content headings retain Young Serif regular and section/supporting headings retain Geist. Home uses the approved vector dial while retaining the compact account header; it does not add balances, activity or a Welcome headline.
- **Reading and controls:** Geist regular 16/24 for instructions and 16/22 for support, with medium 16 action labels. Headline amounts use Young Serif regular 32/38. Supporting monetary values use Geist Mono 14; all monetary rendering preserves exact integer-zatoshi facts and tabular figures where supported.
- **Verified values:** Geist Mono, LTR for addresses and identifiers; primary full addresses use 15/24 and supporting identifiers retain 13/1.6. Full values wrap; never ellipsize a value the user must verify.
- **Status display:** Young Serif regular 28/32 with lining figures for status, warning and error titles, with a separate status mark and cause. It scales with text; a title never supplies evidence of a completed native operation.
- **Lockup:** existing wordmarks outside Welcome retain Geist and the semantics label "Vizor Vault"; fixed logo sizes do not follow text scaling. Welcome instead uses its live Young Serif44/48 title, without inventing a new icon or ronin mark. Reading text follows the platform scale.

Review headlines trim only insignificant fractional zeros from integer zatoshis, with **You send** above the serif amount and ZEC on its baseline. Preserve the selected text scale and complete numeric value when wrapping; never round or clip digits. Supporting amounts use the same exact trim rule: omit only insignificant fractional zeros, without rounding or changing integer zatoshis. Never round a tiny amount. Semantics expose the complete canonical value without padding. Addresses show only a known human-readable address prefix separately, then four-character groups in alternating primary and secondary tones; transparent Base58 prefixes remain in the first group. Lines break between groups and semantics read the unspaced value. Hashes, digests and heights remain complete. Names that read as one unit, such as Account 0 and Zcash testnet, keep their identity readable at large text. The review's **From** alias wraps to keep its full local name visible. Batch details omit the redundant account footer. This exception never applies to an address or amount.

All shared Young Serif title, status and amount roles use lining figures, including the Welcome title, so the digit 0 remains distinct from a lowercase o. Exact values and other font features stay unchanged.

All text except the lockup scales with the platform preference. Young Serif, Geist and Geist Mono are locally bundled with their licenses; no runtime font download. The global serif choice does not approve a new application icon. Artwork and Welcome-specific type follow the composition below.

## Color and surfaces

**Colour carries meaning.** Colour is kept for what it means (positive, caution, destructive, shielded) and removed from everything else, so the one coloured thing on a screen is the thing to notice.

**Readable text passes 4.5:1 in the pair it is drawn in.** Check each text colour against the ground it actually sits on, in both appearances, not against the page ground in general. A token tuned for the page is not reused on the dark card, and the reverse. Three draft colours fail on the light ground and are not used for text there:

| Draft colour | On #F7F7F7 | Use instead for text |
| --- | --- | --- |
| Positive green #00A460 | 3.0:1 | the darker positive #007F49 through the `positiveText` role on light ground |
| Muted grey #858686 | 3.4:1 | the secondary text role; muted is for disabled or decorative text only |
| Attention orange #FD7E35 (the draft's airplane On) | 2.4:1 | the existing caution role, with its icon; orange may stay as a fill behind a white glyph |

Colours reach feature code through roles. No hex value is written in a screen. `positiveText` uses #007F49 in light and #7EC5A0 in dark for reading text on themed ground/card surfaces. Existing `positiveMark` colours remain separate; neither role is an automatic choice for the permanently dark Home card. Explicit approved contrast exceptions remain recorded with their affected composition below.

Entered marks use crimson and empty marks use the control-outline role. They indicate input progress only.

**Cards.** On migrated screens a card is a ground fill with the subtle surface shadow and no stroke. Borders mark structure (a hairline, the selected choice, an input), never elevation.

Use the semantic color roles above through the shared Flutter theme. Light appearance uses a neutral #F7F7F7 ground and white cards; dark appearance uses #1B1F1F and #232828. Primary buttons and signing sliders use the same neutral primary/on-primary pair, rather than a crimson progress fill. A small approved recipient accent never implies payment submission or confirmation. Positive, warning and destructive colors reinforce a normal-text label and distinct icon. Public-recipient warnings remain amber cards in the primary review, not collapsed details. The approved control outline remains #858686; monetary rows do not add grey trailing-zero padding.

Verify normal-text contrast at4.5:1 and large text/control edges at3:1 in the actual role pairs. Focus uses a clear heading-color ring outside the control rather than a barely visible tint. Disabled, pressed, focused and loading states must differ without moving the layout. Loading never implies authentication or successful signing.

Use the Vault-owned filled icons on a 24-unit grid, preserving the approved source silhouettes, cutouts and rounded linear strokes. The approved SVGs retain their original stroke-width exceptions. Generate one filled path for Flutter CustomPaint, iOS template vector assets and Android VectorDrawables; do not add a runtime icon package. Existing call sites keep their dimensions, state colors, accessible labels and decorative status. New glyphs appear only at an approved design location. Interactive checkboxes, numbered dice faces and progress indicators retain their existing control geometry when the icon set has no matching glyph. Source artwork and regeneration instructions live in [design/icons](design/icons/README.md).

Input placeholders use the secondary text role on both platforms. The word-input placeholder uses Geist Regular 16 at the selected text scale, independently of the serif word font. Control outlines use **#858686 in both themes**, through `lightControlOutline` and `darkControlOutline`. Enabled outlined buttons and off-switch track outlines/thumbs keep their existing token path and the3:1 edge-contrast requirement against the selected ground. Decorative dividers keep their separate low-contrast role. Migrated Welcome uses the approved 2-point white primary border and 12%-opacity Import Vault fill; other control outlines are unchanged.

Plum foreground text and marks use **#772E89 in light** and **#C48AD4 in dark**, through the shared `plumForeground` role. Apply it to destructive Settings/Recovery row labels, remaining-request cancellation text and the removal mark. General error/warning roles stay separate. **Slide to remove keeps #772E89 fill in both themes.**

Use flat grouped surfaces, thin tonal rules and quiet address wells. Routine task UI has no ornamental backdrop. Welcome uses the dark logo/headline composition below. Home has a dark instrument card with its dial. Event notices use one-time floating sheets; unavailable access replaces the dial inside the card. QR plates remain pure white with square black modules and at least four modules of quiet zone in both appearances. The account QR uses a313-point white plate with24-point corners and273-point modules centered within20-point padding at normal width. Those margins include the quiet zone; do not add a second four-module inset. Smaller matrices retain four complete modules even if that requires a wider total margin. Response QR uses the same 300-point white plate, 244-point matrix area and 28-point total quiet-zone margin, with the existing four-module minimum for small matrices. QR and its controls share one white card. Multipart controls have 44-point icon targets in a minimum 56-point row: Pause/Play, Part n of m with position, and Next. Only paused Play is dark with white ink. Up to eight parts use dots with an 18-point current pill; larger counts use a 120-point position bar. Single-frame responses omit controls and part text. A grey clock/countdown line sits below the card; the final 30 seconds use caution tint. Sent/To summaries and transaction-details disclosures are absent from the response page. Account QR framing and frame-owner behavior are unchanged.

Settings offers **Theme: System / Light / Dark**, with System as the default.
The non-secret choice applies across accounts and networks after native storage
acknowledges it. Native private surfaces and the opaque privacy cover inherit
the selected app colors without recreating a private operation. OS credential
prompts and keyboards remain OS-owned surfaces.

### Settings cards and rows

Settings follows the approved FG-11 pattern, based on the Vizor Wallet mobile
Settings frame `4494:65997` in Figma file `HJxo289BJD7R6tz0OoGSQu`. Its existing
row order, actions, enablement and semantic identifiers remain unchanged.
Account, Appearance, Protection, Wallets, Experimental and About each occupy one
card, with destructive removal last in its own unheaded card. Every status
sentence and retry action stays inside its corresponding card. Network failure
Details for support remains a secondary action without a leading icon.

Cards use the themed ground surface, the existing subtle draft-surface shadow,
no stroke, 24-point corners, and padding of 18 top, 20 sides and 8 bottom.
There are 16 points between cards and at the screen sides. The section heading
is Geist Medium 15/20 in secondary ink and remains a screen-reader heading.
Rows have a minimum height of 52, growing for text; leading glyphs are 20 with a
12-point gap. Labels and values are Geist Medium 16/22 in primary ink. Values
stack left below the label whenever their measured text cannot fit beside it;
no value is truncated. Decorative 20-point chevrons use muted icon ink. A row
without a trailing control or chevron reserves no trailing slot. Remove this
wallet retains the existing destructive plum foreground for its icon and label.

Switch descriptions use secondary ink at the migrated reading size of 16/22.
At ordinary text the switch target aligns with the top of its label. Above
150% text the existing full-width-label pattern places the switch below the
text at the trailing edge, avoiding mid-word labels in a narrow card. The whole
row remains one semantic toggle; switch target dimensions, value semantics and
native write/read rules do not change.

The exact wallet SVG exports are compiled through the Dart-only glyph pipeline,
using a `settings` glyph prefix to preserve the existing shared native artwork:
Name → scroll; Profile image → user; Network → globe; Theme → theme;
Protection details → shield_keyhole; Change passcode → lock; Lock wallet →
log_out; Close QR screens automatically → time; View recovery words → key;
Open/Close passphrase wallet → incognito; Add another wallet → add_new;
One-time address verification → eye_closed; Version → vizor; Supported network
upgrade → sync; Remove this wallet → trash; Check setting again → renew.
The trailing export is chevron_forward. All leading glyphs are decorative and
excluded from semantics. Export viewBoxes are normalized with proportional
centering, without editing their source silhouettes or changing native assets.

The Vault QR Code wallet-start fallback line uses the same 16/22 reading size.
Its existing month/height/unknown and hidden/Testnet visibility rules remain.

## Layout and dimensions

**Minimum heights, not fixed heights.** A row, label or button that holds text takes a minimum height, never a fixed one, so larger text grows the control instead of clipping.

**Fixed-layout screens fit the reference phone.** A screen whose content is meant to be seen at once (a QR with its instruction and action, the readiness result, Home without a notice) fits 393×852 without scrolling at ordinary text. Check that fit before growing anything on such a screen.

**One footer gap.** Bottom actions sit one shared distance above the bottom safe-area inset on every screen. The distance is a token, not a per-screen number. A disabled bottom button stays solid, so content never shows through a button that floats over it.

Use spacing4,8,12,16,24,32,48 and64. The reconstructed Vizor task pages use16-point horizontal insets, matching shared `VaultSpacing.pageInset` consumption. Unrelated unreconstructed page defaults are not retrospectively redefined by that rule. Task content caps at640-680. Primary command buttons on screens migrated to the approved Figma draft are50 high at ordinary text, growing for scaled text; this scoped value does not change native recovery or unmigrated screens. On unmigrated screens primary command buttons are56 high at ordinary text and pill-shaped; secondary and Close request buttons retain50-point height; signing sliders are56 high with a fixed28-point radius, including their fill and clip geometry. At large text, controls may grow and slider labels wrap to at most two lines without losing the exact approval amount; do not compute slider corners from half the enlarged height. Screen-header close controls are plain, transparent upper-right X actions with44×44 targets (no white circle); floating-sheet close controls retain their grey Vizor circle. Review and scan use the existing accessible names **Cancel request** or **Cancel scan**. Other icon controls retain their existing48-point targets, including the title-bar Back target inside its leading slot. Cards, inputs, selection rows and read-only address, memo and context surfaces use16-point radii; floating sheets use32-point radii on all four corners; camera and outer QR cards use24. The migrated scan uses the linear progress surface specified below. Proportional illustration paths, circular avatar/knob geometry and square QR modules retain their own geometry. OS credential prompts and keyboards are outside app styling. Full-window privacy covers remain opaque edge-to-edge rectangles: never round their corners.

Floating sheets share the mobile Vizor modal:16-point side margins and a 16-point outer gap from the screen bottom, with the home indicator contained in that gap; when the keyboard is visible, add only its view inset; a card surface with32-point corners, the approved three-layer shadow, and a#14181850% scrim. No drag handle is shown. The floating sheet sizes to its content, capped at screen height minus the original Navigator viewport top safe inset and 72 points (a 47-point top inset gives a 119-point minimum top position), and remains constrained by the available keyboard-safe area. Content insets are32top,24bottom and20sides. The Geist18/26Semibold title reserves40points for the32-point X (20-point glyph), pinned15.5points from the top and20from the right. The X remains fixed while the title and content can scroll together, including when large text and a keyboard leave too little room for a fixed title. A16-point gap precedes the scrolling body; detail groups stay flat without nested cards. Actions sit24points after the content, with56-point primary buttons. The local account-name field uses the approved12-point filled input with a visible focus border; the accessible field name remains available when its visual label sits above it. Name and profile-image editors use the top X for Cancel and keep Save and its pending-dismissal fence; the avatar grid has no duplicate preview. Sheet entry is200ms and exit160ms; reduced motion disables that animation. Dismissal does not grant approval: closing the remaining-request prompt keeps signing, and only its explicit cancel action cancels the remaining requests.

Every screen respects native safe areas. Settings is one screen entered from Home's gear; Welcome has no Settings entry or hidden alternative. Settings includes the Testnet switch for the same wallet. The switch is disabled until a wallet is ready; setup initializes Mainnet only. First Testnet entry uses one device-credential prompt, cached switches use none. Every cold process starts Mainnet. Settings groups follow Account, Appearance, Protection, Wallets, Experimental and About, with destructive removal last. The titled card pattern and row roles are specified above. Edit the account name in the shared bottom sheet. The normal Settings profile row shows its image and chevron without a visible avatar name; keep the acknowledged selection accessible and retain actual failure text. Name and profile-image choices are drafts until Save; Cancel or Back keeps the committed value. The name field uses Account 0 as its placeholder; clearing the draft and saving restores the default without a separate reset button. A committed custom alias appears alone; Account 0 is the fallback when no alias exists. The fifteen bundled profile images share the base wallet across networks; a passphrase wallet uses the default image with selection unavailable. Home and Settings show the acknowledged image, and QR payloads contain no profile metadata. Address checking, account disclosure and removal use the same display name as Home and signing review, using Account 0 for a passphrase wallet without borrowing the base-wallet alias. Recovery-word consent uses its centered warning composition; existing native word ownership and disclosure rules remain unchanged. Migrated Welcome follows the dark Figma lockup/headline composition, retaining status messages above its actions without covering them. Account QR Details uses the common card row with its existing content. Migrated Home shows the actual avatar/name and Settings action in the dark card, its SVG-authored dial as the only **Scan Request** target, two action tiles and the selected network line. Home events use the shared one-time floating sheet with their existing priority, strings and actions; no notice section remains between the card and tiles. Access unavailable replaces the dial inside the card. No empty-state or signing-history claim is added. The first-run overlay waits until all pending attention sheets have been acknowledged. A dock reserves body space instead of covering it. Sensitive decisions use one X and a slide, without a consent checkbox. Keep the current controller admission conditions. Screen-lock approval retains the frozen review and replaces the slider with Confirm with your screen lock and the operation-specific approving line; no new credential page is introduced. Preserve the normal-text control footprint. At large text, keep the dock anchored and allow only the height needed for the complete system-scaled pending label, without shrinking or clipping it. At large text, the body may scroll while the action remains reachable. Never shrink body/control text or verified values, clip values or cover native input with the keyboard. Display headings follow the explicit whole-word fitting exception below.

Protection details is one floating sheet, with no nested device-protection step.
It shows the current capability report, dedicated-phone and OS-update advice,
and the observed Android connection values when available; iOS keeps its
manual Control Center advice. Open connection settings uses the existing
system-settings action, and Check protection again refreshes both capability
and connection observations in the same sheet. X and system Back dismiss it;
shared sheet motion and scrolling are unchanged. The Settings row and both text
actions have stable identifiers, and Close retains the shared close identifier.
Verified facts retain their complete values; neither the profile nor radio
observations imply physical validation. This sheet adds no protected read,
authentication step or repeated passphrase-wallet notice.

When Home access is unavailable, keep the account-row slot and Settings cog inside the dark card, without borrowing an unverified wallet name or avatar. In place of the dial, show the existing Check this wallet title, cause and Check wallet action. The cause can scroll above the fixed action at large text. Keep the tiles disabled. The controller still determines access readiness; an ordinary cancelled removal must restore the verified normal state without another button press.

A selected passphrase wallet is Account 0 with a separate Passphrase wallet badge, never a renamed account or the base-wallet alias. Show that badge in Home, Review/Signing/Voting From lines and the Settings Account group. Use a 24-point minimum-height card badge, a 1-point #EBEBEB ring, a 13-point key and 12/500 ink text; dark uses #232828/#2D3232/#F7F7F7. Keep the badge caption on one line at the selected text scale; when space is insufficient, move the entire badge to the next line. Keep the existing default avatar. Returning to the base wallet restores its acknowledged alias and removes the badge. Preserve already verified paint during context transitions and keep existing opened/closed notices unchanged.

Focused task headers use the shared centered Geist title bar. Unsigned review and request scanning place their single X in the upper-right header; the lower decision area contains only the full-width slide, with no duplicate X or Cancel button. The approved wrong-network screen is an explicit exception: its centered status and selected-network card keep **Open Vault settings** and **Close request** actions. This visual change never removes an existing required refusal remedy. Account-QR reveal, recovery-word reveal and wallet removal retain their existing deliberate admission, cancellation and native confirmation contracts. Native recovery entry keeps its transparent trailing44-point close target on both platforms, concealment and cleanup. Other pages keep their existing Back/navigation actions. Title bars wrap within their reserved width and grow with text while keeping complete semantics; large-text content scrolls without covering the action dock. Native preflight infers supported requests; no manual type picker is added.

No scroll indicator is displayed anywhere, including platform-injected indicators, sheets and native private screens. Overflow uses edge fades only:32points above the dock when content follows,24points below the header once scrolled. Sheet fades use the card color with20points at the top and28at the bottom. Fades ignore pointer input and accessibility, disappear at their edge or without overflow, and add no more-content button or arrow. Native restore, recovery words, create, dice, passphrase and retirement use the same cue while preserving their fixed controls and concealment boundaries. Existing scan/QR fade exclusions and all scroll/input behavior remain unchanged. The shared QR plate fits inside the available body after reserving the dock and safe areas. **Scan Request** has a centered rounded camera card, then the short progress bar, **Receiving request · N%** and one guidance line. Initial scanning uses an empty progress bar; verification keeps a full bar and visible activity indicator without changing native completion authority. The camera/progress group stays below the task header, not a progress strip at the top. QR modules and the original quiet zone remain square and unchanged. While preparing, reserve the same **Preparing QR…** plate without layout shift. Multipart controls use one **Part n of m** playback pill below the QR. Layout evidence does not establish optical reliability.

## Welcome composition

Welcome has full-bleed #0F0F0F ground with the supplied Vizor logo and the catalogue's Vault lockup word in Geist Medium20. The approved headline **Vault in your hands** is Young Serif Regular56/1.02 with -1.68 tracking, centered in 313 points on the 393x852 reference. This is the current Welcome-only exception to the security-slogan restriction; the old catchphrase and knight composition are retired.

**New Vault** and **Import Vault** are centered, 240 wide and at least50 high with a16-point gap. They use Geist Medium16. New Vault has the approved #9CA1AE→#3C3C43 gradient, 2-point white border and #E5E6E9 label; Import Vault has rgba(247,247,247,.12) fill and #F7F7F7 label. Controls grow with platform text scale. Testnet retains its centered caution treatment on this dark ground. All normal-size actions clear the bottom safe inset without scrolling; long notices and large text scroll below the status safe area.

**Open contrast exception, pending designer:** the approved New Vault label/gradient can measure about3.2–4.0:1 through the normal-size glyph band, below the normal-text4.5:1 rule. Keep the draft's colours pending the designer; do not report this role pair as conformant. This exception is recorded, not silently waived for other controls.

New Vault and Import Vault enter How it works and Prepare before the noninteractive protection probe. Native create or restore starts only for the currently admitted profile. Android still requires measured StrongBox or TEE; software, unknown and unverifiable protection stay blocked. Stale results after Back/background/route replacement cannot start recovery. Returned notices retain their accessible status/action. Added-wallet Welcome keeps Back and excludes Home guidance.

Outside **Vault in your hands**, add no promotional support copy or security slogans. The display-title fitting exception below preserves whole words down to the16-point body floor. Body, control labels and verified values keep their requested scale and never shrink or truncate to fit.

## Imagery

The approved seal application icon is unchanged. Welcome uses the supplied logo asset and live text, with no background illustration. Home uses SVG-authored dial artwork with lossless density variants; it has no Home-photo picker or per-art scan pictures. Source artwork is separate from live text and interactive state. Reviews, QR, passcode, recovery words and address results carry no illustration. Do not restore the retired Welcome, paper/night, Home-photo or horizon artwork as a fallback. Native privacy and input behavior is unchanged.

## Shared component and state language

**Shared pieces first.** Build a screen from the shared components before writing anything new. Do not keep a private copy of a shared component inside a feature. When a reusable component is added or a new visual rule is settled, record it in this document in the same change.

- **Task page:** shared centered Geist title bar, serif content heading, short instruction, grouped content and one primary next action. Review and scan use the upper-right X; status remedies keep their explicit actions. Initial, loading, empty, error and recovery states keep the same reading order.
- **Facts/ledger:** exact amount and destination first; related fees, debit and verified change grouped once. Disclosure reduces repetition without hiding material facts.
- **Choice:** a whole-row or chip48 target with text, selected mark and visible focus. Protection choices use neutral mist surfaces and ink checkmarks rather than the default secondary accent. Protection remains based on the existing observed native profile and explicit platform contract.
- **Settings toggle:** Testnet and automatic QR closing share a custom 64×28 pill track, 2-point inset and white 40×24 thumb, with a 1-point border. ON uses the Vault primary role and OFF the raised-surface role. The thumb follows the committed value with 140ms easeOutCubic motion (immediate with reduced motion). A minimum 48-point target supports tap, directional drag, keyboard and assistive activation. Pending keeps the same opaque presentation while the real callback is null and semantics/focus admission are disabled; values change only after the existing native result.
- **Status:** use one shared panel for errors, blocked states, unlock help, phrase failure and unsupported payments: a mark, direct title, one sentence, one primary action, at most one secondary row and collapsed **Details for support**. Center short device-protection/check/unsupported, opening-wallet, storage-error, unlock-help and **Viewing stopped** content vertically within the usable body between its header and dock. Long content and large text scroll without moving or covering the dock. Recovery-word consent and idle wallet removal use the centered usable-body layout, with a header close action, a fixed lower slide and scrollable large-text content. Account disclosure uses the Connect layout with its fixed reveal button and scrollable large-text steps. Wrong-network uses the approved centered mark, serif status title, cause and **Selected on this phone · <network>** card, with **Open Vault settings** and **Close request**. Keep cancelled, expired, rejected and cleanup-blocked outcomes distinct. A denied request says it was not approved; a stopped request does not attribute the stop to user cancellation. Wrong-network, unsupported-address, resource-limit and expiry-height refusals offer Close request and their required preparation step, rather than retrying unchanged input.
- **Signed handoff:** **Done** conceals the QR, terminally retires the request and round through the hidden-frame cleanup barrier, then returns Home without a completion notice or response redisplay action. Response controls and any same-round continuation stay within the request screen before Done. Interruption retains its caution that the wallet app may already have received the response; neither outcome claims receipt, broadcast or cancellation of a signature. Process-scoped interruption notices contain no transaction data.
- **Product copy:** at most two guidance sentences and one warning per screen. Put long explanations and measurements in the shared Details bottom sheet. Keep digests and internal identities off product content. A startup storage fault that requires restarting the app does not offer an in-process recheck. Wallet removal remains inside the recovery guidance and Settings, rather than alongside the storage error actions. Fixed diagnostics appear only in collapsed **Details for support**, separate from recovery instructions; authentication retry pages omit them. Preserve signing bindings internally. Use **wallet**, **Unlock wallet** and **recovery words** consistently and give an ordinary-language next action. A storage-validation fault says **Your wallet data didn't pass its check** and **Keep your recovery backup before continuing.**
- **Scan admission:** Home opens one neutral native camera that accepts a signing request or receiving address without a manual type picker. Flutter receives only a typed selected session after the neutral preview is physically closed. A request then uses native preflight and discloses its payment effect; an address enters the existing ownership-result flow. Response Done conceals the QR and returns Home without implying cancellation, receipt or broadcast.
- **Notice:** information, caution and verified results use a normal-text label and distinct icon; tone is never the only cue. Required public-recipient warnings stay in an amber card in the primary review. Supporting notices retain their shared leading-rule treatment where the approved task card does not replace it.
- **Fact row:** label at the leading edge and value at the trailing edge; values stack under labels at large text or narrow width. Use this alignment for supporting facts; the main Amount follows the shared Vizor review hierarchy.
- **Navigation row:** icon, title, subtitle and chevron. At 1.5× text and above, drop the leading icon, align the chevron with the title's first line and keep the subtitle one step smaller in the secondary role.
- **Heading mark:** remove decorative bordered heading tiles. Status panels may carry one plain mark. Group secondary actions as uniform rows rather than mixing chips, centered buttons and outlined controls. Cleanup-blocked navigation uses a card row with a chevron, preserving the existing cause, support diagnostics and next actions; the chevron does not imply cleanup succeeded.
- **Scope line:** keep the exact native transaction/account scope reachable in Transaction details without duplicating it in the action dock. Successive requests retain their truthful Request n of m counter; a Testnet label remains visible in the primary review.
- **Private handoff:** native auth and native recovery words stay native. Flutter shows the reason and outcome, never OS credential collection or recovery words.
- **Input:** recovery and passphrase entry use the native system keyboard with secret-input protections, no clipboard and no state restoration; never introduce a Flutter text field for recovery words. Show the current position, active word and local dictionary suggestions in the native form above the system keyboard. A unique prefix has a dim native-only completion; Return or Space confirms it, with no automatic advance. The underlying iOS text field stays secure to suppress dictation while a native drawing shows the active prefix and completion. Suppress standard keyboard dictation within supported platform APIs without adding a step. Any ordinary non-secret text input uses labels, visible focus, stable validation feedback and safe keyboard scrolling.
- **Navigation:** Home's gear opens the single Settings screen. There is no Security sub-screen. Protection measurements, device observation and preview explanations live in the Details sheet. Recovery, passphrase-wallet actions and removal retain separate deliberate native operations and authentication. Hide unavailable wallet actions when no vault exists. Optional context controls expose only verified metadata.

Cold launch unlocks the stored vault with the phone’s passcode, PIN, pattern or password. That protected read installs only a process-memory viewing context; seeds and plaintext are cleared before Home appears. Review and receiving-address checks use that context without another prompt. Slide to sign and recovery-word viewing keep separate fresh protected access. Account reveal uses explicit button acknowledgement, then only the selected native process viewing identity without a wallet PIN, protected read or OS authentication. Returning from the background does not prompt for app entry again. Viewing readiness grants no signing authority and never reveals account data without explicit button acknowledgement; it is not stored as a persistent unlocked flag. There is no app-specific PIN or biometric authentication path.

Settings offers **Open a passphrase wallet** through native secure input with two entries and a separate credential read. Keep the fixed **Passphrase wallet (Account 0)** label. Explain on the input screen that a different passphrase opens a different valid wallet, the passphrase is not saved, and recovery requires both the words and the exact passphrase. Actual background/lock ends the context. Add no persistent hidden-wallet identity. Switching networks keeps the same open passphrase wallet. Closing drops both hidden network views and restores the selected base viewing context without warm-entry authentication. Unknown context shows **Wallet unavailable**, disables actions and offers keyless **Check wallet**, without falling back to the base account. Signing still requires fresh approval authentication; account QR still requires its own explicit button acknowledgement.

Restore entry shows only the current word, a three-position chip window and a progress line with suggestions under the input. The review uses the dark numbered 24-word card with three columns at normal phone width and fewer columns at large text without shrinking. Accepting word 24 dismisses the keyboard and keeps the same native indices for review. Tap a word to edit only that position. The in-screen **Keep current word** pill or an accepted replacement returns to the review. The bottom **Restore wallet** action performs the existing checksum and completion; checksum errors stay on the editable review and require a correction before retry. Restore has no three-word challenge; create and physical-dice create retain it. Creation backup and recovery-word viewing use the same dark Seed Phrase card; backup/input and successful word display are untimed and do not request keep-awake, while phrase authentication/read/derivation remains capped at 120 seconds and final Protect/restore has a 300-second maximum.

Signing details show the account name once in Signing with, with the passphrase-wallet badge when selected, followed immediately by a separate Network row. Send and batch totals use Total without repeating the account name; batch details omit the trailing Account row. Linked TEX keeps the account name only in Signing with. Settings, Home-card and sheet-row press surfaces paint four points inside the card sides and three points inside the row top/bottom, with12-point corners for first, middle and last rows alike. Tint #141818 at6% in light or #FFFFFF at8% in dark and fade over140ms on release, without ripple, moving content or shrinking the tap target. Existing selected-card and avatar-tile styles remain distinct.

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



### Figma-migrated Welcome, Home and scan

These screen-specific rules supersede the earlier Welcome artwork, full-bleed
Home hero and full-screen scan geometry. Custody, controller admission,
completion timing, cancellation and approved status copy remain unchanged.

- Home uses the themed ground (#F7F7F7 in light; the existing #1B1F1F in dark is
  provisional), a permanently dark 360-by-494 card with43-point corners and an
  inset29-point hairline, the supplied254-point dial and the actual account
  identity. Its two134-point minimum tiles are Connect wallet and Check address;
  the actual selected network follows them. Tiles grow with text and the page
  scrolls instead of truncating content. Card width caps at360 and shrinks with
  the viewport, with at least17-point side margins. Short/large-text
  states may use a190-point dial and a content-sized compact card.
- Home has no notice section. Connection advice is absent here and remains in
  Prepare, readiness and Settings > Protection details. Busy uses the existing
  disabled dial and progress state. Home access unavailable replaces the dial
  with its existing title, cause and Check wallet action inside the dark card.
- Scan failure/support details, exposure/action, unconfirmed response and other
  event messages use the existing floating sheet in their existing priority.
  A sheet without a title retains its pinned Close target and header clearance;
  it adds no invented heading. Close acknowledges only that exact occurrence.
  A newer event cannot be consumed by an older sheet, and leaving Home retires
  only its own sheets without acknowledgement. Closing the unconfirmed sheet
  does not clear the request controller's safety flag. No new persistent store:
  pending display notices are process-scoped and do not survive app termination.
  Setup completed is replaced by Vault is ready. The first-run scrim waits for
  pending sheets, then highlights the dial and dismisses without scanning;
  ordinary Home returns do not replay it.
- Scan uses a32-point-radius camera card over the live, dimmed Home. The backdrop
  accepts no input and has no accessibility subtree. Outside the centered
  256-point rounded window (reduced only to fit narrow cards), the camera has a
  70% black shade and4-point brackets. Status copy stays inside the card and
  a128-by-6 progress bar replaces the perimeter ring; the existing completion
  pulse maps its thickness to6→8→6 without changing completion timing. Scaled
  text increases the card's content height and scrolls. After a camera denial or
  access failure, every scan path shows the same themed base-surface card.
  The 24/28 serif title and X stay pinned. At large text the X can sit above
  the centered title to preserve the full type size and intact words. Its
  scrollable body groups the
  camera-off mark, cause, and outlined actions. The request path retains its
  support details and its labeled close action at the bottom.
- Switching to and from the scan presentation is instant. Reparent the same
  ordinary Home with its scroll position and acknowledged paint; never slide or
  cross-fade a second Home. Only the scrim and card enter over220ms with the
  existing page entrance curve; the card rises16points. After native close,
  hidden acknowledgement and owner drain, the card fades/drops over220ms, then
  the scrim fades over220ms before the instant Home return. A private outgoing
  page, camera or raster snapshot is never retained for this exit. Reduced
  motion keeps these fades without translation. Camera creation waits until
  the card reaches its final opacity and geometry; the camera is removed before
  exit motion, never animated or resized with the card. Lifecycle concealment
  and native cleanup never wait for an animation.
  Exit hooks complete on ticker cancellation/disposal and are capped at the
  combined440ms card/scrim duration, including when TickerMode stops frames.
  This presentation-only deadline starts after native close/hidden ACK; it never
  limits or bypasses native cleanup. Repeated Close reuses the original exit.
- A visible40-point icon slot never reduces its hit area: Close is at least44,
  and Flashlight is48, with a30-point glyph. **Flashlight** is its accessible
  name with ordinary toggle semantics and no visible label. It is hidden until
  the current native camera confirms availability, and only actual native torch
  state selects it. Each camera starts off; pause/close requests off before
  capture shutdown. No preference is stored.
  Native camera creation waits for the scan card's entry to settle;
  its existing first-frame cover fades, never the platform view itself.
- Supplied SVG bytes remain in app/assets/figma/source. Development-only resvg
  renders their filters into lossless1x/2x/3x WebP assets with a checked pixel/hash
  manifest; no runtime SVG/network dependency or font is introduced. The app's
  bundled Young Serif Regular substitutes for the draft's unavailable Medium.

On the migrated Welcome, compact first-run introduction and scan card, long display-title words use the existing balanced-title fitting helper before any mid-word break, down to the existing 16-point body floor. Body text and button text keep their full requested text scale. The normal 393x852 display roles stay at the approved 56/30-point sizes. Compact Home tiles stack in reading order with an 11-point gap so large-text action words keep their full width.


## Motion

**Frequency decides whether something moves.** Things done many times a session (typing, a row tap, a passcode digit) do not animate. Longer motion is for one-off moments only.

**Entrances play once.** An entrance animation plays when something is new. It does not replay when the widget is rebuilt, scrolled back into view or remounted.

**Nothing moves at rest.** A screen at rest produces no frames. No timer, shader or progress value repaints an idle screen, and a value that is shown rounded is watched rounded.

**Press feedback starts on touch-down.** A control shows it was touched when the finger lands, not when it lifts. Passcode keys register on touch and their pressed state never delays the next digit. This applies to the native keypad as well.

Ordinary navigation enters24points over 220 ms with ease-out deceleration, while the outgoing ordinary page fades and immediately loses pointer, focus and semantics. Back reverses the entry direction; repeated navigation retargets from the current opacity. Home and Settings retain their mounted state. Private outgoing review, QR, recovery-word consent and address subtrees leave in the first changed frame; never keep them in AnimatedSwitcher, a snapshot or overlay. Cameras use the same mounted slot through neutral-to-selected intake and receive no page/video fade. Exact first-video-frame fade remains deferred until a native first-frame signal exists; view creation, start replies, scanReady and hidden ACK are not that signal.

Within-view feedback uses140ms with the header/dock and frozen-review scroll retention intact. QR modules, exact numbers and addresses do not morph, zoom or animate their layout. Sheet entry/exit is200/160ms; dismissed sheet content disappears before the card's exit finishes, retaining dimensions only. Loading indicators wait300ms inside their reserved final geometry. Native work, input admission, expiry, concealment, cleanup and rendered ACK never wait for an animation or indicator. Reduced motion and inactive/background transitions finish immediately. A static capture or host replay does not establish physical motion quality.

The exceptional paper reveal occurs once after creation/restoration reports completion AND a fresh inventory confirms locked storage with the exact expected profile. A native completed reply alone cannot start it. Existing-vault bootstrap, failed/pending/mismatched inventory, ordinary navigation and signing never trigger it.

The paper reveal lasts about 1.2 seconds and uncovers one stationary Home, with no second surface change. Interruption, background, route change or skip immediately reveals the current valid target. Reduced motion uses an immediate or brief opacity equivalent. Focus and semantics never reach invisible actions. Do not reuse old Samurai artwork or claim physical smoothness without frame-time evidence.

## Screen and validation scope

**Tests compare against tokens.** A layout test asserts the shared token or the relationship that matters (reachable without scrolling, inside the safe area, not overlapping), not a copied literal coordinate, so it fails for a real regression and not for a deliberate redesign.

Apply this system to Welcome; storage/preparation/protection; create and restore handoffs; locked Home and OS unlock context; account sharing; request/address scans; ordinary, multiple-recipient and independent-batch reviews; signing/auth/response/result states; settings/security; phrase/recovery/removal and cleanup-blocked states. The separately authorized selected-network linked-TEX and transparent-operation routes use the same Scan Request and bound approval flow; visual adoption never admits another unsupported profile.

Capture real production widgets in light/dark,320×568 and390×844, larger text, focused/keyboard states, reduced motion and interruption/reversal. Preserve deliberate bound approval, immutable review, native-enforced lifetime, native privacy and exact hidden ACK/drain. Finish with source-bound simulator screenshots and representative FrameTiming observations. A static image, host test or build is not a smooth-device, physical-camera, hardware-custody or complete-MVP claim.

## Signing, QR, and recovery contracts

**Payment review.** Use this order: **You send**; serif recipient amount; **From <local alias>** (Account 0 when unnamed); down arrow; **To · <address kind>**; full four-character-grouped address; privacy line. The alias alone may wrap to two lines and ellipsize, while its full name and Account 0 stay in Transaction details. Follow with one card containing **Memo**, **Network fee** and **Total**, then a separate **Transaction details** row and the full-width approval slide. Text memos longer than two lines collapse to a two-line preview in the existing VaultDisclosureRow, expanding in place with the full escaped and direction-isolated memo still accessible to screen readers. Short, empty and arbitrary-data memo rows keep their existing presentation; recipient cards use the same long-memo disclosure. Insert **Expiry — No expiry** between Network fee and Total only when a reviewed transaction has expiry height zero. Show the native terminal change-index warning below this card as well as in Transaction details; do not change approval eligibility or slider copy. Total is the verified external debit and appears once in this card; the slide repeats the exact recipient amount as **Slide to send 0.002 ZEC**. Headlines and supporting amounts omit only insignificant fractional zeros, preserving the exact value and complete accessibility value. Keep every full recipient address open and never ellipsize it. Required public-recipient and cross-pool privacy disclosures stay in the primary body. Move value bars, legends, pool chips, full signing-account metadata and the network chip into Transaction details; keep the Testnet label visible. Preserve input ownership, zero-to-N verified retained outputs, pool effects, safe memo controls and all original transaction facts in reachable details. Retained funds remain **Back to you**. Any value-bar subdivisions in details must use proven input values and exactly account for recipients, fees and nonzero retained value; omit unproven source pools or addresses. Raw memo bytes and bindings stay under **Details for support**. Never invent an aggregate input across dependent transactions. Presentation does not change admission.

**Migration review.** Use the same task typography, summary card and details hierarchy with the operation-specific **Move** verb and **Stays in your wallet. Only the pool changes.** Source/destination pool mechanics remain in Transaction details; the primary surface still explains the verified internal movement. The fee is the only external debit. Preserve each native member's exact effects and dependencies; an operation label never proves all wallet notes were selected. Give no completion-time, broadcast or confirmation claim. Response summaries use actual retained amounts. Private preparation and transfer share the existing ordered operation, not a second post-mining signing flow.

**Scrollable content.** At 390×844 and ordinary text, non-list screens fit without scrolling. Long recipient/transaction lists and large-text layouts may scroll. No permanent scrollbar; lists keep a transient platform indicator. Keep the focus-safe bottom fade only while content follows and never on scans/QR. The decision dock stays outside. Scrolling never records comprehension or grants authority.

**Address results.** Keep Hide and return home in a separate safe-area decision dock at every text size, so the content fade cannot wash out the action. The body retains its transient platform scroll indicator and focus-safe fade; neither may cover the dock. This is a privacy dismissal, not approval of an address or peer. Always show the full address as read-only text, without selection or clipboard actions.

**Pool roles.** Address kind and selected on-chain output pool are separate native facts. The primary recipient label names the verified address kind; its actual on-chain pool stays reachable in Transaction details and is never inferred from an address prefix. Disclose all owned internal outputs, zero through N, and retain input/output pool totals and verified movement in those details. Describe internal-only effects neutrally rather than inventing a payment or migration intent from counts. A missing change output has no fabricated address.

**Batch review.** Every supported operation retains its exact native scope and constituent disclosures. A dependent migration stage is not an independent batch. Each transaction retains its own verified source, recipients, fee and retained outputs; never combine distinct transaction inputs into a fictional batch input. Apply the shared recipient-first hierarchy to ordered full recipient addresses and amounts, with one aggregate Network fee/Total card and a single approval dock. Preserve each memo in its recipient context when messages differ. Transaction mechanics, individual fees, source pools, retained outputs and dependencies remain reachable in Transaction details. Long lists may scroll with the approval dock fixed. Show the native aggregate external debit once as Total. A signature response never means broadcast, mining or whole-migration completion.

**Linked TEX and transparent operations.** Use the same recipient-first hierarchy, summary card and operation-specific labels. Verified transparent recipients show **Public recipient. This amount and address will be visible on the blockchain.** in the primary amber warning card. Shielding uses **Becomes private.** Name Transparent as a source only when verified input counts establish it. Keep linked/member order, temporary inputs/outputs, individual fees and dependencies reachable in Transaction details; never represent a linked plan as independent payments. Show one combined **Network fee** and only amounts/pools present in the verified projection. Keep one bound approval and fresh authentication for the scanned round, with no picker or new pairing path.

**Approval actions.** Use three operational button styles: filled primary, text/tonal secondary, destructive. Outlined buttons are reserved for the approved Welcome Restore exception. Each screen has one primary action. Signing, recovery-word viewing and removal use result-labelled slides: **Slide to view Seed Phrase**, **Slide to remove**, **Slide to send 0.002 ZEC**. Viewing-only account disclosure uses **I'm ready, show my QR code**, an explicit button with no wallet PIN, protected read or OS authentication. Removal is destructive and retains the final native confirmation. Approval binds the immutable owner; OS key-access authentication follows it.

QR exchanges are untimed by default. Settings offers **Close QR screens automatically** with **Applies to new QR exchanges.** Enabling saves immediately; disabling requires one device-credential authorization while the visible setting stays ON. Existing owners and retained responses keep their captured policy. Show **Review closes in m:ss** only when timed and in the final minute, using the unchanged authoritative review deadline. For every unsigned review, show the shared result-labelled slide in the lower dock and one upper-right 44×44 X named **Cancel request**, with no lower Cancel or duplicate close. Pointer approval starts within the knob's bounded touch target (its visual box plus 8 logical points), reaches the endpoint and releases. After that valid start, horizontal overshoot clamps to full progress and vertical movement may stay within 1.5 track heights above or below the track's center. Release completes only at 95% progress or more within that corridor; reaching the end while still touching never completes. Signing and reveals use the neutral primary/on-primary roles; removal uses the approved#772E89 destructive tone. Incomplete input, leaving the vertical corridor, additional pointers, lost focus, background, route replacement or a changed binding cancels intent. Completion is at most once. Keyboard and assistive activation use the same binding and fresh authentication.

Keep the selected text scale: labels wrap and controls grow instead of shrinking or ellipsizing. A cancelled slide returns to rest over 220 ms with reduced-motion support. During a drag, the trail extends from the track start through the knob right edge using the knob color at 16% for light signing, 20% for destructive and 12% for dark. The visual label fades linearly from full opacity at 0% to zero at 60%; its semantic intent and exact amount remain unchanged. Reduced motion has no trail or label fade. The completed authentication/progress state is unchanged. The slide repeats the recipient amount; external debit and fee appear once in the body. Viewport exposure is not proof of reading; no last-recipient gate is adopted.

Every review keeps the action dock outside the independently scrollable body at ordinary and large text. Full addresses, exact monetary values, pool effects, expiry height and any dependent schedule remain reachable without rounding or ellipsis. Reflow long amounts without losing any digits, with complete accessibility values and a responsive type style that preserves the selected text scale. While approval is pending, replace the slide with visible operation-specific progress at the same dock anchor and keep the request index and frozen review in place. The normal-text control footprint stays fixed; large text may increase the control height only enough to fit its complete label at the system scale. Use **Request N of M** for successive signing requests. Signing authentication appears over the unchanged review; do not insert a separate Authenticate to sign page. Retain the exact frozen native scope. After approval, show the native six-digit
keypad titled **Enter this wallet’s passcode**; every signing action requires a
fresh PIN for the selected wallet. Closing it returns to the same review and
original deadline. Never draw or request OS credentials. A timed session uses the accepted native deadline contract; it is not a chain-height countdown and retry never extends the lease. Response controls and a valid next-round transition may reuse the owner only while the request screen still owns the flow. Done conceals the signed response, terminally retires that owner after the hidden-frame barrier and returns Home without a completion card or redisplay entry. Concealment does not prove receipt, verification, durable checkpointing, broadcast or confirmation.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** A receiving address is admitted only through Home's neutral scan; there is no separate address start screen, permission request or timer. Only a fully supported address whose complete receiver set belongs to the selected account's receiving scope uses **Receive address verified**. Change, mixed-use, foreign, inconclusive, partial, mismatch, unsupported and network results retain distinct text, cause and next action with the full original address. Unified, public and shielded labels describe the decoded address without selecting or rewriting a receiver. Multi-category results summarize only Shielded option, Public option and aggregate Other options. Ownership does not verify the wallet app, balances or confirmations. Keep Hide docked and conceal before Home; no clipboard/share export.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to Vizor.

**QR and native handoffs.** QR surfaces identify their direction and payload role through the task title and short instruction without implying network activity. Neutral intake says **Show a signing request or receiving address from your wallet app.**; selected request scanning and signed response then use their task-specific guidance. Neutral intake asks for camera permission once, publishes no selected route before the exact native delivery receipt, and transfers the same private lease without an idle gap. Account QR starts with one static frame and shows the part count and playback controls for coarser multipart cycles. It gives one plain instruction to scan and connect the account, with the lower **Done** dismiss action preserving exact-id cleanup. Compact large-text scanning puts the camera first, followed by progress and guidance. Request scanning uses a 160-wide, 4-high continuous bar with rounded track and fill ends below the camera. Progress remains the estimated received-unique-parts/source-parts ratio, capped below100% until the native owner reports completion. The approved visible label is **Receiving request · N%**, without an added estimated suffix; this copy does not alter the producer or algorithm. Never draw one segment per part. Animated QR plates carry one **Part n of m** playback pill directly below them, with Pause/Play and Next controls and no per-part dots. At large text keep existing reachable control targets and reserve the same QR/control geometry while preparing; read or paint no frame before the display lease is active. Camera permission denial and unavailable states remain in the scan card, including inside a request. The OS prompt still appears over the live scan layout. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Request flow.** Home opens the neutral camera directly through **Scan Request**, without a type choice or Start scan page. After native selection delivery, a signing request continues in the existing first QR step with its fresh selected scanner or scan-ready preflight; it does not request permission or start a second intake. Use the centered **Scan Request** title and upper-right **Cancel scan** X, a rounded camera card with the128×6 linear progress bar, percentage and **Receiving request**. Camera/card dimensions stay fixed through scanning; only the status region scrolls and the X stays pinned inside the visible card. There is no bottom Cancel button. Stop capture and acknowledge the hidden camera before native verification, retaining the same viewport layout. Verification uses the process viewing context with no prompt. Fresh protected access begins only after bound slide approval, over the unchanged review.

**Scan completion.** Ring growth takes 120 ms and never reverses within one exact selected scan. After matching native scan-ready and an actual rendered 100%, pulse 5→7→5 over 180 ms and issue one light haptic. Hide the live camera at the unchanged hidden-frame barrier; retain only a neutral public card. Show the verifying overlay only after 300 ms. Only an actual verified frozen review may show the 64-point white check circle and proportional 32-point glyph at 0.8→1 over 160 ms. Hold its completed painted state 300 ms, keeping the ring fully closed. The scan then fades/scales to 0.97 over 160 ms over an opaque theme-ground viewport. Only after that exit may Review mount and rise 24 points over 220 ms ease-out; scan and review titles never overlap. Keep the review subtree unmounted during the check hold and scan exit and withhold its real rendered acknowledgement/approval until the entry completes. Cancellation, failure, expiry, a changed owner and privacy cover retire pending display work. Reduced motion omits pulse/scale/rise, paints the static check and then displays the real review. No UI timer grants native ownership, verification or signing authority.

**Signed response.** Use the centered title **Scan response** and **Scan this with your wallet app to finish sending.** Prioritize the stable centered QR card with 24-point outer corners, square black modules and the original white quiet zone. The **Part n of m** counter and position dots or segment share the QR card with 44-point Pause/Play and Next controls; keep the counter on one line at large text by fitting only that supporting label. A grey timed close line follows the card, then the lower **Done** button. The response has no Sent/To summary or Transaction details row. Keep the native signed scope and operation-specific non-payment wording; voting, shielding and migration do not become payments because of a shared component. For timed responses, show the existing remaining-time value directly below the QR card, and retain **Request n of m** as the sole truthful successive-round counter without a competing completed-step heading. Signing-round responses give each successfully loaded frame a 250ms visible dwell before requesting the next; generic/eager QR players retain their existing 500ms interval. Loading stays serial and hidden or stale frames are erased. After an accepted non-final round, X, Cancel or Back asks **Cancel remaining requests?** once. Keeping the flow preserves its exact owner, accepted prefix and original lifetime; confirming waits for terminal cleanup and the hidden-frame barrier before leaving. Background, lock and expiry still end the owner without waiting for that prompt. First-round cancellation before an accepted prefix stays direct. One **Done** hides the QR, terminally retires the request and round after the hidden-frame barrier, and only then returns Home without a completion notice or response redisplay entry. Reopening and next-round controls belong only to the request screen before Done. Do not imply receipt, signature verification, checkpointing, broadcast or confirmation. Keep awake/brightness only while the native display lease is visible and restore the previous OS state on every exit.

**Scan not working?** is the text action under a displayed response or account
QR when a coarser cycle is available. It starts the new cycle at its first
frame with the same quiet zone, playback cadence and deadline. Every new
presentation starts at the original density. The response reserves space for
the playback row and density action across all levels, keeping the plate and
instruction fixed. A replacement response frame starts on an empty plate and
shows the preparing label only after 300 ms. Account QR layouts with coarser
cycles keep the wallet-start line and viewing warning in view at 375×812 and
393×852 at standard text size. The plate keeps the same size across all
three levels and fits the remaining body space up to 313 points.
**Scan not working?** shares the row below the plate with the part count and
labelled playback icons. Shorter or enlarged layouts can wrap the controls
and scroll the body.

On final **Done**, remove the response matrix immediately. Any fully visible
plate keeps its position with an empty interior and no loading label. After
the hidden acknowledgement and owner drain, the concealed response surface
uses the scan card's exit over stationary Home. Reduced motion fades without
translation.

## Basic screen contracts

| Surface | Hierarchy and state meaning |
| --- | --- |
| Home | Actual avatar/name/Settings header inside the dark card, SVG-authored Scan Request dial, unavailable access in place of the dial, priority event sheets, two minimum134-point action tiles and the selected network. At compact widths/text scales the tiles stack; compact states use a190-point dial; the whole page scrolls safely below the status bar. No history, balance or invented state |
| Preparation/protection | Preparation has OS-update, offline and private-space steps; no configured screen lock is required. Keep this phone offline and actual Airplane Mode/Wi-Fi/Bluetooth observations (Android also USB debugging), the existing verification-limit sentence, Open connection settings and Details rows, then Check device protection. Unknown observations say Check manually. No Checked by the app label or checkmark before the existing probe. OS-update/private-space guidance stays in Details; Other options remains on the protection result. Measured StrongBox/TEE admission remains unchanged with no user picker |
| Create/restore | Explain the native word/backup handoff. Completion requires fresh matching stored inventory before entering Home; Flutter never draws recovery words or OS credentials |
| Account reveal | Connect phone steps with the complete copied-QR viewing warning first, actual Account/Network facts in Details and the fixed **I'm ready, show my QR code** button. This viewing-only disclosure requests no wallet PIN or OS authentication. The account QR keeps its stable QR card, actual scope, captured countdown directly below the code and **Done**; metadata visibility follows the wallet-start rules below. Export does not establish pairing. Missing metadata does not block custody |
| Receive check | Stop and freeze capture before fresh native verification. External receive, internal change, not-owned and rejected input have distinct full-address results and next actions |
| Recovery words | Centered serif title, one exposure-warning paragraph and Slide to view words. No checklist rows, confirmation marks, fabricated paper-backup state or checkbox. The existing fresh native read and native numbered3×8 grid remain unchanged, with large-text scrolling and capture/concealment barriers |
| Recovery guidance | Device failure and possible word exposure remain distinct. Connect and verify the fresh account/address before transferring to it; confirm the transfer before retiring old custody |
| Removal | Remove this wallet?, body, warning and Words may be exposed? Move your funds first link, followed by#772E89 Slide to remove and the existing final native confirmation. Busy/unconfirmed dismissal stays neutral Close and retry Check removal again. Preserve exact drain/reconciliation; closing does not reverse deletion |
| Settings | Account(Name, Profile image), Appearance(Theme), Protection(Protected by, Close QR screens automatically), recovery actions(View recovery words, Open a passphrase wallet), Experimental(One-time address verification), Version/Supported network upgrade, then destructive Remove wallet. Protected by value and explanation are held until new copy is approved; do not show the obsolete phone-passcode claim or invent replacement copy. Version/build come from installed metadata; supported upgrade comes from the approved read-only Core query, never a hardcoded mock. Unavailable metadata does not affect custody. Preserve native-bound names, no false backup state and no debug controls |

Native privacy, one-use authorization, applicable native-enforced action deadlines and exact concealed-frame acknowledgement/drain remain authoritative on their owning flows; setup/recovery and passphrase input or retry-ready state are untimed, phone auto-lock remains authoritative, and signing/QR lifetimes are unchanged. A visual comparison records theme, viewport, text scale, fixture and source revision separately; widget captures do not replace actual simulator or physical acceptance.

## Do's and Don'ts

The shared-component, sizing, contrast, motion and validation principles above adapt the wallet's [Mobile UI Standards, PR1222](https://github.com/chainapsis/vizor-wallet/pull/1222), approved for Vault on 2026-11-16. They are Vault requirements, not a claim that the upstream pull request is merged or that every existing screen already conforms.

Deliberately not adopted from the wallet:

- Shrinking a long amount to fit: Vault keeps the chosen reading size and wraps the exact value, without shrinking or clipping.
- Instant onboarding steps: Vault keeps its ordinary 220ms entry. One decision per sheet is not a rule; the protection details sheet retains its two approved steps.
- The Show verb for secret menu items: approved **View Seed Phrase** remains. Vault keeps 44/48-point targets rather than a 24-point minimum.
- A new haptic vocabulary, balance masking, flip-to-hide, tab bars, activity rows, long-list search or transaction-record artwork: none is introduced for the offline signer.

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

Shared card-row labels use Geist16 in heading ink; values use Geist15 in secondary text. Navigation-row labels such as Details use weight500, with their existing icons and chevrons. Preserve explicit warning/aggregate emphasis and account facts; never infer a new state from styling. Switches use crimson#A83861 when on in light appearance and#D9718F in dark; off-state outlines and pending input/semantics stay unchanged.

Reuse Vault tokens and shared decision dock, status panel, account/network facts, Details sheet, rounded scan card with fixed camera geometry, a linear multipart progress bar and a pinned X, stable QR plate and compact Settings rows. Testnet labels use caution and remain visible in review. Reading text is at least 16 logical pixels before platform scaling. Task titles are **Scan Request** and **Scan response**; multi-request exchanges retain their truthful **Request n of m** counter. The upper-right **Cancel scan** X stays available during verification in the same viewport. Show **Closes in m:ss** for every timed response as a grey clock line below the QR/control card, with the existing final 30-second emphasis; show nothing for untimed responses and never change native deadlines.

Recovery words stay native. Keep the current word and local suggestions in the native form above the system keyboard. Accepted words appear as editable cells on the final check card. Unique-prefix ghost completion is accepted with one Return or Space, never automatically. After all words, review the numbered grid on the check card; checksum failure stays in place with a repair action. Restore adds no three-word challenge or authentication. Creation keeps its native backup challenge. The Seed Phrase screens use a dark radius-32 card with 32-point vertical and 24-point horizontal padding. At standard size the card shows three columns of eight cells with 14-point numbers, 16-point medium words and a four-point gap. Each cell is at least 46.75 points high. The 18/26 semibold card title precedes the grid by 24 points. The titled card is at least 488 points high. The dice starting card has no heading. The warning and informational lines use the warning and secondary inks at 16/24. At large text the grid uses fewer columns, grows without shrinking words and scrolls above the pinned action.

The Seed Phrase card uses the same roles in both appearances: fill #2E3232, words and heading #FFFFFF, numbers #FFFFFF at 60% over the fill. The numbers have 5.75:1 contrast and the words 12.98:1. Grid numbers use tabular figures and the gap before a word scales with the numbers. The card and the base word input use subtle surface shadows with no enclosing stroke.

Confirm backup shows three number-only position chips, a secure current-word input with a position number, and the reserved, horizontally scrolling suggestion row inside the protected screen. The leading Back control shows the words again. Return, Space, suggestion taps and Next accept a full match or unique prefix. Typing alone never accepts a word. The last button accepts the final word if needed and explicitly runs the existing three-answer check. Rust issues three positions disjoint from the previous challenge after a retryable mismatch within the same draft and attempt budget. Clipboard, capture and erasure protections remain unchanged; actual background, lock, exit or capture still conceals and erases recovery input and displayed words.

Review motion remains limited to the existing 220ms ease-out feedback; value bars and legends belong in details rather than the primary review. Reduced motion uses a static frame. Verified numbers, addresses and QR modules do not animate. Voting shows Voting power, From, the complete Delegation recipient address, No funds are sent, native Round/Snapshot height facts and the existing provenance notice, then Slide to delegate; it retains the existing native round/delegated-power facts. Removal absorbs **Words may be exposed? Move your funds first**, replacing the separate Settings row.

### Final seal identity

Use the approved full-colour seal for the iOS and Android launcher resources and the shared in-app brand mark (`assets/marks/vault-seal.webp`). Preserve the original opaque square, texture, proportions and decoded pixels; do not tint or invent a monochrome mask. Android adaptive artwork fits wholly inside the66dp safe circle over#101515; iOS lets the operating system mask the unrounded source. Existing bundle IDs and native privacy/transition behaviour are unchanged. Check Zcash trademark-use conditions before public distribution; internal candidates are not a public-release approval.

## Dial Home

The dial is Home's only Scan Request target: 254 points across, 60 round-capped ticks with every fifth tick longer, a shaded inner handle and a central scan mark. Its accessible name and visible caption use the existing Scan Request copy. When rechecking is required, the dial is replaced by the existing Check this wallet status and Check wallet action inside the card. Press only brightens the handle ring; there is no rotation or new motion.

At the 393×852 reference, the card is at (17,108), 360×494, with43-point corners and the254-point dial at (71,228). The tiles start at y621, are at least134 high, and have an11-point gap. Normal states use the draft's instrument-card geometry. Width below360, height below747 or text scale above105% uses a190-point dial and stacked tiles. Attention events do not alter this geometry; they use a floating sheet. Long content and scaled text scroll as one page, with an8-point upper fade and24-point lower fade only when more content follows. The top cog is immediately reachable on entry; returning to it after deliberate page scrolling requires scrolling back.

The card uses the supplied filtered dial artwork and dark gradient; the page follows Theme. Every event retains its existing trigger, priority, wording and actions in the one-time sheet above Home, without a persistent notice slot. The selected network follows the tiles with its existing caution role on Testnet. A passphrase badge is visible once and included once in the account control's spoken label. Busy actions remain disabled; a running wallet check retains its existing progress indicator. The first-run overlay dismisses without scanning, excludes the covered page from touch, focus and semantics, and uses light status icons over black. Setup-completed status alone does not choose compact layout; attention notices defer the overlay without consuming it.

The supplied exports come from the approved Figma draft "Vault Setup" in Vizor Design System. Appearance contains Theme only; Home image preferences remain neither read, migrated nor deleted. Custody, QR and app-icon contracts stay unchanged.

## Multi-wallet entry and completion


Restore keeps wallet-start entry inside the existing native recovery window,
after the verified 24-word check and before Set/Confirm PIN. Default unknown,
month/year and exact block height use the approved BD restore boards and copy.
Back shows the same read-only words; editing invalidates the exact old draft
and its choice while preserving setup admission. PIN Back returns to this
choice within the original committer/deadline. Create/dice skip the new step.
The same-window 140 ms body change and A8 native covers/first-frame/rendered ACK
apply; concealment, ownership and cleanup never wait for motion. Month is
disabled when the device has no valid month at or after 2018-10. Invalid input
keeps Continue disabled without adding new copy.

Connect follows the approved D57 phone groups and order: choose Vault on the
other phone, show QR on this phone, confirm account/network on the other phone,
then confirm the supplied wallet start (or existing manual guidance if absent).
A matching actual QR receipt permits month plus `Shared as block {height}`;
otherwise a present height uses the approved numeric line. These secondary
lines wrap at large text without ellipsizing the number. The existing plate,
quiet zone, timer, and private-page transition contracts remain unchanged.

Use the approved native six-digit keypad for an occupied store; an empty store
keeps Welcome without an unlock action. The locked keypad has no setup link or
route. Adding a wallet is available only from an opened wallet through Settings
**Add another wallet**. This opens Welcome without locking; Back keeps Settings.
Welcome Create/Restore checks capacity, then raises the native ground cover and
transfers the exact selected session into one-use post-lock setup authority.
Retire the old wallet Navigator beneath that cover; uncover only after the
matching Prepare/restore or safe closed frame, using the approved native entry
motion. No keypad or previous-wallet frame appears between these stages.
Prepare/Protection have no new timeout. Cancelling native recovery revokes the
intent and returns to numeric entry; adding again requires unlocking.
Settings also adds **Change passcode** and **Lock wallet**,
with **Remove this wallet** as the selected-slot action. Native keypad headers
remain centered with equal leading/trailing space when Back is absent.
Change-passcode presentation remains unavailable until uncertain-result copy is
approved; native mutation readiness does not authorize provisional UI copy.
Wallet-specific names and avatars clear immediately on Lock and are loaded only
after confirmed entry. App-wide appearance preferences are unchanged.

Exact removal uses the plain **Wallet removed** status and **Close Vizor Vault
and open it again.** body, without Back, actions, or remaining-slot information.
Full capacity uses **Cannot add a wallet** and the approved five-wallet
explanation with Done/back returning to Settings when the early check kept the
source open, or to numeric entry after the setup intent locked it. These screens use existing
Vault status-title sizing, edge fades, tokens and accessible controls.

### Multi-wallet passcode presentation

The native wallet PIN replaces all OS authentication in wallet flows. Setup
keeps its words across mere inactive/Control Center presentation; actual
background, phone lock and capture retain their existing discard/cover rules.
Signing and phrase viewing use the approved **Enter this wallet’s passcode**
keypad, mismatch and shared-delay copy. Complete six-digit submission is the
attempt boundary; opening/closing without submission costs no attempt. Other
wallet PINs never switch the active wallet while approving an action. Settings
Protected by and its explanation remain held for copy approval. No substitute
value, hidden OS-auth path or compatibility shim is part of this design.


The centered PIN header uses Geist Medium 15/20 and wraps at large text.
Prompts use Young Serif 40 with lining figures and -1.35 tracking. The iOS
line box fits the selected font's full ascent and descent, and the first ink
sits at least 16 points below the header. Android uses a nominal 40-point line
box. Detail uses Geist Medium 16/25 and fits a 330-point column. The copy block grows
with the selected purpose and reserves the larger of the set and confirmation
blocks during setup. Six rotated radius-3 marks occupy 30-point slots with
2-point gaps. Feedback uses Geist Medium 16/20 in warning ink below the marks
and grows beyond the reserved first line. The PIN body scrolls with edge fades.
The keypad uses 80-point raised circles with 16-point gaps and stays 24 points
above the safe area. The bottom-left position is empty. The unfilled delete
key retains its glyph. Press feedback starts on touch-down.

### Setup introduction

Create and Import both show **How Vizor Vault works**, then Prepare, before the
existing protection check and native recovery entry. The introduction uses the
exported wallet icon, offline/online badges and arrows; the blank Vault app icon
is intentional. Informational reading text uses Geist16/25 and section titles
Geist18/26. SetupPage keeps the shared top bar and a fixed action dock outside
its edge-faded scrollable content. SetupButton uses the migrated50-point minimum
and one identified semantics owner for label, enabled state, focus and tap; the
shared button retains pointer/keyboard activation. Large text grows and scrolls
without clipping.
These presentation steps do not claim setup authority or change native admission.

Prepare uses three32-point advice marks: screen-lock configuration is observed,
while OS-update and paper checks are local tap acknowledgements only. Its dark
offline card has tappable50-point radio controls. Only observed On/Off states
are named; unknown radios have no state label. Android derives Cellular Off
only from airplane mode On. iPhone retains unknown state and shows the approved
Control Center instruction. These checks never gate key protection or setup.

The device-readiness screen displays the existing capability probe with a234-point
ring and centered Geist18/26 status; at large text the circle grows within the page width so every word stays whole. It introduces no scoring, extra probe or
timeout. Reduced motion keeps a static quarter ring. The result is presented only
after that same native probe settles.


The readiness result has no numeric score. **Device protected** alone decides
pass/fail from the current capability result; connection rows are advice. Not ready and an On value on Prepare include the warning glyph in their caution ink; color alone is not their status.
The half-ring shows the share of four confirmed-fine rows (or a short caution
segment on failure), with Good/Not ready in the corresponding accessible ink. The status label follows below the arc rather than overlapping its caps, and may grow with text.
The full observed protection name stacks under its label when necessary; no
verified value is shrunk or truncated. Check again refreshes both the same
capability probe and connection observations; existing Details and Other options
remain reachable. Create Wallet/Import Wallet retain native admission checks.


After the existing native setup and opened-inventory proof, **Vault is ready**
replaces the former Home setup-completed notice. By user decision, it has no
Back action and no route to the already committed setup steps. Open my vault enters Home and shows
the existing first-wallet introduction when eligible. The exported184-point
shield-circle composition and two SetupAdviceRow blocks use approved text;
Open my vault uses the shared button with its chevron after the label. This
screen adds no read, persistence or claim of new custody authority.


Connect Vizor Wallet uses the draft's three phone groups. Its primary reveal
control is a50-point button, with the same selected-wallet/viewing, busy,
acknowledgement and native lifetime/capture guards as the former slide. Task X
still closes account disclosure. Actual account/network scope and the existing
viewing-access warning remain visible; existing capability/how-to details remain
reachable under Details. The Details identifier belongs to its single labelled, actionable button semantics; How to connect has a distinct row identifier. Connect puts the complete existing viewing-access warning before its phone steps, readable above the reveal button without scrolling at ordinary text. Reveal failure feedback is next to the fixed button; larger text and the remaining steps can scroll. A birth-month instruction is shown only for a known
month on Mainnet outside hidden context. Height-only and unknown start values
omit that instruction instead of inventing a month.


Vault QR Code keeps actual native QR frames, square modules, a20-point quiet
zone, unchanged lease/capture/auto-close and rendered-visible/hidden receipts.
The draft plate caps at313points and shrinks with the viewport; multipart
controls are retained. The existing timed caption sits8points directly below the QR/control card, before account scope and caution text. Real account/network scope
stays complete. Birthdate shows only a confirmed native-receipt-matching month
on Mainnet outside hidden context. Otherwise the same slot shows the existing
wallet-start summary: its verified native height, original-date advice or
unknown-start advice, preserving Testnet and hidden-wallet context rules.
Never borrow an unverified preview or a base-wallet month for hidden context.
The approved viewing-access caution remains below the code. Large text scrolls
above the fixed Done dock, with no QR matrix animation.

The setup phone illustrations retain their exported app-icon grounds (wallet `#B90A4A`, Vault `#3A3A3A`) in either appearance. Exchange arrows point in opposite directions and sit below the offline phone icon. These artwork fills are not text roles.

Prepare's app-opened Android Settings visit preserves only the public first-wallet page and manual advice checks while the verified store is empty, with no private owner or addition ticket. Native full Lock and retirement still run; its rendered public successor is acknowledged through the existing frame barrier. The visit ends on return and native retirement-frame acknowledgement. Failed opens, Back, detached/route replacement and private work do not retain the visit. Added-wallet visits keep the existing retirement to the keypad and require starting addition again. Connection and screen-lock advice re-read on resume.

The first-wallet Home introduction waits for attention sheets, busy work and unavailable access. Its pending presentation is process-only, survives backgrounding on Vault is ready and is consumed by the introduction's deliberate dismissal; it grants no wallet access and is not persisted across process termination. An exposure action acknowledges its exact message only after the recovery guide opens. Re-reading the same recovery cause is not a new occurrence. A retiring sheet resolves only its own routes after their first builder, including departure in the push/build frame.

During a pending public readiness probe, Back and the iOS edge gesture can leave the result for Prepare and How it works. Forward controls that cannot act until the probe finishes, including Welcome setup actions and Prepare connection controls, show a disabled state and expose disabled semantics. Cancelling native Import returns to the readiness result only after its drained cleanup observation still permits setup; a fault or unexpected occupied store stays blocked.
