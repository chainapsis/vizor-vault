---
version: alpha
name: Vizor Vault
description: The interface for an offline signer on iOS and Android.
colors:
  canvas: "#F7F7F7"
  surface: "#FFFFFF"
  surface-sunken: "#EBEBEB"
  surface-pressed: "#E1E1E1"
  ink: "#141818"
  ink-secondary: "#626767"
  ink-tertiary: "#858686"
  hairline: "#E1E1E1"
  dark-card: "#2E3232"
  on-dark-card: "#FFFFFF"
  primary: "#2E3232"
  primary-pressed: "#862D4E"
  on-primary: "#EBEBEB"
  on-primary-pressed: "#F7F7F7"
  accent: "#A83861"
  accent-ink: "#A83861"
  accent-soft: "#F6EBEF"
  ok: "#007F49"
  ok-soft: "#3BD38B26"
  warn: "#EDB54A"
  warn-ink: "#845B15"
  on-warn: "#141818"
  warn-soft: "#FBF1D6"
  danger: "#AB40BF"
  danger-soft: "#F6ECF9"
  danger-ink: "#772E89"
  information-accent: "#A83861"
  destructive-button-fill: "#772E89"
  destructive-button-pressed-fill: "#5E2673"
  on-destructive-button: "#E6C5EC"
  destructive-focus: "#9338A7"
  camera-verifying-scrim: "#000000B3"
typography:
  display-large: {fontFamily: Young Serif, fontSize: 48px, lineHeight: 52px, fontWeight: 500, letterSpacing: -1px}
  display: {fontFamily: Young Serif, fontSize: 36px, lineHeight: 40px, fontWeight: 500, letterSpacing: -0.7px}
  display-small: {fontFamily: Young Serif, fontSize: 30px, lineHeight: 36px, fontWeight: 500, letterSpacing: -0.45px}
  title: {fontFamily: system-ui, fontSize: 30px, lineHeight: 36px, fontWeight: 700, letterSpacing: -0.6px}
  title2: {fontFamily: system-ui, fontSize: 22px, lineHeight: 28px, fontWeight: 600, letterSpacing: -0.35px}
  headline: {fontFamily: system-ui, fontSize: 17px, lineHeight: 22px, fontWeight: 600, letterSpacing: -0.41px}
  body: {fontFamily: system-ui, fontSize: 17px, lineHeight: 24px, fontWeight: 400, letterSpacing: -0.41px}
  callout: {fontFamily: system-ui, fontSize: 16px, lineHeight: 22px, fontWeight: 400, letterSpacing: -0.31px}
  footnote: {fontFamily: system-ui, fontSize: 16px, lineHeight: 21px, fontWeight: 500, letterSpacing: -0.31px}
  caption: {fontFamily: system-ui, fontSize: 16px, lineHeight: 21px, fontWeight: 500, letterSpacing: -0.31px}
  word: {fontFamily: system-ui, fontSize: 17px, lineHeight: 22px, fontWeight: 500, letterSpacing: -0.2px}
  keypad: {fontFamily: system-ui, fontSize: 28px, lineHeight: 28px, fontWeight: 700, letterSpacing: 0px}
rounded:
  card: 24px
  row: 16px
  chip: 10px
spacing:
  xxs: 4px
  xs: 8px
  sm: 12px
  md: 16px
  lg: 24px
  xl: 32px
  xxl: 48px
  page: 24px
components:
  primary-button:
    height: 54px
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    typography: "{typography.headline}"
  primary-button-pressed: {backgroundColor: "{colors.primary-pressed}", textColor: "{colors.on-primary-pressed}"}
  secondary-button: {backgroundColor: "{colors.surface-sunken}", textColor: "{colors.ink}"}
  secondary-button-pressed: {backgroundColor: "{colors.surface-pressed}", textColor: "{colors.ink}"}
  button-disabled: {backgroundColor: "{colors.surface-sunken}", textColor: "{colors.ink-secondary}"}
  grouped-page: {backgroundColor: "{colors.canvas}"}
  group-card: {backgroundColor: "{colors.surface}", rounded: "{rounded.card}"}
  settings-row-pressed: {backgroundColor: "{colors.surface-sunken}"}
  name-card: {backgroundColor: "{colors.dark-card}", textColor: "{colors.on-dark-card}"}
  result-positive: {backgroundColor: "{colors.ok-soft}", height: 72px, width: 72px}
  result-caution: {backgroundColor: "{colors.warn}", height: 72px, width: 72px}
  result-danger: {backgroundColor: "{colors.danger-soft}", height: 72px, width: 72px}
  result-neutral: {backgroundColor: "{colors.surface-sunken}", height: 72px, width: 72px}
  group-divider: {backgroundColor: "{colors.hairline}", height: 0.5px}
---

# Vizor Vault

## Overview

Vizor Vault creates and opens local vaults, verifies requests presented by
Vizor Wallet, and displays responses as QR codes. This document specifies the
shared design tokens, components and motion. The checked-in app is the
authority for exact copy, state conditions and route behavior. [App source](app/)

Shared screens are routed by the product shell. Read exact labels in the
screen source and shared copy, including the native string resources for PIN
and secret passphrase screens. [Product shell](app/lib/app/product_shell.dart),
[shared copy](app/lib/core/copy/), [iOS strings](app/ios/Runner/Localizable.xcstrings),
[Android strings](app/android/app/src/main/res/values/strings.xml)

Use the product contracts for verified facts, custody and QR behavior.
[Architecture](docs/ARCHITECTURE.md), [Security](docs/SECURITY.md),
[QR transport](docs/QR_TRANSPORT.md)

## Colors

`VaultColors` in `app/lib/core/design/theme/tokens.dart` owns Flutter's color
roles. Flutter's Material `ColorScheme` is derived from it: `error` uses
`danger` and `tertiary` uses `ok`, with no separate Flutter Material palette.
Operational `dangerInk`, `informationAccent`, destructive-button finishes and
focus ink, and `cameraVerifyingScrim` retain the app's existing values. Their
exact light values are in the front matter and dark values in the table below.
These are app-specific roles; light `informationAccent` reuses the prototype's
`VizorCrimson.p300Light`, also used by `accent` and `accentInk`. The other retained
values do not equal a complete prototype color token. Light `dangerInk` shares
the app's `destructiveButtonFill` value. `destructiveFocus` shares the RGB of
light `dangerWash`, but is opaque rather than its alpha tint. Eight-digit
front-matter and table values use `#RRGGBBAA`: `cameraVerifyingScrim` is
`#000000B3`, the same color as Dart's `Color(0xB3000000)`, in both themes.

The native error roles in
[iOS NativeSecretPresentation.swift](app/ios/Runner/NativeSecretPresentation.swift)
and [Android NativeVizorPresentation.kt](app/android/app/src/main/kotlin/com/keplr/vizor/vault/NativeVizorPresentation.kt)
still use `#963E49` in light mode and `#ED9FA7` in dark mode. This Flutter color
unification does not change those native definitions.

Use the semantic role for its surface and state. Grouped pages lift cards off
the page ground. Recessed wells hold secondary controls or exact values.
Primary actions use the primary fill and on-primary ink. On press, use the
crimson fill and on-primary-pressed ink. Accent highlights guidance such as
the secret passphrase protection badge. Pair status colors with an icon or
explicit status text. Use the dedicated danger role for PIN errors, wait
states and vault removal. Draw QR modules in black on a light plate: white in
light mode and #EBEBEB in dark mode, so the plate doesn't glare on a dark page.

## Themes

The app follows the system appearance in Flutter and native screens. It has no
app-specific theme preference or Settings theme control.

Front matter gives the light values. The table gives the corresponding dark
values. Match system bar content to the displayed surface, including native
overlays and pages without an app bar.

| Role | Dark value | Role | Dark value |
| --- | --- | --- | --- |
| Canvas | `#1B1F1F` | Grouped page (canvas) | `#1B1F1F` |
| Surface | `#232828` | Group card (surface) | `#232828` |
| Sunken surface | `#2D3232` | Pressed surface | `#393E3E` |
| Primary ink | `#FFFFFF` | Pressed Settings row (sunken surface) | `#2D3232` |
| Secondary ink | `#A3A4A4` | Tertiary ink | `#858686` |
| Hairline | `#2D3232` | Dark card | `#393E3E` |
| On dark card | `#F7F7F7` | Primary fill | `#F7F7F7` |
| On primary | `#1B1F1F` | Pressed primary fill | `#862D4E` |
| On pressed primary | `#F7F7F7` | Accent | `#C4476F` |
| Accent ink | `#CF92A8` | Soft accent | `#32111D` |
| Positive | `#3BD38B` | Soft positive | `#0DC87D26` |
| Caution fill | `#F0BF5E` | Caution ink | `#EFC66E` |
| On caution | `#141818` | Soft caution | `#3A2E12` |
| Danger | `#C06ECE` | Soft danger | `#2F133A` |
| Danger ink | `#C48AD4` | Information accent | `#D9718F` |
| Destructive button fill | `#772E89` | Pressed destructive button fill | `#5E2673` |
| On destructive button | `#E6C5EC` | Destructive focus | `#9338A7` |
| Camera verifying scrim | `#000000B3` | | |

Use the canvas for the launch surface on both platforms (`#F7F7F7` in light
appearance and `#1B1F1F` in dark). iOS uses `VaultLaunchGround` in the launch
storyboard. Android uses `vault_launch_ground` for the launch drawable, the
Android 12+ system splash background and the window behind Flutter. The
Android adaptive launcher icon uses a fixed `#151515` background behind its mark.
Both launch surfaces show the privacy cover's own mark: the 88-point tile with
20-point corners, centered in the window. The launch screen, the native cover and
Flutter's waiting page must look the same, because they fade over each other. The
cover leaves only after Flutter can paint that mark. A PIN page concealed by the
cover comes back without replaying its entrance.
Android keeps its system starting window until the initial inventory observation
and the existing privacy-cover release, with a three-second upper bound. Flutter's
opaque SurfaceView continues rendering beneath this first-draw hold. Fault guidance,
pause and destruction end only the draw hold; they never release the privacy cover.
After the first draw, ordinary foreground return uses the existing cover normally.

## Typography

Use Young Serif Medium for the display roles. Use SF Pro on iOS and Roboto on
Android for the system roles. On iOS the Flutter scale uses the system Display
face for title, title2 and keypad, and the system Text face for headlines,
body and supporting text. Use display for brand moments, title for screen
headings paired with setup progress or an illustration, and title2 for result
and card headings. Ordinary tasks use headline in the navigation bar. Headline
is the action and emphasis role. Body is the reading role. Callout, footnote and caption are the
supporting roles at a base size of 16. The Material bodyLarge and bodyMedium
slots use the same 17/24 reading role; bodySmall uses the 16/22 callout. Native secret surfaces match the size roles
with the platform's font scaling. Preserve semantic system weights, including
600; Android font resolution is determined by the actual OS catalog.

Use tabular figures for the keypad, supporting counters and amounts that need
to align. Give addresses, voting keys and other exact values a
fixed-width treatment. Full addresses use Menlo Bold at 17/24 with Courier and
monospace system fallbacks and 0.2-point tracking. Show a full address as one
wrapping string in one shade, without groups or added spaces, and have screen
readers read the same string. Shorten an address only in a
summary with the full verified address available in the flow. Preserve verified amount precision.
Allow display titles to wrap at word boundaries and leave room for the full
glyph height. Keep words, controls and explanations readable at large text.
Balanced public copy must not narrow a line below its widest word or a
nonbreaking product-name group that fits the available width. Native
tracking uses logical points, including at enlarged system text sizes; convert
to Android em units using the final rendered font size.

## Layout

The spacing scale follows an 8-point grid with a 4-point half step and 24-point
page insets. Measurements use logical points or density-independent units.
Keep content inside system safe areas. The shared step scaffold centres the
heading and places its action in a 52-point top bar with a leading control.
A page may put one secondary action at the end of that bar as a round icon
button matching Close, with the action's name as its accessible label.
Setup progress occupies the centre of that bar when present. Without progress,
a hero or a custom body, place the title there in 17/22 semibold system type
and omit the duplicate body title. Allow the bar to grow for large text so
the full title remains readable. Measure and render it with the same full
system text scale. Use a single
navigation action. A chevron goes back and an X cancels a task. A native-owned
flow may supply its public control and leading/trailing placement independently
of its existing callback, identifier, accessibility label and enabled fence.
Android Back and the iOS edge gesture use the screen's same action and availability.

Clip the body viewport below the measured top bar, including the status-bar
inset, so scrolling content never paints behind its pinned title or controls.
Use a smooth 12-point fade inside that viewport; resting content begins
16 points below the bar. Preserve overflow scrolling at full text scale. The
action dock reserves its controls and 12 points between actions. Android's resting
bottom padding is the greater of the bottom safe-area inset plus 16 points or
16 points; iOS retains the greater of its inset or 16 points. A 32-point bottom fade precedes the dock. Fixed
actions remain legible and reachable while content moves. The scaffold resizes
above the reported keyboard; its full-width dock follows it, with the last
action 12 points above a raised keyboard, matching Vizor's mobile footer.
Without a dock, StepScaffold's Android scroll content ends with the greater of
40 points or the navigation-bar inset plus 16 points. Its iOS and docked content
retain 40 points. Undocked Android result pages use the same clearance;
iOS result assurance gaps retain their existing spacing.
Independent undocked lists use the same clearance unless their enclosing
SafeArea already reserves the navigation inset.
Interpolate the dock's bottom inset from its resting safe-area value to 12
using the same keyboard progress as the password components. A per-screen
`dockHorizontalPadding` override passes through every action and the shared
dismiss wrapper; full-bleed rows may use zero without an extra reservation.
At rest the dock
uses that platform's resting padding, shared with credential viewport prediction
and PIN layout. The body stays
above the dock and, when needed, the iOS dismiss control's 48-point height and
16-point gap. A shared outside-tap action unfocuses editable input on touch
as well as pointer devices; composite input regions preserve their hit groups
without consuming navigation or submit actions.
When revealing a focused form and its guidance, keep the complete heading in
view when it fits. Otherwise scroll the complete heading beyond the pinned
header rather than leaving a partially clipped line.
Use the compact layout where needed and preserve the reading order when
columns or rows stack.

VaultTaskMinimum reserves 272 points of width for a standard task. Add the
scaled height of the visible content to the fixed controls, normally a
52-point bar and a 74-point action dock. Scale the content once as a unit.

Measure the usable window before a scaffold consumes insets. Count overlapping
keyboard and safe-area insets once. Separate regions at hinges and half-open
creases, then avoid cutouts. A flat crease with no thickness leaves one region.
Use a compact frame below 600 points of usable width. Centre wider single
frames and cap each frame at 680 points including the page insets.

Consider a companion only for content the current task already shows. Require
at least 840 usable points across the window, excluding any vertical hinge.
Allow a 24-point gap including the physical separation. Each pane needs at
least 360 points after page insets and enough space for its measured content
and controls at the current text scale. Stack across a horizontal hinge only
when both regions fit. Otherwise keep the task in one clear region. Preserve
the same task and focus as the window changes.

When a hinge or half-open fold leaves a second clear pane unused, centre a
static, subdued Vault mark in that pane. Match the task canvas and keep the
mark out of hit testing and accessibility. Leave gutters, cutouts and occupied
companion panes clear of decoration.

## Elevation & Depth

Light raised surfaces have four soft `#1418180D` shadow layers. Their
vertical offsets are 0, 2, 1 and 0 points, with blur radii of 1, 4, 2 and 1.
Dark surfaces use the raised fill for separation.

## Shapes

Use continuous corners on shared cards and wells. Cards use 24 points, rows
16 and chips 10. Main actions use capsules. A round Back or
Close is a raised 40-point circle inside a 48-point target, with sunken
pressed fill. Disabled task cancellation remains unavailable. Grouped lists use 0.5-point
hairlines inset from the leading content. The outlined input uses a 16-point
radius and a 3-point stroke.

## Components

- **Pending work.** Use a brief action caption in a disabled control, including
  **Unlocking…**, **Opening…** and **Saving…**. Keep its resting dimensions.
  Indeterminate waits have no spinner or replacement animated loader. Existing
  status text may carry the feedback. A changing toggle dims to 55% over 140 ms
  while keeping its committed value and input fence. Other fenced controls
  retain their idle paint. Pending checklist rows use a still clock and **Checking…** on
  the right; the preparation hero uses the same still clock. Keep intentional
  status surfaces visibly complete. Scan bars represent measured progress and
  remain unchanged.
- **Public entry surface.** Waiting and lock-failure guidance use a full opaque
  themed canvas, public status semantics and blocked input/Back. The waiting
  mark is56pt with28pt to the brand heading. Guidance uses16/24 body with32pt
  side clearance; both keep a520pt readable width and scroll at full text scale.
  This component owns no secret, native operation, cover release or Home proof.
- **Toast (C25).** Use the single wallet-owned `VaultToastHost` and
  `showVaultToast` entry point for the approved fixed catalog of completed
  changes, unexpected interruptions and actionable failures. A deliberate
  cancellation with no result returns quietly after its existing native cleanup
  and context checks; do not replace the removed toast with an inline warning.
  Hidden-vault opening/closing and deliberate recovery-word hiding are also
  quiet. Keep the vault unlock credential-change completion notice.
  A new notice replaces the current one;
  there is no queue, action or Close button. Tapping the notice dismisses it.
  Keep safety, exposure, uncertain cleanup and retry guidance on their page.
  The content-sized solid capsule is at most viewport minus 32 points or
  420 points wide, with a 44-point minimum height, 12-point corners, horizontal
  padding 12, vertical padding 8 and an 8-point icon gap. Use a 20-point filled
  check or warning, callout 16/22, and at most two visible lines. Neutral uses
  ink fill with canvas foreground at weight 500; failure uses danger fill with
  canvas foreground at weight 400. Do not add a shadow. Place it 8 points below
  the measured current header, including its top inset; without a header use
  the larger of 32 points and safe top plus 8. Reserve the Dock's measured
  bounds. Suppress the notice on sheets, camera, QR and native secret screens.
  Enter with one-height upward-origin slide and opacity over 350 ms, exit over
  200 ms with the shared ease-out, reversing from current progress; Reduce
  Motion uses a 180 ms fade. Keep it fully visible for at least 4 seconds after
  entry, honoring Android's accessibility reading-time recommendation. Announce
  the full catalog text as a polite live region without changing focus; the
  icon is decorative. Retire on lock, background, page or wallet change. A
  result covered by a native presenter may appear once after a valid return
  to the same context. This feedback never acknowledges a safety state or
  extends a native owner's lifetime.
- **Button.** The shared capsule has a 54-point minimum height. Extend the
  height when the label wraps. Secondary uses the sunken surface and pressed
  surface. Plain uses a clear ground and sunken pressed fill. Disabled uses
  the sunken surface and secondary ink, with activation removed. Fill, text
  and icon colors share one 120 ms ease-out interpolation on press and
  release; preserve the palette endpoints.
  A temporary busy action may retain its resting paint while removing
  pointer, keyboard and accessibility activation.
  Give each Pressable its own semantics boundary so its label and action do
  not become a page or sheet action. Preserve the visible name, identifier,
  enabled/tap state, checked/selected role and enclosing MergeSemantics group.
  A choice group may pass an owned focus node to Pressable for keyboard
  traversal while retaining the shared focus highlight and activation.
  An asynchronous public-setting save may keep that node focusable while
  pointer, keyboard and accessibility activation remain disabled.
  Pass checkbox identifiers into ConfirmRow so its name, checked state and
  action share the identified node; preserve separate screen/content owners.
- **Grouped rows.** Use a leading section label, a grouped card and dividers
  between rows. Settings rows are at least 60 points tall. Separate the
  label, value and trailing navigation or status control. Use an ink check
  for the selected network and a filled check for a ticked confirmation.
  Prepare status rows reserve the pending value width after a reading resolves,
  so a shorter result does not rewrap its label or shift the following rows.
  Expose selection and disabled state to assistive technology. Keep a
  visible focus ring for enabled keyboard-operated controls. Press over the
  shared 120 ms ease-out. Finish a released press fill while its Settings route
  is offstage so returning never resumes that feedback. On a pressed Settings
  removal row use the existing
  danger-glint ink (#2F133A light / #F6ECF9 dark); use primary ink for the
  pressed Offline value. Against the sunken fill, these pairs are respectively
  13.81/11.33 and 15.01/13.01 to one; ordinary resting roles remain.
- **Unavailable Settings rows.** Restrictions remain authoritative, but a restricted
  selection uses ordinary ink, icons and chevrons. Tapping profile, recovery,
  Unlock method, Ask before signing, Testnet or Remove opens the
  same neutral sheet: Not available in this vault / This option can't be used in
  the current vault. / Done. Keep connection and capacity restrictions distinct.
  Keep the existing method icon in both contexts. Omit the right-hand value
  and its spoken equivalent for restricted Unlock method rows. Ask before signing
  and Security log have no right-hand values. Testnet keeps its visible on/off control in every vault.
- **Vault display identity.** Every vault uses its own name, short ID and picture
  in the same positions. For extra-word selections, follow the
  [hidden-vault presentation rules](docs/SECURITY.md#accepted-hidden-vault-presentation-differences).
  A base vault preserves its editable name and
  chosen picture; its default picture and every short ID come from the selected
  public account projection. Show uppercase hex as XXXX XXXX, using callout
  16/22, secondary ink and tabular figures. Identity fact values use the existing
  callout 16/22 at weight 500 on Account QR, address results and signing details,
  with the ID beneath the name. Inside review cards the name inherits the
  sibling value style; the secondary ID remains below, and the label centers
  on the two-line value as in Round details. Payment amount heroes have no
  account caption or ID; Transaction details owns that identity.
  Home uses the existing 40 picture, 12 name gap and 2 name-to-ID gap. Settings
  uses its existing profile geometry and a chevron in every vault.
  VaultIdentityScope carries display text only, has no selection-kind field,
  and grants no authority. Captured modal themes carry the same displayed
  identity; lifecycle and selection bindings still retire stale paint.
  Do not render a mode badge, mode-specific profile subtitle or mode-labelled
  notices. Settings uses Open with extra word and the layers glyph in every
  vault. In an extra-word selection, that row confirms Return to <base name>?
  before invoking the existing close. Use VaultSheet and existing primary and
  secondary buttons. The Remove row has no other-vault footer.
- **Glyphs.** Use filled Material Symbols Rounded for matched shared glyphs.
  Use approved vectors for the brand and unmatched glyphs, including the
  scan flashlight. Store the vectors in `design/icons/` and declare their
  Flutter and native targets in `icons.json`. Give icon-only actions a
  spoken label.
- **Review currency.** Wrap each amount-bearing review in `ReviewCurrency`
  using the verified review or round's frozen network (ZEC on mainnet, TAZ on
  testnet). On separate details routes and sheets, restore the scope for
  inherited amounts or format directly with `network.amount` on that same
  frozen network. Only the display unit is inherited.
  `ReviewActionAmount` reads the nearest scope, and its spoken amount keeps
  the unit. Use the same frozen network for custom accessibility labels and
  approval text built outside the scope.
  Without a scope, `ReviewCurrency.of` falls back to `reviewAmountUnit` from
  the app's current signer network. Reserve that default for non-review
  amounts. It cannot establish the network of a verified request.
- **Result and review.** Result badges distinguish positive, caution, danger
  and neutral outcomes. Pair the icon ink and fill from the same status role.
  A caller may supply an outcome glyph while retaining that role's palette;
  existing neutral ownership marks keep their own glyph. Full-screen results
  share ResultScaffold and announce their outcome heading. The heading shrinks
  only when a word would otherwise break across lines. VaultResult fixes
  five presentations: retry uses a caution exclamation mark and a filled retry;
  close-only uses a neutral bare i (Material Symbols Rounded info_i, U+F59B) and a filled Close; recovery-blocked uses a
  danger X and the existing admitted recovery action; pre-sign refusal uses a
  neutral bare i, filled Close and the unsigned assurance; non-blocking notice uses
  a small neutral bare i inside a sheet with its header X. Full-page
  variants have no duplicate header X. Secondary actions use quiet text below
  the main action. Typed refusal corrections retain their existing callback
  and availability below Close. System Back keeps the same exit owner.
  Variants never create admission, retries, exits or recovery authority.
  StaticResultScreen frames a fixed badge or close-only result in one task
  pane. Reserve the action dock when a single action is present, even while
  disabled. The caller owns its availability and system Back.
  The unsupported-request-version page retains the Vault lock mark, primary
  How to update, secondary Back to home and its existing header exit. Home
  connection warnings retain their large Wi-Fi illustration, hidden title
  header and existing spacing instead of the notice presentation.
  Preserve success badges, no-action locked/removal results, rich address
  verdicts, setup step returns and inline/camera surfaces. Notice sheets retain
  their existing facts and corrective actions. Lead with the neutral information
  mark, then the centered factual title, body and actions, without a separate
  top title row. Use VaultSpacing.page (24-point) sides, as the design app's
  sheets do, with a 32-point top and 24-point bottom for the scroll body,
  including notices with actions. Do not repeat the sheet title's connection
  state as a separate path line.
  If full-scaled actions consume
  the available height, scroll the body and actions together.
  Elsewhere, show Back only for a real previous step. VaultTextAction supplies
  quiet secondary text actions, including result actions, with 16/22 semibold
  text and at least 54-point targets, growing when
  words wrap. Keep callback, accessibility identifier and busy-state ownership
  in the caller. Both capsule button implementations use the shared 54-point
  minimum and headline role (17/22, semibold); operational pressed, loading and
  focus behavior stays with its existing owner. VaultTextLink shares the
  callout-based textLink role (16/22, semibold, tracking -0.31) across text
  links, dialog actions and QR playback labels. Preserve each caller's target,
  padding, foreground, disabled colors and focus ring.
  The camera Cancel reuses the primary VaultButton under the app's dark theme,
  with its frame width supplied from outside, 54-point minimum height and
  headline label (17/22, semibold). Expanded QR links retain TextButton.icon's gap interpolation
  from 8 to 4 points as text scale rises from 1 to 2.
  VaultCircularButton shares VaultSizing.circularButton (40-point visual)
  across Back, Close, Settings, keyboard Done and icon-only QR/scan controls.
  Keep the existing 48-point targets (44 on the camera overlay), glyph sizes,
  colors, shadows, press ownership and semantics. Transparent controls retain
  their transparent face; PIN keys, status marks and slider thumbs are separate.
  VaultSupportDetails supplies the one support entry: a centered text link with
  the Details for support label and chevron, without a surface.
  On full-page results, VaultSupportActions keeps this link VaultSpacing.md
  (16 points) above the first action, with VaultSpacing.sm between actions.
  Keep page support and actions in this same group rather than separating
  them across the scroll body and dock.
  From a page, the link opens the existing floating sheet, whose fixed header X
  is the only Close. Inside a sheet, it expands the existing details inline,
  with no nested route or copy action: a full-width surfaceSunken box
  (VaultRadius.row corners, VaultSpacing.md inset, VaultSpacing.sm below the
  link, callout in secondary ink) that reveals over VaultMotion.base, with the
  chevron pointing down when closed and up when open (right from a page).
  The chevron sits 1.5 points lower than the label's line center so it
  matches the lowercase middle (Rowan-approved optical alignment). Expose collapsed/expanded state on the
  focusable disclosure button. Notice details stay in the scroll body
  so expanded diagnostics cannot crowd out the actions. Keep the existing text
  styles. Use ScreenCopy.detailsForSupport for both labels. A caller may observe its exact sheet route to retain dismissal
  and retirement ownership. Keep typed causes, retry admission and exit/cleanup
  guards. Recovery instructions use Full recovery steps for both their row and
  sheet title; their support link remains separate.
  Viewing stopped keeps available support details and a single Close action;
  a new recovery-word view starts from Settings.
  Review leads with the amount, its unit on a separate line and 44 points of
  vertical room. Use a separate recipient card, then a 20-point gap before
  memo, fee and total facts. Single one-time payments use Review payment with
  no Experimental tag. Their one-time indication belongs to the existing
  input row in Details, using ReviewInputAddressBadge. Do not invent an input
  address when the parsed review does not provide one. Every review and Details
  screen omits Type rows; titles, pool flow and input badges retain those facts.
  Inline fee and change-address warnings use secondary text ink and align their
  warning-colored small mark with the first text line, including wrapped and
  scaled text. These two warnings appear only
  on the decision review, never in Details. A fact and its warning share one
  card child through ReviewFactWithWarning, so no divider separates them.
  Pool signs use the approved shield-Z
  and dashed-circle-Z geometry.
  A Quantum-Safe (post-quantum) address card is PayeeCard
  with `quantumSafe`: the Quantum-Safe pool sign beside "Quantum-Safe address" in
  primary ink, not the transparent warning ink. Its address and amount are still
  public on chain; the review's info note under the amount says so. The note at
  the end that Vault checks the address at signing appears only for
  Quantum-Safe outputs claimed as this vault's, since signing checks no others.
  The same card and note apply to Quantum-Safe outputs of an ordinary
  payment review. ReviewInputAddressBadge has a Quantum-Safe variant: the
  Quantum-Safe pool sign and "Quantum-Safe address" in primary ink.
  A Quantum-Safe payment to a TEX address is one review and one approval,
  like an ordinary linked-TEX payment. It uses the Send title and approval
  verb, and leads with the amount the recipient gets, the full TEX address
  and “Combined fee”. Its info note says that funds pass through a
  temporary address in this vault and that the payment is public.
  TexPaymentRoute connects Vault funds, the vault's temporary transparent
  address and the full TEX recipient in ordinary and Quantum-Safe payment
  details. Use the same transparent PoolIcon as PayeeCard for both address
  badges. Attach each fee to its leg and show the network fee and total
  leaving once below. Keep the recipient in TEX form. Never label the
  intermediate “Back to you” or add it to the total.
  Collection rows place the pool below the amount.
  A multi-recipient transaction uses Review payment and the recipient-count
  caption. Batch Transaction rows open the shared single-payment review with
  that member's immutable facts and native terminal-change warning flag, then
  its own Transaction details. These pages are read-only and return to the
  summary. Only the batch summary has a signing slider. Before approval, show
  **No expiry** for an unbounded single payment. For a batch, show one row
  saying **1 transaction has no expiry** or **N transactions have no expiry**.
  Omit the row when all transactions expire. Keep individual expiry heights
  and output memos in each transaction's details. A payment
  review shows the recipient memo once. Change memos stay in the output
  list in Details. Recipient pages retain Recipient i of N and their existing
  output-only facts.
  Transaction details is a clear, centered text-and-chevron target of at least
  44 points, including batch reviews, with the shared 24-point gap above it.
  ReviewDetailsEntry.transaction centers “Pools, inputs, outputs, expiry”
  below the label and chevron in the same tap target. Use it for payments,
  transfers, collections, batch members and linked transactions. Delegation
  and Quantum-Safe funds details omit this subtitle because they do not show pools.
  SigningReviewLayout shares the value, tags, warnings, key rows
  and Details regions across payment, collection, special and embedded round
  reviews. ReviewDetailsEntry supplies one 24-point gap after the kind's last
  fact or warning container and retains its existing Details control. The screen
  retains the base full-body scrolling model: the value scrolls with the facts,
  while the header and approval dock remain fixed. Keep
  the existing content padding, bottom fade, request progress and immutable
  approval binding. Memo disclosures
  inherit the same 16-point card inset as their short rows, in both states. The shared
  `SlideToApprove` control is a deliberate action and has an accessible
  alternative. Its normal track and metal knob are 64 points high, edge
  aligned, with the caption centered on the full track. Keep native approval
  admission and one-use binding intact. After cancellation, wait for the
  knob to return to rest before accepting a new slide. Each slide starts
  at zero.
  Preserve full captions at large text by growing the track around the 64-point
  knob. Keep the resting fill covered and restrict the contrasting caption to
  the painted bar. Use the shared 24-point page gutter and safe-area Dock for
  canonical reviews.
  Verified payments and ordered reviews with external destinations retain the
  figure, recipient cards, grouped facts and quiet details entry. Where one
  review lists several recipients, or linked or Quantum-Safe funds need more
  context, each recipient has one card with its full address, amount and memo,
  and public exposure uses the filled caution card. Several transactions show
  one Total fees row; each fee stays in Transaction details. A single
  transaction that pays someone else always shows Change. A single move that
  pays no one else is titled Review internal move. When every
  output is explicitly native-verified as owned by this vault, with no opaque
  outputs, internal and pool moves instead use one card below the figure:
  Stays in, Tx fee and Total leaving. Keep Moves for pool changes and explicitly
  show any owned transparent destination. Mainnet Network, full addresses
  and per-transaction amounts move into the one-tap Transaction details page;
  testnet Network remains on the review. Omit empty Memo rows. Show identical
  memo bytes once on a move summary and separately for each output in
  Transaction details. Preserve non-empty memos, linked-request context,
  connection status, public/cross-pool warnings, high-fee, no-expiry and
  unusual-change warnings, and the existing approval control. Any external or
  unverified output, and voting, keeps its existing presentation. Privacy warnings take precedence
  over a generic within-vault reassurance. Keep arbitrary memo
  data as a data marker, with exact bytes in plain Transaction details rows.
  Keep Signing with and hidden-vault badges in Details, not on review pages.
  Details show the vault name with its Vault ID.
  Request m of n uses the response Signed label's centered headline size and
  weight, with ordinary ink and no check icon. Omit the linked-sequence sentence;
  leave voting labels unchanged. Internal-move figures use 24-point vertical
  padding, keep Total leaving above the normal phone's approval dock, and use
  the shared 24-point gap before Details. Moves labels and tags
  share a vertically centered line until their scaled content cannot fit.
  Separate connection and pool warnings by the normal section gap. Fee and
  unusual-change warnings retain their existing row insets and have
  space above and below.
  Review Moves and Details Pools share native per-member input/output values.
  One pool retains its name without a tap. Several pools on one side use one
  Shielded tag, or a warning-tinted Mixed tag if transparent is present. The
  chevron tag has a 44-point target and an independent screen-reader action;
  it opens the existing floating sheet with From/To pool amounts, without
  computing new totals. Retire that sheet with its bound review.
  Transparent batch-member pages retain their full native facts and whole
  addresses. Human-readable block heights use grouped decimal
  formatting; displayed memo bytes retain their exact source values.
  On approval timeout show the retry message above a reset slider on the
  same review. Conceal review and response QR on inactivity and clear all
  matrices. Restore only [eligible displays](docs/SECURITY.md#auto-lock-and-background-privacy)
  after the cover lifts.
  Use the canonical QR layout for every [signing response](#scan-review-and-response).
- **Round details.** The shared read-only content groups native aggregate/member
  or voting facts with Section and DetailRow. It preserves selected-vault and
  hidden-vault context, native totals, ownership, fee/expiry warnings and voting
  provenance. Its caller owns the immutable review, child lifetime and Back;
  return wording names the actual review or batch-summary parent. Review
  Details opens on opaque ground with a 220 ms incoming reveal and a
  12-point rise. Back, Reduce Motion and loss of ownership cut immediately. Back returns to the same frozen review;
  the exact child route and its facts retire when that review loses ownership.
  The small pool-amount sheet retains its existing presentation and lifetime.
  Recipient and member drill-downs retain their own page navigation. This content
  grants no approval and owns no native request or transaction policy.
  For the compact all-owned move presentation, keep aggregate totals on the
  review, not repeated above the member facts in Details. Show signing
  vault, Network, full owned addresses, per-member amounts, fees and expiry;
  show the offline-height limitation once after the last member. Present verified
  dependency pool, parent and amount directly as Spent from an earlier
  transaction, also for external payments. Give each output its own amount,
  full address and normal row divider; show native shielded-value increase separately from output values.
  Omit zero Change/padding and the Details for support disclosure on these
  pages. Preserve nonempty text/data memos, scheduled/target heights,
  nonstandard input sources, opaque-output count/caveat and voting facts as
  ordinary rows. Remove duplicate summaries and hashes. Error-screen support
  details and all native review/approval facts remain unchanged.
- **QR plate.** Keep the four-module quiet zone and hold the plate geometry
  across density changes. Account and response QR use a 327pt square plate when space
  permits, shrinking toward the canonical compact plate on constrained layouts.
  Its reserved row initially shows **Scan not working?** only. That action
  selects the first coarser level once and replaces the row with Previous,
  Pause/Play and Next icons; Previous and Next pause and wrap. When it fits,
  show a small part label beside the icons and center the complete group by
  its visible drawing/text edges. Reserve the widest tabular part label so
  numbering and Pause/Play do not shift the group. Center wrapped help text. Keep the row
  height stable across this transition, including at large text. Separate the
  plate, control highlight and following metadata by 8pt each. Center visible
  label ink within the highlight using even leading and measured, text-scaled
  SF/Roboto optical adjustments. A response that is still one part after help
  retains the slot without playback controls. Other multipart displays retain
  their visible part and playback controls. Receipt actions and closure or
  expiry messages belong to the owning screen. Shared QR players and playback
  chrome show no countdown.
- **My address QR.** Check an address is the round action at the end of the
  top bar; the dock holds Done. Size the plate from the room left after the
  actual address/owner content and the Rotate row, capped at 312pt; the
  Quantum-Safe page keeps the Rotate row's space. Each page sizes its plate
  around its own address, and that size stays fixed while the pages move. Retain the 200pt compact limit on narrow or larger-text layouts
  and the four-module quiet zone.

### Motion

| Shared token | Duration |
| --- | ---: |
| Press | 120 ms |
| Quick | 180 ms |
| Base | 260 ms |
| Entrance | 420 ms |
| Stagger | 45 ms |
| Settle | 450 ms |
| Loading delay | 300 ms |
| Feedback | 140 ms |
| Disclosure | 200 ms |
| Page | 220 ms |
| Short fade | 160 ms |
| Swap | 240 ms |
| Quiz entry | 280 ms |
| Address page | 300 ms |
| PIN shuffle | 340 ms |
| Toast entry | 350 ms |
| Step progress | 520 ms |
| Scan fade entry / return | 220 / 200 ms |
| Scan presentation wait bound | 440 ms |
| Paper reveal | 1200 ms |

The shared ease-out curve is `(0.23, 1, 0.32, 1)` and the ease-in-out
curve is `(0.77, 0, 0.175, 1)`. The spring uses unit mass, damping ratio
1 and a 0.4 s response. Use Reveal for entrance, Swap for sequential label
changes, Shaker for feedback, Pressable
for press states, and ResultBadge for result animation. Flutter haptics use
the platform HapticFeedback API. StepScaffold can disable heading reveal
separately from content reveal when a frame persists across an in-place update.

ResultBadge keeps a fixed circle: its fill fades over Quick, a transient
1.6-point perimeter draws over Base and fades away by Entrance, and its existing
glyph reveals with Stagger offsets. Checks draw at90–270ms; warning marks at45–225ms;
danger strokes start at45/90ms; neutral dots fade at90/135/180ms for90ms each.
Custom glyphs retain their asset and may fade once. Replacing a moving result
cancels into the new final mark immediately. Reduce Motion and inactivity
settle immediately; rebuilds, resume and disabling Reduce Motion do not replay
the current result. Actions and result delivery never wait for the mark.
Inline WarnMark remains static.

iOS edge Back follows the source's cut-based navigation without a sliding
previous page. Start within the leading 20 pt and commit the existing Back
action on release after 64 pt travel, or a 500 pt/s forward flick with at least
16 pt travel. Releasing toward the edge faster than 100 pt/s cancels. Apply
the same directional rules in RTL and preserve route, input and native cleanup
guards. Gestures never grant readiness or retain an outgoing private surface.

Keep the current waiting surface through native entry and data preparation.
Cold entry keeps the platform launch ground until its native or public
successor is available. Native unlock completion retains callback-free public
chrome after private input and authentication ownership are gone: disabled PIN
dots/keypad or an empty password card with activity inside its disabled primary
button. The opaque privacy cover contains only the existing vault app tile,
88 points square and centered in the whole screen, with a 20-point corner
radius. Keep its existing installation and release conditions, with no status
text or spinner. An admitted biometric step shows
that cover under the real OS prompt and retains it through
success and vault loading. Do not show a separate biometric page or return to
credential entry between success and Home. Cancellation or temporary biometric
failure returns to normal credential entry after native cleanup. Reveal Home or
the public failure only after the matching destination data and existing native
proof are adopted; add no per-route paint acknowledgment. Public replicas never retain editors, secret buffers, keyboard
or authentication callbacks. Do not insert an Opening your wallet page. First My address
entry waits on Home until its native receive result exists; QR visibility still
waits for its own presentation lease. Rotation conceals private pixels
immediately while retaining geometry, then shows the actual result.
Done and Back on Account QR, My address and an address result erase private
pixels at once and return to the page the flow started from in one transition.
Native cleanup finishes behind that page and still blocks new work until it ends;
no page in between is drawn.
On both networks, My address shows a Shielded | Quantum-Safe switch above the plate.
Follow the [Quantum-Safe receive address policy](docs/SECURITY.md#quantum-safe-receive-address).
One read supplies both addresses and both pages stay mounted, so a switch shows
the known address and QR from its first frame, with no blank or loading frame.
The shielded address stays the same until Rotate.
The Quantum-Safe owner row reads "{wallet} · transparent" beside the
Quantum-Safe pool sign, and that page has no rotation: the Rotate row fades out with
the shielded page and keeps its space. The two choices stack
when either label cannot fit on one line; in a row one thumb slides under them over 160 ms.
The plate and details are two pages side by side, Shielded first. A tap on the
switch or a horizontal swipe on the pages moves between them. The pages follow
the finger, and the switch changes when the finger crosses the half or on a
fling. After release they settle over 300 ms on the (0.32, 0.72, 0, 1) curve.
The page being left steps back 6% and half fades as the chosen one comes forward.
Each switch gives one selection haptic; a swipe that returns gives none.
Under Reduce Motion the pages do not follow the finger, and a tap or a
completed swipe switches at once.
On both networks, Connect Vizor Wallet offers **Shielded + Quantum-Safe keys** and
**Shielded only** for both base and hidden vaults. The first choice warns that
Quantum-Safe payments are public on chain.
Follow the [account disclosure policy](docs/SECURITY.md#account-profile-and-disclosure).
An account QR
whose native display reports Quantum-Safe keys shows Shielded and Quantum-Safe
keys pills above its details; one without keys shows none.

After native unlock succeeds, retain the cleared input presentation for at most
15 seconds while adopting destination data. Expiry uses the existing failure
and Retry surface and rejects late adoption. This local presentation limit
neither times input nor changes the native authentication deadline.
When biometric entry has no credential form, use the same logo-only public
surface during admission and destination preparation. Cancellation returns to
the native-admitted PIN/password form; failures retain their existing Retry.
Once checking has crossed an inactive interval, keep that same centered cover
through successful result adoption. Do not return to the keypad or the unlock
heading between the operating-system biometric prompt and Home. Cancellation
returns to a fresh empty credential challenge after normal foreground checks.

An explicit Lock retires wallet data immediately and paints the empty PIN
layout while cleanup and entry admission finish. This public preparation owns
no editor, focus, credential buffer or input capability; only the admitted
challenge enables the keypad. It shares keypad geometry with the live form.
For explicit foreground Lock only, allow at most 100ms for two Flutter frame
boundaries before the native command. Reporting that opaque PIN frame on the
Lock call can avoid installing a transient native logo plate. Timeout, lifecycle,
capture and failure retain the immediate global plate; its appearance and
removal motion are unchanged.
Failure guidance and the app-wide protection handshake keep their precedence.
Closing a hidden vault retains its confirmed public identity with actions
disabled until the base context and presentation have been checked. Bound
post-close adoption to 15 seconds and reject late results after expiry.
Settings remains fully painted at its current scroll offset through extra-word
context opening and closure. The common extra-word row title and ordinary
restricted-row appearance remain unchanged across the transition. The selected
name, ID and picture update under their existing bindings. Private profile
or setting values are replaced immediately under their current bindings;
never crossfade retained hidden data. Credential page entry fades
the complete opaque canvas and header over the still-painted current page in
200 ms with ease-out and a 24-point rise. On return, the emptied page
fades in place over 220 ms. Do not fade the destination underneath on entry
or return. After input retirement, fade an empty public CredentialMethodShape
page out over the fully painted destination: no live form, input, count, focus,
semantics or pointer action survives. Dispose live inputs at their existing
retirement boundary before any exit paint. Suppress destination entrance reveals
during this transition without replaying them when it ends. A changed mounted
destination, privacy cover or inactive lifecycle ends the cosmetic fade
immediately; never retain a replaced destination, including hidden contexts and
Lock. Reduce Motion settles immediately. Unlock entry and return use the same
page motion. Explicit Lock immediately retires private paint behind an opaque
public canvas; its empty PIN entrance shares one presentation clock with the
admitted form, without delaying native Lock or its bounded frame observation.
Unlock method switching and ordinary checking covers retain their existing motion.

Account QR and My address release cleared authorization only when their checked
display is adopted, or their existing close/failure completes. Recovery-word
viewing retains the originating public screen through admission and the first
bounded word payload, then releases authorization at valid word-owner adoption,
not at the end of viewing. Settings keeps its Back control available to cancel
that pending read. Neither path adds a native acknowledgment or read grant.

Credential and biometric changes retain their cleared authorization through
the existing Settings readback. If that mutation crossed inactivity, keep the
centered public cover through readback, including a direct OS biometric prompt
without a credential form. Removal releases only after its exact receipt or
existing failure/cleanup state is adopted. Public readiness never keeps a
native operation or input capability alive.

Retain a setup public stage with its controls disabled while its existing
continuation returns. Before the first word payload is adopted, keep the
preceding backup introduction or exhausted-backup page. Retire word ownership
immediately when continuing to the quiz or closing; retain only constant masks
in the word grid until its successor arrives. Masked cells carry no word
semantics and cannot advance the quiz. These presentation states add no native
acknowledgment or extension of an existing deadline.

Setup admission and completion retain the last public setup page through the
existing native result and inventory adoption; exclude its input and semantics
while it is inert. Never retain a word or quiz owner as that public page. Before
the first quiz choices arrive, keep the already concealed word grid. Between
quiz payloads, wipe choices immediately and keep constant, noninteractive
masks in the same option geometry, without word labels or option action ids.

Cut between pages. Reveal the new content with a fade and upward movement.
When a retained route returns after an opaque page, replay Reveal from above.
Closing a sheet or dialog does not replay it. The entered-word sheet
removes word cells immediately on dismissal with no reverse animation.
Reduce Motion skips scanner card entry and exit and all error shakes.
Credential pages install opaque ground immediately, then reveal content with a
24-point upward movement over 200 ms using ease-out. After input retirement,
return through stationary public ground fading over 220 ms using ease-out;
never reconstruct an outgoing credential form. Keep the existing public shell
mounted while phrase authorization prepares above it.
Late destination adoption does not restart or cut off the public return fade;
privacy, concealment and a newly admitted credential still supersede it.
Keep Settings navigation chrome fully opaque on entry and return, including
About and update pages. Pushed Settings pages install opaque ground immediately
and reveal incoming content over 220 ms with a 12-point rise. Reduce Motion
and Back settle immediately. Reveal Settings content only on its first entry;
returning from a pushed page or switching back does not replay that Reveal.
Stagger separate header, body and action regions when the screen uses them.
Keep the setup canvas opaque and the progress value continuous within the
same setup. Reduce Motion removes travel and stagger, allowing a short fade
or an immediate change.

The first wallet uses the Home introduction alone, without a paper mask.
After the 900 ms key turn, wait 100 ms before the 220 ms scanner entry.
Admit the camera only after the card is opaque. Keep Home still and fully
opaque when Scan opens and closes. Fade the scrim and
card together using ease-in-out on entry and Flutter easeOut on remaining
progress during return. Rebuilding the shell after concealment must not replay
a Home fade; actual Home section switches retain their entrance.
Request and address scanner chrome share one 800 ms entry clock: brackets settle from
1.15 scale over 80–576 ms, the prompt fades and rises 6 points over 260–640 ms,
and safety/Cancel fades and rises 12 points over 320–720 ms. Looking brackets
breathe by 2 percent over 1800 ms each direction; actual reading settles the
breath and closes scale to 0.95 through 260 ms. Reduce Motion fixes geometry. Stop cosmetic clocks when inactive
or offstage; camera geometry and actual verification never wait for them.
Stop capture and acknowledge concealment before the
bounded exit. When a response changes density or closes, clear the old QR
immediately. Keep the empty plate during a short wait. Done dissolves the
empty plate over stationary Home.

### Secret screens

PIN and app-password entry may render in Flutter only under the
[credential-entry security contract](docs/SECURITY.md#flutter-credential-entry),
including its own numeric keypad, obscured password fields and input disposal.
The 24-word display may render in Flutter only under the
[recovery-word display contract](docs/SECURITY.md#flutter-recovery-word-display),
with position-only semantics. The backup quiz uses the same display-word
exception and its platform-specific accessibility rules. Flutter also owns
[recovery-word entry](docs/SECURITY.md#flutter-recovery-word-entry)
and [extra-word entry](docs/SECURITY.md#flutter-extra-word-entry).
Privacy cover/capture handling,
the camera viewport and OS biometric prompts remain native.
An iOS screenshot under a confirmed [screenshot shield](docs/SECURITY.md#ios-screenshot-shield)
keeps the current flow, including secret screens. On ordinary screens it opens
the shared notice sheet with a centered screenshot-off mark, short title and
one sentence, retaining the grabber and X without a generic header. Events
during PIN/password entry or the privacy cover are dropped and never replayed
afterward. Native capture
policy and the sheet's existing Close action remain unchanged.

The shared PIN/password components render through the global credential route;
native code owns admission and authorization. `VaultPinKeypad` emits
digit indices with platform click feedback disabled and static, value-free
semantics. Digit taps use a short ink highlight and a uniform selection haptic;
it never opens system text input. Empty dots use `surfacePressed`; digit keys
retain the shared raised shadow in light mode. Fit PIN keys to both the available
width and the remaining height after the rendered heading and method action,
within 44–76 points. Ordinary 375×812 PIN entry has no vertical overflow;
shorter windows and enlarged text keep scrolling with full-size guidance and
at least 44-point targets. Allow 6 points above and below the scaled digit
line within the width limit (68-point circles for a 56-point line at 200%).
When enlarged unlock content overflows, start with the prompt, dots, four
rows and method switch in view. Keep the logo and title reachable by scrolling
up and preserve the position through edits. PIN layout uses the full safe-area
viewport from its first frame while a previous password keyboard closes; its keys do not resize
or move with that keyboard inset. `VaultSecretTextField` uses a
bounded password input client, obscured by default, with its persistent public
label above the input inside the raised card and a trailing eye/eye-off reveal
button. Use row-radius geometry, the footnote label and body input roles, and a
48-point reveal target with a 22-point glyph. At ordinary text scale the card
keeps its 76-point minimum while the keyboard moves; outer padding remains
16/10/8/7 and input vertical padding remains 4. Enlarged text can grow beyond
that minimum. Masked iOS input uses SF bullets sized to the native secure-entry
dot (approximately 7-point diameter and 10-point advance), inside the same
24-point input line. Revealed input and Android retain the body role. Measure
the displayed style for caret placement and horizontal scrolling. Only focus
or error draws the outline; its constant width keeps the card size stable.
Its platform keyboard configuration stays obscured during deliberate app reveal.
The caret becomes visible immediately after focus, input or selection changes.
Match Flutter's platform caret timing: Android toggles every 500 ms; iOS holds
then fades on a one-second cycle. As with Flutter text fields, Reduce Motion
keeps this editing feedback. Blink updates repaint only the value-free caret,
without rebuilding text or changing semantics. Stop and hide it on blur,
inactive lifecycle, disabled tickers and disposal.
The recovery-word variant paints the current lowercase ASCII prefix visibly,
without an eye control or an accessible value. Bound that prefix to eight
letters; Space or Next accepts an exact dictionary word or a unique completion,
while ambiguous prefixes remain editable. Keep the same input connection when
the public word ordinal changes. Previous removes the last accepted index.
Only an explicit final Continue transfers the 24 indices; retiring the input
clears and seals the field before any asynchronous work.
The app host consumes finite OS `keyboardFrame {startInset,endInset}` geometry
on the keyboard toolbar channel after `attachKeyboardFrame(null)`. Derive one
progress value from the engine's current inset and those endpoints; use it for
body scrolling, spacing and vertical dock geometry, with no independent
animation clock, guessed keyboard height or focus-triggered size switch.
Keep the password card at its 76-point ordinary minimum. Budget every password
form (unlock, current, new and confirmation, setup and signing) against the final
OS-announced keyboard inset with the actual dock and text scale. If the complete
resting group fits, its mark, heading, cards, reserved feedback and rules stay at
identical positions throughout keyboard travel; only the dock follows the IME.
Spend empty trailing space first, then compress the 28-point title gaps toward
12 points. Reuse at most 52 points of empty top-bar space before shrinking the
56-point logo toward 36 points; setup progress keeps its occupied bar. Scroll only the remaining
overflow to keep the focused full card and action visible on constrained windows
or enlarged text. Fade the mark before it reaches the viewport clip.
Single-field forms reserve feedback space. Paired forms omit empty feedback,
keeping confirmation close to the rules and spending blank trailing padding
before compressing visible content. The dock keeps its 4-point action gap.
An error inserts the existing full
guidance and scrolls as needed. Clearing it retains the chosen reveal offset
until focus or viewport geometry changes. Derive both endpoint layouts before
motion, and interpolate from the engine's current inset. Reanchor a changed
endpoint or reversal from the layout already painted, without a second clock,
overshoot or a late correction. Keep a setup heading pinned only when both
endpoints leave room for a complete card. Switching between two fully visible
fields does not move the form. When a setup title cannot remain pinned, scroll
it entirely past the header rather than leaving a clipped line above the card.
Retarget interruption/reversal from current
progress and scroll offset. Apply viewport corrections during layout so the
first painted frame follows the current keyboard inset. Floating/hardware absence
has zero docked inset; Android receives geometry without an iOS check control.
Retarget from the inset already published to the current widget tree, including
stationary frame notifications and a second keyboard endpoint announced during
motion. A future guide endpoint must not jump progress ahead of the engine.
Ordinary focus loss retains the chosen reveal state; submission, route exit,
input retirement, lock and lifecycle interruption still clear and hide it.
PIN feedback never fills an empty dot: retry dots reflect only newly entered
digits. The first accepted PIN or password edit dismisses the form's previous
error message and danger styling; retry dots use normal ink. Focus, reveal,
selection-only updates and rejected or blocked edits leave feedback visible.
A new native rejection restores feedback on a fresh empty form. Dismissing
presentation feedback never changes the native attempt budget or delay gate.
Switching the unlock method clears input-error presentation across subsequent
switches and resume; a fresh native rejection supplies new feedback. A native
delay still blocks entry and method switching until its original wait expires.
Keep the public mark and title elements alive across a method switch so their
animation does not restart. Retire and replace the input form at its existing
input identity; never retain the outgoing input for a crossfade. Construct an
empty public geometry record from its rectangles and static method copy, with
no input controller, value or entered count. Switch the cleared input,
description and actions directly, matching the native method swap; do not add
a second opacity timeline over the OS keyboard movement. Keep one current
input owner and let the layout follow the reported keyboard inset on each
frame. Reduce Motion keeps the same direct replacement.
During a closing IME the PIN heading follows the same progress,
while its keypad keeps the full resting viewport geometry. Preserve the painted
mark width and top at method handoff, including a reversal while the IME closes.
An emptied outgoing page follows the same reported IME back to its public resting
rectangles, with its page-exit displacement applied separately.
During submission, keep the filled PIN-dot shape and disabled keypad geometry.
Password submission keeps an obscured mask of the submitted length, including
after Show, and shows the existing Unlock loader. This is value-free paint after
input retirement, under the [credential-entry contract](docs/SECURITY.md#flutter-credential-entry).
Keep the method-switch action centered with symmetric clearance for the iOS
keyboard-dismiss control, and keep the unlock button centered at full dock width.
The PIN delete control has no raised circle. On iOS, use the exported default-
weight `delete.backward.fill` at its natural 35⅔×29⅓-point extent (28-point
symbol configuration), with platform button press feedback. Android retains
its native 28-point erase vector. Hide the control while the PIN is empty.
The global credential form scrolls the focused label, entire input and reveal
control into the body viewport with at least 12 points above its visible bottom
(the keyboard or action dock)
after focus or viewport changes. If scrolling hides any part of the active
card, the next successful insertion or deletion aligns that card once, 8 points
below the body top with at least 12 points of bottom clearance where it fits.
Leave visible cards, reading, selection and rejected edits undisturbed. Apply
this independently to each password field. Use the reported keyboard inset.
Do not infer system-keyboard visibility from input focus or bypass the inset.
Its purpose-only activation button never advertises a text-field semantics
role: a native text-input proxy can expose live input despite an empty Dart
semantics value. Keep its static public purpose, focus and activation; an optional
`semanticLabel` preserves that purpose when visible copy is shorter. Exclude all input values
in masked, Show and Hide states. Its optional `error` flag
paints the existing danger outline without changing input validation, focus or
ownership. It mounts no EditableText or UndoHistory and disables autofill,
suggestions, personalization, clipboard actions, handwriting or restoration.
Platform replacement edits and focused Backspace/Delete share the same bounded
current value and selection; key repeats never add editing history.
An empty editor starts and clears with a collapsed cursor at zero; publish a
valid selection to the platform before accepting hardware character input.
Tap positions the caret at the finger; long-press dragging moves it without
selection handles or menus. A normal horizontal swipe scrolls the text. Measure
against the painted text, style and scale, retaining one mask dot per UTF-16
unit while snapping caret movement to whole graphemes. iOS spacebar dragging
previews the caret and commits once on release, without accumulated overshoot
at either edge. Revealing or hiding the value preserves its cursor position.
Send an editing state only when it differs from the last platform exchange.
For every purpose, enable password submission only when each submitted field
meets the native password format. Native still compares confirmation and
credentials under the existing attempt policy.
Its route-owned controller transfers bytes once and retires; interrupted entry
requires a fresh controller. Its read-only `rules` record exposes live boolean
format guidance without a credential value. Native admission, validation and
cleanup remain the route owner's responsibility. Extra-word input reuses the
value-excluded field with Unicode/raw-byte bounds.

Extra-word fields require exact raw confirmation equality before Open or keyboard
Done can submit. Rust retains authoritative normalization and validation.
Fields set `showPasswordSuggestions: false` independently of
`showKeyboardDismissAction`, which remains enabled. On iOS, attach the
obscured input client, prepare its public `oneTimeCode` content type, and only
then show the keyboard; Flutter autofill remains disabled. This suppresses
the Passwords bar while retaining the shared Done control. Open uses the same
shared dismiss dock as the password action.
A late preparation cannot show a
retired, unfocused or replaced client. The shared default remains `true` for
app-password entry, preserving its existing keyboard accessories.

On iOS, `VaultKeyboardToolbar` permits a Flutter keyboard-dismiss checkmark only
for focused Flutter password, extra-word or editable text input. Use the OS
keyboard's own progress to reserve 64 points and fade/scale in the check during
opening, and release that space during closing. Do not add a second animation
or wait for the keyboard to settle before changing the action width. The check
becomes tappable only after the positive inset settles at its announced endpoint.
Keep a shown check steady through positive-inset accessory resizes and field
transfers. Hold the largest settled positive viewport inset during that eligible
iOS keyboard session so the footer and check do not dip with a transient shorter
accessory row. Clear that floor on window-size changes, closing, zero inset,
focus exit or inactivity; accept a new settled floor only from keyboard geometry
reported for the current window size;
animation overshoot never sets it. Closing reverses from the current painted
keyboard progress. A dismissal tap blocks further interaction immediately and
keeps that closing geometry until the OS finishes. An opted-out recovery-word
input or inactivity removes the check immediately. Other focus exits also remove
the check. The last
action shares the row with the check; a secondary method switch keeps symmetric
clearance while the primary action above remains full width. Use the app's
raised 40-point round face inside a 48-point target and press feedback, with a 0.5-point outline and
the tall system check's approximately 21×20-point blue ink bounds (`#0088FF`)
drawn with round caps and a 2.7-point stroke, 11 points from the trailing safe edge and 16 points above
the keyboard. Its accessible name is **Done**. Enable pointer and accessibility
actions only when fully shown. It requests Flutter unfocus only, without
submission, validation or reading input. Native code reports keyboard frames and
prepares suppression traits; Flutter owns the check's layout and semantics.
The toolbar publishes this viewport inset to its content; screen layout owns
scrolling and bottom action placement.
Exclude the PIN keypad and read-only word display.

### Unlock method and optional Vault keyboard

Settings → Security → Unlock method groups input preferences under **On this device**.
The Security row shows only the confirmed PIN or Password for the selected vault,
or the loading or retry state. **This vault** keeps the existing Change PIN or
Change password action. **Extra security** keeps the biometric control.

Open the device options on the enrolled method. PIN and Password are mutually
exclusive views of two independent installation preferences. Show one switch at
a time and stack the selectors when the longer label cannot fit. Save each
option immediately without reauthentication. Back discards the view selection.
Viewing another option never changes the credential or its change flow.
Converting an enrolled PIN to a password or vice versa requires a separate
authentication contract across Rust, Android and iOS.

Only the switch changes a preference. Keep the switch position and disable
input while reading. Replace the description with a single live status,
separate from switch semantics. Only an unconfirmed value offers an
underlined **Check again** action with its own focus and a minimum 48-point
target. It reads just that preference. Reconcile a lost write reply with one
read, never a repeated write. If the confirmed value differs from the request,
identify the failed direction. Keep a confirmed value distinct from temporary
behavior when no choice is known.

The PIN view keeps **Shuffle PIN keypad** usable even after a read failure.
With no confirmed choice, the switch reflects the shuffled layout. Changing
it writes the preference directly.

The Password view offers **Vault keyboard for passwords**.
The installation preference defaults on. Wait for a pending read before
opening an editor. If the read fails, use the built-in keyboard for that
prompt without saving a preference. Retry silently on the next password prompt.
Preference changes never replace a live editor. Settings shows the effective
choice and allows an explicit change. PIN, extra words, recovery words and
OS prompts remain independent.

When enabled, keep the existing masked field, caret, reveal, checks and action
dock. Use Next to focus the second field and Continue only for a matching pair.
The built-in panel does not attach a system text client, show the OS Done
accessory, accept clipboard input or echo the last key. With the built-in
keyboard, the focused field accepts visible ASCII from a physical keyboard.
Backspace deletes at the caret and Enter advances or submits through the
existing form action. The panel uses focusable buttons
with static character names, distinct case, named punctuation and selected
page and Shift semantics. Do not announce typed values or add key sounds.

Place a 44-point toolbar above the keys. Show **Vault keyboard** on the
left in secondary caption text. Omit it above 140% text or in a four-column
pane. Keep **System keyboard** and the existing keyboard icon on the right
on one line. Above 200% the row grows with the text. The switch is the first
control in keyboard traversal and announces “Use system keyboard for this
entry. Clears what you typed.”

Clear both editors before connecting the system keyboard and focus the first
field. The switch lasts for the current prompt only. Leave the saved preference
untouched and use it again on the next prompt.

Keep a fixed letter order, one-shot Shift, Delete, ABC, 123 and #+= pages.
Together they cover all 94 visible ASCII characters without a space key.
Use seven columns at regular phone widths, five for narrow or enlarged layouts,
and four in tighter panes. Start each page change at its first row. Preserve
the scroll position through Shift and the return to lowercase. In the enlarged
five-column panel, pin Shift or Return to letters, the three page buttons and
Delete in one bottom row. Scroll all characters together. ABC and 123 each use
six rows, and #+= uses four. Center the last six characters as four then two. Show a
persistent 4-point scroll indicator only when the list overflows.
Keep all key colors and glyphs unchanged while held, including Shift, page
controls and Delete. Do not move keys or show character pop-ups. Preserve
focus and selected states. On release, update the mask and request one short
selection haptic only for an accepted insertion or deletion. Cancelled
touches, rejected edits and layout changes are silent.
Place the keyboard under the form or in the companion pane on a fitting
wide window.
Keep input and focus in the same form across rotation and hinge changes.
The panel has no independent credential buffer or submission authority.

Credential automation roles are static public semantics identifiers. PIN keys
use `vault.credential.pin.key.0` through `.9`, and Delete uses
`vault.credential.pin.delete`. The password field's optional `identifier` names
only its value-excluded control node. Never derive these roles from an input,
wallet, flow or native operation identity. The route owns its role registry.

The setup method and Extra security choices use the shared Flutter Lock page,
with the existing StepScaffold, three-segment progress, fixed Continue dock and
520 pt content maximum. The native setup owner remains admitted while this
public page is visible. Continue uses its exact native owner/revision;
conceal the preceding input and semantics before credential entry.
Follow the [setup Back contract](docs/ARCHITECTURE.md#exact-operation-wire)
and the [Android test for returning to the same Lock choice](app/android/app/src/test/kotlin/com/keplr/vizor/vault/SetupFlowOwnerTest.kt).
A phase handoff uses opaque ground, never a captured secret image. Creation's covered-word
introduction, Check your paper and Backup confirmed use the shared Flutter
scaffold under the same native owner. Render only fixed decorative placeholders
before Show words. Authorized W uses the shared Flutter scaffold and a read-only
dark card with all 24 numbered cells, reflowing from three to one column with
available width and text scale. Keep word styling and the full warning; expose
only Word 1–24 semantics and the public accessibility privacy notice on the card. Hide/Back
and Continue dispose before native cleanup or Q handoff, with no snapshot or
outgoing reveal. Quiz choices use the same Security exception; draft authority and proof stay
native. Restore keeps its Flutter entry form visible with the words covered
while native code checks the submission.
Match the shared roles, palette, scale and progress. For creation and restore,
use three segments: **Prepare**, **Lock**, and **Back up**. Inside **Lock**, fill
25% when choosing a method, 50% when setting a PIN and 75% when confirming it,
or 60% when setting and confirming a password on the same screen. Fill the
segment completely for the direct OS biometric prompt when the person
opts in on the method page. Show the method cards, an **Extra security**
switch, and **Continue** on the method screen. Hide the switch when there is
no hardware; otherwise disable it with the actual unavailable reason and explain
that it can be turned on later in Settings > Unlock method. Do not launch
external enrollment or settings from setup: leaving the app cancels setup.
Outside setup, an external settings action is allowed only when returning loses
nothing beyond needing to unlock again; otherwise keep the same text-only treatment.

Setup and approval keep their static Vault mark. Standalone native unlock uses
the shared Liquid Metal material in a 56-point square with its baked internal
margins and a 28-point heading gap. Vault, Face ID and fingerprint shapes use
the same preprocessed masks and shader parameters as Flutter. Lift dark-page
RGB 12% toward white; shade light-page RGB by 12%, preserving alpha. On iOS,
an independent Metal view caches the pipeline/textures and compiles bundled
MSL once off the main thread. Draw the original bundled light/dark frame zero
synchronously before the renderer is ready. On iOS, retain that poster until
the matching current material drawable has actually presented. Android prepares
AGSL off the main thread on API33+ and uses the same frame-zero material on
API30-32. Reduce Motion holds frame zero; detached, background or covered marks
stop ticking. A public replica shares the animation epoch rather
than replaying an entrance. Renderer preparation never admits or delays Home.
The operating system retains ownership of its biometric dialog.

Native unlock method switches are centered ghost actions that hug their label.
Use a 36-point visual row with a minimum 44-point touch target, a 96-point minimum
width, 12-point side padding, a 16-point leading icon and 4-point label gaps.
Use a 14/16 medium label in ghost ink, or disabled text ink while busy, without
a background or capsule. At enlarged text sizes, wrap and grow vertically
within the screen margins.

**Shuffle PIN keypad** is an installation preference, on by default. Read it
before unlocking. Show empty key shapes while the read is pending. If the read
fails or times out without a confirmed choice, shuffle and accept input for
this prompt. Leave the preference unchanged and read again silently on the
next PIN prompt.

Offer it under **Extra security** only for PIN on first vault
creation, independently of biometric availability. Users can turn it off
during setup or later in Settings. Remember completed first setup separately
across vault removal, including password setup and recovery.
Cancellation leaves the offer available. The PIN view in Unlock method
controls the same preference for all vaults.
Apply changes on the next prompt. Never persist the permutation.

Shuffle all ten digits with secure randomness for each admitted PIN prompt
(including confirmation and retry). Keep the bottom-left space and bottom-right
Delete fixed. Keep the layout through edits, empty input, checking and rebuilds.
While preparing a shuffled prompt, show empty key shapes. Key labels, semantic
IDs and actions follow digit values. Physical keyboards retain their mapping.
This option does not affect password, phrase, biometric or OS input.

Render the PIN as six dots over
a round keypad. Show a back arrow on setup screens. The password setup screen
has two tall Flutter inputs with persistent labels, a show or hide control on
each, and live password rules. Use the system sans face and a strong ink
outline on the focused field. Keep only the rules below the fields. The match
rule reads **Both entries match** and is met only for equal, nonempty entries;
all format and match rules must be met before Continue is enabled.
An unequal confirmation shows the mismatch on its field. Standalone unlock
opens directly on the PIN keypad. **Use a password** opens password entry;
**Use a 6-digit PIN** returns to the keypad. Never remember or infer the method
for a new unlock entry: public vault slots contain occupancy, not a credential
method. Approval, credential change, and removal
ask for the selected vault's PIN or password. On removal with a PIN, use
**Enter this vault’s PIN** as the only heading, with the vault in the detail.
Unlock, credential change and removal retain the enrolled biometric check.
Signing and account-QR reveal follow **Ask before signing**; when that choice
requires biometrics, use the operating-system prompt after the credential
succeeds. Use the reported Face ID, Touch ID, or Optic ID name and a neutral
label for an unknown type. Ask for optional biometrics once on the method
page. After the PIN or password is confirmed and checked, proceed directly
to the OS prompt. If optional setup enrollment is cancelled or temporarily
unavailable, continue without enrollment and explain that it can be enabled
later in Settings. Keep storage and cleanup failures blocked. Put
an **Unlock method** row with the selected credential in Settings. Its page offers a change of that credential and biometric control.
Settings biometric changes have no additional confirmation page: enabling
proceeds directly to the OS biometric prompt while the vault is open, without
asking for its PIN or password again. Disabling first asks the enrolled OS
factor to authorize its own removal. Only confirmed biometric unavailability,
invalidation or lockout offers that vault's PIN or password instead; cancellation
or a failed match does not. Keep the original deadline and exact selected-vault
owner through fallback and cleanup, and update the switch only after native
readback. Other actions, including changing **Ask before signing** directly,
retain their fresh-credential requirements.
Keep interactive content centered at a readable width on wide screens and
scroll it when the keyboard or a narrow window reduces space.
Show Delete when there is a digit to remove, keep all six dots while a
submission is checked, and dim the keys while entry is disabled. Give
headings, status copy and dots room above the keys at large text. Use danger
for an incorrect credential or a timed wait. Show the remaining delay.
Waits start after the sixth incorrect attempt with tiers of 1, 5, 15 and
60 minutes.

Show **Your secret passphrase** with the words covered until **Show words**.
Show all 24 numbered words in one scrolling grid, in row order.
The covered public preview uses constant masks; reveal keeps its card geometry
under the recovery-word display security exception above. In Settings,
place **Your Secret Passphrase** in the navigation bar using headline 17/22
semibold, with the selected vault name as a centered 16/21 semibold body eyebrow.
Show no additional paper instruction. Keep the shield note **Anyone who sees
these words can take your funds.** Dock **Hide** below the approved all-24 grid;
hiding immediately conceals words and completes the same native owner cleanup.
Use 24 pt content/action sides, a 54 pt minimum primary action and bottom padding
from the shared platform Dock rule above. Use three columns when they fit, then two or one at larger text sizes;
scroll and keep complete words legible. Show the range once
on the setup backup card; place each backup ordinal above its word with a
rule below. Settings retains its existing word-card layout. Put the shield and dashed
protection note below the grid. In the read-only grid, fit each complete word
horizontally when needed and keep its full line height and the gap after its
ordinal. Use the same row order when re-showing words from Settings after a
fresh authorization for the selected vault.

Keep the Back up progress during the setup quiz. Each **Select word N**
prompt offers five rows with chevrons and shows the remaining wrong picks.
After backup confirmation, keep that page visible while Save publishes the
vault. Show **Saving…** in its disabled 54 pt minimum capsule; grow with large text. Announce
**Protecting your vault** as its busy value and disable page navigation from
the Save tap until settlement. Presentation ACKs grant no persistence or Home
authority; native accepted work and exact cleanup determine the result. Keep
the completed restore page with the same in-button busy treatment on Continue.
Successful storage and native cleanup return directly to Home; keep existing
failure and retry states without a separate full-page committing screen.
**Check your paper** keeps the same progress and offers to view the words
again. Restore uses one numbered field with suggestions and a pinned
continuation. Frame it as a 68-point front card over two 15-point peeks, with
20-point corners and a fixed 3-point focus ring. Animate the public stack
position with a critically damped 0.5-second spring, retargeted from its current
position and velocity; reduced motion settles immediately. Keep input retirement
and mandatory concealment independent of that motion. Display only the typed
prefix beside its public ordinal. Previous removes the last local index and
clears the current prefix; **View entered** opens an indexed editing sheet
without replacing the unfinished input client. Closing preserves its prefix;
selecting an entered word clears the prefix and the selected word and tail,
without prefilling an old word. Suggestions replace the disabled Continue dock;
the input accepts a complete word through the keyboard's Next action or Space.
Suggestion and entered-word accessibility labels expose only public ordinals.
On iOS this field explicitly hides keyboard accessories so the Passwords strip
and floating Done control cannot occupy or cover its continuation dock.
Reserve one 54-point bottom slot for either 44-point raised word-style
suggestions or the horizontal Previous/Continue row. Previous is a 54-point
round left-arrow button that grows in after the first word, with an ordinal-free
**Previous word** accessibility label. Center the card and its fixed 24-point
status and 44-point **View entered** row between the heading and keyboard.
On short viewports, shrink only the 40-point heading clearance as needed to
keep the entire View entered target above the dock; larger layouts retain it.
Suggestions scroll to the screen edges with a 24-point fade and content inset.
The scaffold's dock padding defaults to the page margin; full-bleed actions can
own their content insets without putting visible controls outside hit-test bounds.
Refused input shakes the card, respecting reduced motion. The entered-word
sheet uses ruled 48-point rows and can expand from half to 92% of the screen.
After word 24 the keyboard closes. Retain the live word-24 card and show green
**All 24 words entered.** on the same screen, with **Continue** to check the
checksum and commit. Submission immediately removes the live card along with
the erased draft, preserving only inert public layout. If
the checksum fails, show the invalid-phrase message in the reserved review row and
replace Continue with **Start over**, which returns to word 1 under a fresh
input capability after both drafts have been erased.

Use **secret passphrase** for the 24 words. A **hidden vault** opens with an
**extra word**. Its Flutter entry has two obscured fields and a leading Back
action. Use only the **Open with extra word** introduction to explain that
a typo opens an empty vault and that leaving the app closes the vault.
Open becomes available after both fields contain input. Keep
the exact-match, composition, required-input, invalid-input, resource-limit
and extra-space feedback. After accepted input, retain the entry page with
**Opening…** inside the disabled Open button and disabled fields.
Back keeps the existing native cancellation and drain owner; it is fenced while
checking. Retire entered values immediately and retain empty disabled field
shapes until the selected hidden context is adopted. Use the ordinary
`VaultPageTransition`; keep the app Navigator mounted and add no native modal,
finishing page or completed-open claim.
Remaining native content reveals over an opaque cover with a 200 ms, 24-point rise.
Use 140 ms for changes within the PIN pad and 220 ms for the return cover.
Show the shuffled digits at once when a PIN prompt first appears or resumes.
Only a new order that replaces a visible keypad after a wrong PIN settles into
place, over 340 ms with VaultMotion.easeOut, from alternating horizontal offsets
of 4pt and 68% opacity. Keep hit areas fixed and active. Finish on the first
touch, key or accessibility action. Reduce Motion shows the final layout
immediately.
The Vault keyboard enters from the bottom edge of the window and leaves through
it, like the system keyboard: 250 ms on iOS and 285 ms on Android. One position
drives the panel and the form, so the dock rests on the panel on every frame
above the bottom safe area. Lower the keyboard on submit, on cancel and on a
switch to PIN. A retry raises it from wherever it is. PIN still takes its final
layout on its first frame while the keyboard leaves above it. **System
keyboard** lowers the Vault keyboard before the system one opens. A leaving
keyboard is paint only, with no input or semantics, and cleanup never waits for
it. Concealment, inactivity and Reduce Motion end its travel at once.
Reduce Motion removes travel. Locking, backgrounding, concealment and
cleanup run independently of animation.

Keep committing progress inside the initiating action as described above.
Keep the existing presentation for backup-confirmation, invalid-checksum and
return-to-draft states. Recovery views with design evidence use
fixed logical tracking; native text defaults retain tracking that scales with
the text, including credential and extra-word views outside this recovery
composition. Quiz feedback and the entered-word review sheet have their own
design and keep their recovery presentation.

## Do's and Don'ts

### Setup and Home

- Welcome uses a dark ground, faint decorative ASCII field, metal mark and
  serif product name. Put **Set up new vault** before **Restore from secret
  passphrase**. How it works uses the two app icons and explains, in order,
  viewing and sending on the second phone, keeping keys and signing on this
  phone, and the QR-only exchange. The additional-vault introduction instead
  shows the avatar strip, capacity of five and unique-credential guidance.
  Welcome with an interruption notice uses the shared warning-result layout,
  retaining the exact outcome text, setup actions and any exposure-guide row.
  Welcome with only an explicit Back action keeps its existing responsive
  artwork, text and action layout.
  After cancelling a claimed additional-vault setup, Create or Import requires
  fresh credential entry and then continues to the chosen Prepare flow without
  showing Home. Keep the cleared submitted PIN/password presentation through
  that transition, including filled public PIN dots; do not insert waiting or
  logo pages. Preserve the existing entry-presentation timeout and failure UI.
- Both setup paths follow **Prepare**, **Lock**, and **Back up**. In **Prepare this phone**,
  put **Vizor Vault checks** above **You confirm** and enable **Check this phone**
  after the checklist is complete. Show the readiness badge and heading
  above the observations and completed checklist. Offer **Check again**
  after a result that needs attention. Observed connections and the phone
  passcode check are advisory here. Confirmed key protection enables
  native setup.
- Prepare and its readiness result separate actual observations from personal
  acknowledgments. Supported first readings keep their final status-row group
  with a still clock and **Checking…** while pending. Prepare and its result
  retain this spinner-free treatment, including the hero, when restoring
  the rest of the design composition. Bound public advice reads
  to 1500ms, then treat an unanswered reading
  as unknown and require its manual confirmation. Keep the design's three
  grouped categories: **Set a phone passcode**, **Disconnect from all networks**
  and **Turn off Location Services & Bluetooth** on Prepare; **Phone passcode**,
  **Network & Bluetooth** and **Location Services** on the result. Resolve result
  categories 420 ms apart after the capability probe, retaining the badge,
  heading and warning note. Completed personal checks become plain green-check
  rows under **You confirmed**; new unconfirmed checks retain the existing
  personal-confirmation return path. Android alone shows the screenshot note.
  A category includes only facts actually read on that platform. On iOS the
  network row is **Network connection**, with **Detected/Not detected**, never
  inferred Wi-Fi, Bluetooth or Airplane values. A partial category names only
  its observed members; unknown siblings remain personal checkboxes. Android
  reads Airplane, Wi-Fi, Bluetooth and Location individually, not all network
  paths. An unsafe Android category has a chevron and opens its first unsafe
  system target: Airplane before Wi-Fi (then Bluetooth on the result), or
  Location before Bluetooth in Prepare's combined row. Safe rows and all iOS
  rows are inert. Explicit Settings visits preserve the stage and confirmations
  and reread observations on return. Known phone-passcode advice is observed;
  unavailable advice, missing replies and failed reads stay personal checks.
  Omit an empty observations group rather than inventing Off values.
- Put every unobserved item below in **You confirm** as an actual checkbox.
  Setup always also asks for the system update and pen and paper. Platform
  sets intentionally differ. Enable the public Check/Continue control after
  its current personal checklist is complete; preserve native capability and
  recovery admission independently. When a completed safe check gains an
  unconfirmed manual item, return to the existing Prepare form without a new
  result page or Ready announcement. Keep the actual native protection-failure
  result. Use stable item identities, retain
  unrelated acknowledgments across refresh, and clear an item's acknowledgment
  when it becomes observed so a later unknown requires a new check. Keep the
  three timed presentation categories without timing an unknown into success.
  Settings keeps its native-only static hero and existing status rows for unavailable
  observations while applying the same observed/manual separation. Route-local
  checkboxes never dismiss a Home connection warning or grant native authority.
  A missing protection profile keeps the existing immediate unconfirmed
  result, checks and unavailable recovery admission, without the staged readiness
  animation used for the designed results.
- Confirm the PIN or password and make the biometric choice before creating
  or entering words. After verified backup or validated restore entry, commit
  the vault through the native owner. After word 24, **Continue** on the entry screen.
  An invalid checksum offers **Start over** in the same screen. Open Home with
  a persisted random **Adjective Archetype** name and one of the 15 profile
  pictures after native open and inventory checks succeed. Create and restore
  assign this pair at the setup commit; reopening keeps it. Rename the vault
  in Settings under **Name and picture**. See
  [hidden-vault presentation](docs/SECURITY.md#accepted-hidden-vault-presentation-differences).
- Home puts the selected vault's picture and name at the top and Settings at
  the trailing edge, level with the 40 pt picture. Keep the header, lock,
  Scan request and both shortcuts in one clear window segment. Render the bundled 3D
  padlock, studio environment and material look in a 186 × 286 pt slot.
  Place **Scan request** below it and keep **Connect Vizor Wallet** and
  **My address** in a two-column row. The faint ASCII field is decorative.
  The first Home turns, swells and lands over 2820 ms, revealing the layout
  with a soft ring. Consume that arrival only after visible completion;
  concealment pauses it and native lock or retirement takes priority. At 375 × 812 and normal text, both tiles
  and their labels fit with the connection notice. Keep current event
  guidance. Disabled shortcuts retain their normal surface and ink at 0.4 opacity.
- Scan first raises the key over 560 ms. Dragging seats it at 60 percent
  travel or an upward fling of 800 pt/s; cancel and Back return the same
  lock to rest. The key turns 30 degrees and the shackle rises over 900 ms,
  with the bundled unlock cue and haptic at their defined times, before
  existing native scanner admission. This cosmetic interaction grants no
  signing or custody authority. On short screens or at large text sizes,
  frame the lock and key together so the hint remains visible. Keep the
  resting key below the entire viewport, including tall tablets; it enters
  only when Scan request is activated.
- Flutter GPU and Impeller draw the scene. Await shader, environment, model
  and pipeline preparation before mounting it. If that path fails, keep a
  neutral slot saying **The lock could not be drawn.** in secondary ink and preserve the
  caller's existing Scan admission. Gyroscope tilt is limited to eight
  degrees horizontally and five vertically. On iOS it runs only while the
  owning Flutter scene is portrait; other or unknown orientations reset
  the tilt, and returning to portrait starts from a fresh sample. Android
  maps natural-device gyro axes into the owning Activity's current display
  axes, including portrait on landscape-natural tablets. Cosmetic
  motion, sensor work
  and sound stop while Home is covered or inactive. Reduce Motion stops
  tilt, turns, springs and the ring while retaining the same actions.
- After the arrival, show the prototype's connection warning. Keep its
  blocking action slot at 54 pt during first Home, with no strip,
  hit target or accessibility action until that arrival has visibly completed.
  Use the slim 14 × 6 pt strip with a 16 pt radius. A blocking warning
  occupies Scan's place and reads **Connected to a network**.
  **Ignore until Vizor Vault closes** restores Scan. Show **Online · Ignored**
  below Scan and on scanners while an ignored cause is present, including after
  unlocking. When a new cause blocks entry again, restore the blocking strip
  and show **Connected to a network** on an active scanner. Give the status
  room from the decorative lock so default-size Home at 375×812 does not
  scroll. Large text keeps deliberate, stable scrolling. Admitted reviews keep
  **Connected to a network** directly below the amount. Corrective instructions
  stay in the connection sheet. Preserve blocking facts and security-log history.
- The app starts on Zcash Mainnet. Settings > Experimental exposes a Testnet
  switch for an open, idle base vault; disable it while a hidden vault or a
  request/address/scan is open. Enabling it uses the existing selected-vault
  authorization page and signing biometric policy. Keep Mainnet selected until
  native activation succeeds; Cancel returns without changing it. Turning the
  switch off returns to Mainnet without authorization. The row has no detail text; a hidden-vault tap
  explains Close the hidden vault first, like other restricted rows. Restarting
  uses Mainnet while Lock keeps the process choice. Never persist the choice or
  select it from QR data.
  When Testnet is active, show a status-only Testnet pill in Home's existing
  44-point notice row, alongside Hidden vault when both apply. Keep default-size
  Home at 375×812 without scrolling. The verified network fact remains on review
  and address screens. Account QR omits the Mainnet Network row; Testnet keeps
  its warning-colored network fact.
- Experimental row icons use the existing warning ink. Testnet uses science
  and One-time address signing uses counter_1.
- Connection gating and its explicit ignore choice follow the
  [connection warning boundary](docs/SECURITY.md#connection-warning). The sheet
  presents observed causes, unavailable checks, recheck and confirmation actions.
  It opens only from a blocked action or an explicit Home/Settings status tap,
  never automatically on Home arrival. Both platforms use the floating sheet,
  its amber signal panel and **This phone is connected to a network** heading.
  When only Bluetooth or Location remains and no network is indicated, use
  **This phone isn't fully offline** in the same layout. Keep the panel, heading,
  controls and sheet geometry stable during recheck. On Android, each amber or
  unreadable fact is a 44-point-or-larger pressed row that opens that exact
  system setting, with a chevron and an accessible button label ending in
  “opens settings”. Safe rows have no action or chevron; reserve its column so
  values align. All four rows share one height, growing together for large
  text; stack labels and values only when both columns cannot fit. At large
  Android text, reduce the decorative signal panel to 64 points so a complete
  row fits above the unchanged action dock. Rows become
  inert during recheck. Keep Check again, Ignore and settings-open errors.
  iOS retains its existing facts and system instructions.
- Share the signal panel between the Home warning and Settings offline check.
  Use an amber Wi-Fi alert for an observed cause, green with the ASCII field
  when Android confirms the checked settings are off, and neutral ink when
  checks are manual or unknown. The signal is decorative. The facts and
  actions remain in the surrounding accessible content.

### Scan, review and response

- Use the labelled Close control and corner-bracket viewfinder in Scan.
  Keep the camera preview, viewfinder, status and controls in one clear
  window segment. Use the same frame for camera permission states.
  Request and address permission waiting, retry and denied states share one fullscreen dark
  page with a title at the start and Close at the end, without a card or grip.
  Use a neutral 56-point scan mark, 20 points before the title, 12 before the
  body and 24-point body sides. Center this group in the available body using
  the shared short-status layout; long content scrolls while the header and
  single action Dock stay fixed. Permission waiting has no duplicate action.
  Offer the labelled flashlight toggle when available and show
  **Checking request…** during verification. Keep native camera content out
  of the accessibility tree and expose the task controls and status.
- Keep the scrollable review, Close and the approval slider in one clear
  window segment. Build review from verified facts and keep the selected
  wallet name in context. Present ordinary payments, multiple recipients, batches,
  votes, shielding and pool moves with their matching review sections.
  Keep the fee, recipient amounts, change and external debit distinct.
  Use the complete verified address and decision facts in Details. Exclude zero padding from
  recipient lists and summaries. A transparent input that only pays the fee
  on a shielded pool move does not increase shielded value. Show the moved
  amount. Keep opaque zero-value outputs in the full review and in Details.
  For an owned move, label verified destinations **To this vault** even
  when an opaque zero-value output is present. Reserve **Change** for
  funds returned by a payment.
- Payment review shows the serif amount and a recipient card with the pool sign,
  address-type label and full address. For multiple recipients
  and independent transactions, show the aggregate first and open each row's
  own amount, address, memo and applicable fee. Return to the same
  summary. Details group Pools, Inputs, Outputs and Expiry as plain rows.
  Voting shows delegated voting power,
  the voting key and the no-funds notice. Attribute the round name and
  snapshot to Vizor Wallet. A pool move shows the verified source and
  destination before fee and expiry.
- Use one exposure notice per review or details page, including batches
  and owned transfers. State what is public in one sentence.
  Count only verified final recipients. When only one of several recipients
  is public, say **1 recipient**. Include transparent sources and change.
  Mention amounts moving between pools once if any transaction crosses
  pools, including a transfer from Sapling to Ironwood.
  Keep the verified pool direction. Keep fee, connection and change-index
  warnings with their own facts. Leave public transaction facts and Quantum-Safe
  funds guidance off the response. Show the viewing warning on the account
  QR and in the caption of signed responses that carry Sapling proof keys.
  Keep it off review and details.
- Pair each typed refusal with its own heading, detail and action. An account
  mismatch says **This vault can't sign this request.**, **Nothing was signed.**,
  and **Check the account in Vizor Wallet.** It offers only normal dismissal
  and never suggests another vault or credential. A wrong network offers Scan
  again, a disabled one-time setting offers Settings, an update requirement offers the offline
  guide, a retired request format asks for a Vizor Wallet update without that guide,
  and unreadable QR input offers **Scan again**. Keep **Close**
  and **Nothing was signed.** for unsigned refusals; omit **Details for support**.
  If an earlier signed response is retained, scope the assurance to the
  refused successor with **This request wasn't signed.** Keep the correction
  action and never imply that the earlier signature was undone.
  Name a service-specific payment only when Vault can verify its purpose.

  | Pre-sign refusal | Heading | Detail |
  | --- | --- | --- |
  | Resource limit | This request is too large to sign at once | In Vizor Wallet, send a smaller amount or split it into separate requests. |
  | Unsupported request | This request isn't supported | Return to Vizor Wallet to prepare a new request. |
  | Retired request format | Update Vizor Wallet | This QR is from an older version of Vizor Wallet. Update Vizor Wallet, then create the request again. |
  | Unavailable continuation | Signing can't continue here | This signing session has ended. Cancel the request in Vizor Wallet, then start again. |
  | Expiry below the required upgrade's activation height | This request expires too early | This request expires before the required Zcash network upgrade starts. Return to Vizor Wallet to prepare a new request. |

- Deliberate approval leads to fresh native authorization and then **Show to
  Vizor Wallet**. Put a green check with **Signed** above the plate.
  Use [**Done**](docs/SECURITY.md#qr-presentation-and-protected-actions) for every response.
  Keep the QR whole at large text, shrinking to the space left by its
  heading when needed. The same Account
  help/player row follows it. **Scan not working?** selects only the first
  existing coarser density and reveals playback for multipart responses.
  Keep response pacing and the complete native frame-count metadata.
  Follow the [response player limits](docs/QR_TRANSPORT.md#native-signed-response-qr-conversion).
  Repair slots do not increase the displayed part count.part count. Below the row, use the viewing warning when applicable. Otherwise retain **Screen
  stays awake. Scan this with Vizor Wallet to finish this request.** Signed
  labels use the existing positive ink in both themes.
  Size the plate from the body height left after the rendered heading,
  capped at 327pt. Preserve the 272pt compact minimum (or the available
  width when narrower). Reserve the help/playback row below the plate and
  place the instruction after it. This footer does not shrink the plate.
  When the complete content exceeds the available body height, scroll it
  above the fixed action Dock.
