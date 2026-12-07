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
screen structure, layout and interaction rules. The checked-in app is the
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

Use the semantic role for its surface and state. Grouped pages lift cards off
the page ground. Recessed wells hold secondary controls or exact values.
Primary actions use the primary fill and on-primary ink. On press, use the
crimson fill and on-primary-pressed ink. Accent highlights guidance such as
the secret passphrase protection badge. Pair status colors with an icon or
explicit status text. Use the dedicated danger role for PIN errors, wait
states and vault removal. Draw QR modules in black on a white plate in either
theme.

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

Use the canvas for the launch surface on both platforms (`#F7F7F7` in light
appearance and `#1B1F1F` in dark). iOS uses `VaultLaunchGround` in the launch
storyboard. Android uses `vault_launch_ground` for the launch drawable, the
Android 12+ system splash background and the window behind Flutter. The
Android adaptive launcher icon uses a fixed `#151515` background behind its mark.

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
to align. Give addresses, voting keys and other exact values a grouped,
fixed-width treatment. Full addresses use Menlo Bold at 17/24 with Courier and
monospace system fallbacks, 0.2-point tracking and four-character groups starting
at the first character, including the prefix. Shorten an address only in a
summary with the full verified address available in the flow. Preserve verified amount precision.
Allow display titles to wrap at word boundaries and leave room for the full
glyph height. Keep words, controls and explanations readable at large text.
Balanced public copy must not narrow a line below its widest word. Native
tracking uses logical points, including at enlarged system text sizes; convert
to Android em units using the final rendered font size.

## Layout

The spacing scale follows an 8-point grid with a 4-point half step and 24-point
page insets. Measurements use logical points or density-independent units.
Keep content inside system safe areas. The shared step scaffold centres the
heading and places its action in a 52-point top bar with a leading control.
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
action dock reserves its controls, 12 points between actions and the greater of the
bottom safe-area inset or 16 points. A 32-point bottom fade precedes the dock. Fixed
actions remain legible and reachable while content moves. The scaffold resizes
above the reported keyboard; its full-width dock follows it, with the last
action 12 points above a raised keyboard, matching Vizor's mobile footer.
Interpolate the dock's bottom inset from its resting safe-area value to 12
using the same keyboard progress as the password components. At rest the dock
retains the bottom safe-area inset or 16 points. The body stays
above the dock and, when needed, the iOS dismiss control's 48-point height and
16-point gap. A shared outside-tap action unfocuses editable input on touch
as well as pointer devices; composite input regions preserve their hit groups
without consuming navigation or submit actions.
When revealing a focused form and its guidance, keep the complete heading in
view when it fits. Otherwise scroll the complete heading beyond the pinned
header rather than leaving a partially clipped line.
Use the compact layout where needed and preserve the reading order when
columns or rows stack.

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
  Give each Pressable its own semantics boundary so its label and action do
  not become a page or sheet action. Preserve the visible name, identifier,
  enabled/tap state, checked/selected role and enclosing MergeSemantics group.
  Pass checkbox identifiers into ConfirmRow so its name, checked state and
  action share the identified node; preserve separate screen/content owners.
- **Grouped rows.** Use a leading section label, a grouped card and dividers
  between rows. Settings rows are at least 60 points tall. Separate the
  label, value and trailing navigation or status control. Use an ink check
  for the selected network and a filled check for a ticked confirmation.
  Expose selection and disabled state to assistive technology. Keep a
  visible focus ring for enabled keyboard-operated controls. Press over the
  shared 120 ms ease-out. On a pressed Settings removal row use the existing
  danger-glint ink (#2F133A light / #F6ECF9 dark); use primary ink for the
  pressed Offline value. Against the sunken fill, these pairs are respectively
  13.81/11.33 and 15.01/13.01 to one; ordinary resting roles remain.
- **Glyphs.** Use filled Material Symbols Rounded for matched shared glyphs.
  Use approved vectors for the brand and unmatched glyphs, including the
  scan flashlight. Store the vectors in `design/icons/` and declare their
  Flutter and native targets in `icons.json`. Give icon-only actions a
  spoken label.
- **Result and review.** Result badges distinguish positive, caution, danger
  and neutral outcomes. Pair the icon ink and fill from the same status role.
  A caller may supply an outcome glyph while retaining that role's palette;
  existing neutral ownership marks keep their own glyph. Full-screen results
  share ResultScaffold and announce their outcome heading. Ordinary results
  have no top X and their measured Dock ends in a single secondary Close.
  The other-vault, wrong-network, update-needed and one-time-disabled refusals
  instead use a top X, primary action and plain Back to home. Unreadable QR
  retains the ordinary result layout. System Back keeps the same exit owner.
  Elsewhere, show Back only for a real previous step. Quiet result actions use
  16/22 semibold text and at least 44-point targets, growing when words wrap. Optional sanitized support
  uses the existing floating sheet and its unchanged header, with Close at the
  end of the body. ResultSupportContents supplies the shared diagnostic body
  and final Close for result and Home-attention support routes; its caller
  retains sheet dismissal and retirement. Keep typed causes, retry admission
  and exit/cleanup guards.
  Review leads with the amount, its unit on a separate line and 44 points of
  vertical room. Use a separate recipient card, then a 20-point gap before
  message, fee and total facts. Put caveated types among those facts; ordinary
  shielded payments need no type chip. Pool signs use the approved shield-Z
  and dashed-circle-Z geometry. Collection rows place the pool below the amount.
  Transaction details is a clear, centered text-and-chevron target of at least
  44 points. Keep disclosure rows and a fixed approval area. The shared
  `SlideToApprove` control is a deliberate action and has an accessible
  alternative. Its normal track and metal knob are 64 points high, edge
  aligned, with the caption centered on the full track. Keep native approval
  admission and one-use binding intact.
  Preserve full captions at large text by growing the track around the 64-point
  knob. Keep the resting fill covered and restrict the contrasting caption to
  the painted bar. Use the shared 24-point page gutter and safe-area Dock for
  canonical reviews.
  Verified payment, internal-move and ordered reviews use the same figure,
  recipient card, grouped facts and quiet details entry. Keep arbitrary memo
  data as a data marker, with exact bytes in the bound technical disclosure.
  Request subtitles use the centered header-subtitle role; active connection
  warnings and linked-sequence context retain their conditions before the figure.
  Transparent batch-member pages retain their full native facts and exact
  address-prefix grouping. Human-readable block heights use grouped decimal
  formatting; technical bytes and hashes retain their exact source values.
  Approval appearance variants share the same binding and lifecycle logic.
  All signing responses use the canonical QR layout with one catalog title
  and caption. Retain their native timer, step or round, continuation action,
  QR playback controls and applicable viewing-data warnings.
- **Round details.** The shared read-only page groups native aggregate/member
  or voting facts with Section and DetailRow. It preserves selected-vault and
  hidden-vault context, native totals, ownership, fee/expiry warnings and voting
  provenance. Original complete native facts stay in the existing technical
  disclosure. Its caller owns the immutable review, child lifetime and Back;
  return wording names the actual review or batch-summary parent. This page
  grants no approval and owns no native request or transaction policy.
- **QR plate.** Keep the four-module quiet zone and hold the plate geometry
  across density changes. For multipart displays, expose the visible part
  and playback controls. A coarser level is available through **Scan not
  working?** when more levels exist. Preserve the receipt and time controls
  that apply to the current QR.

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
| Scan fade entry / return | 450 / 200 ms |
| Scan presentation wait bound | 440 ms |
| Paper reveal | 1200 ms |

The shared ease-out curve is `(0.23, 1, 0.32, 1)` and the ease-in-out
curve is `(0.77, 0, 0.175, 1)`. The spring uses unit mass, damping ratio
1 and a 0.4 s response. Use Reveal for entrance, Swap for sequential label
changes, PhaseSlide for changes within a flow, Shaker for feedback, Pressable
for press states, and ResultBadge for result animation. Flutter haptics use
the platform HapticFeedback API.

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
button. An admitted biometric step shows the existing opaque privacy cover with
its large centered logo under the real OS prompt and retains that cover through
success and vault loading. Do not show a separate biometric page or return to
credential entry between success and Home. Cancellation or temporary biometric
failure returns to normal credential entry after native cleanup. Reveal Home or
the public failure only after its matching rendered frame and existing native
readiness proof. Public replicas never retain editors, secret buffers, keyboard
or authentication callbacks. Do not insert an Opening your wallet page. First My address
entry waits on Home until its native receive result exists; QR visibility still
waits for its own presentation lease. Rotation and close conceal private pixels
immediately while retaining geometry, then show the actual result.

Cut between pages. Reveal the new content with a fade and upward movement.
When a retained route returns after an opaque page, replay Reveal from above.
Closing a sheet or dialog does not replay it.
Stagger separate header, body and action regions when the screen uses them.
Keep the setup canvas opaque and the progress value continuous within the
same setup. Reduce Motion removes travel and stagger, allowing a short fade
or an immediate change.

Keep Home still and fully opaque when Scan opens and closes. Fade the scrim and
card together using ease-in-out on entry and Flutter easeOut on remaining
progress during return. Rebuilding the shell after concealment must not replay
a Home fade; actual Home/Settings section switches retain their entrance.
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

### Native secret screens

PIN and app-password entry may render in Flutter only under the
[credential-entry security contract](docs/SECURITY.md#flutter-credential-entry),
including its own numeric keypad, obscured password fields and input disposal.
The 24-word display may render in Flutter only under the
[recovery-word display contract](docs/SECURITY.md#flutter-recovery-word-display),
with position-only semantics. The backup quiz uses the same display-word
exception and its platform-specific accessibility rules. Keep recovery-word
entry and extra-word screens native. Privacy cover/capture handling,
the camera viewport and OS biometric prompts remain native.

The shared PIN/password components render through the global credential route;
native code owns admission and authorization. `VaultPinKeypad` emits
digit indices with key feedback disabled and static, value-free semantics;
it never opens system text input. Empty dots use `surfacePressed`; digit keys
retain the shared raised shadow in light mode. Fit PIN keys to both the available
width and the remaining height after the rendered heading and method action,
within 44–76 points. Ordinary 375×812 PIN entry has no vertical overflow;
shorter windows and enlarged text keep scrolling with full-size guidance and
at least 44-point targets. `VaultSecretTextField` uses a
bounded password input client, obscured by default, with its persistent public
label above the input inside the raised card and a trailing eye/eye-off reveal
button. Use row-radius geometry, the footnote label and body input roles, and a
48-point reveal target with a 22-point glyph. At ordinary text scale the card
keeps its 76-point minimum while the keyboard moves; outer padding remains
16/10/8/7 and input vertical padding remains 4. Enlarged text can grow beyond
that minimum. Only focus
or error draws the outline; its constant width keeps the card size stable.
Its platform keyboard configuration stays obscured during deliberate app reveal.
The app host consumes finite OS `keyboardFrame {startInset,endInset}` geometry
on the keyboard toolbar channel after `attachKeyboardFrame(null)`. Derive one
progress value from the engine's current inset and those endpoints; use it for
body scrolling, spacing and dock geometry, with no independent
animation clock, guessed keyboard height or focus-triggered size switch.
Keep the password card and prompt mark at their resting size; scroll the hero
above the clipped body when space is needed. Reserve full feedback space in
both normal and failed states. Retarget interruption/reversal from current
progress and scroll offset. Apply viewport corrections during layout so the
first painted frame follows the current keyboard inset. Floating/hardware absence
has zero docked inset; Android receives geometry without an iOS check control.
Ordinary focus loss retains the chosen reveal state; submission, route exit,
input retirement, lock and lifecycle interruption still clear and hide it.
PIN feedback never fills an empty dot: retry dots reflect only newly entered
digits. The first accepted PIN or password edit dismisses the form's previous
error message and danger styling; retry dots use normal ink. Focus, reveal,
selection-only updates and rejected or blocked edits leave feedback visible.
A new native rejection restores feedback on a fresh empty form. Dismissing
presentation feedback never changes the native attempt budget or delay gate.
The PIN delete control has no raised circle. On iOS, use the exported default-
weight `delete.backward.fill` at its natural 35⅔×29⅓-point extent (28-point
symbol configuration), with platform button press feedback. Android retains
its native 28-point erase vector. Hide the control while the PIN is empty.
The global credential form scrolls the focused label, entire input and reveal
control into the body viewport with at least 12 points above its visible bottom
(the keyboard or action dock)
after focus or viewport changes. Use the reported keyboard inset; do not infer
system-keyboard visibility from input focus or bypass the inset.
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
For every purpose, enable password submission only when each submitted field
meets the native password format. Native still compares confirmation and
credentials under the existing attempt policy.
Its route-owned controller transfers bytes once and retires; interrupted entry
requires a fresh controller. Its read-only `rules` record exposes live boolean
format guidance without a credential value. Native admission, validation and
cleanup remain the route owner's responsibility. Recovery and extra-word UI
remain native.

On iOS, `VaultKeyboardToolbar` permits a native keyboard-dismiss checkmark only
for focused Flutter password or editable text input with a positive keyboard
inset. The native control also requires a docked keyboard guide in the active
Flutter host, below its window privacy cover and outside native modal screens.
Use the Vizor Wallet control: a 48-point glass capsule, 19-point semibold blue
checkmark (`#0088FF`), 11 points from the trailing safe edge and 16 points above
the keyboard. Its accessible name is **Done**. Flutter hosts its value-free
accessibility node at the native-reported visible control rectangle; hidden or
offscreen native controls have no accessible proxy. It requests Flutter unfocus only,
without submission, validation or reading input. Hide on native keyboard hide
and inactivity. The toolbar preserves the content's viewport, keyboard inset
and action widths; screen layout owns scrolling and bottom action placement.
PIN's own keypad and native word/extra-word
screens are excluded.

Credential automation roles are static public semantics identifiers. PIN keys
use `vault.credential.pin.key.0` through `.9`, and Delete uses
`vault.credential.pin.delete`. The password field's optional `identifier` names
only its value-excluded control node. Never derive these roles from an input,
wallet, flow or native operation identity. The route owns its role registry.

The setup method and Extra security choices use the shared Flutter Lock page,
with the existing StepScaffold, three-segment progress, fixed Continue dock and
520 pt content maximum. The native setup owner remains admitted while this
public page is visible. Continue uses its exact native owner/revision;
conceal the preceding input and semantics before credential entry. On iOS,
Set Back erases input and returns to the same owner's Flutter Lock;
Confirm Back returns to Set. Android Set/password Back cancels setup,
while PIN Confirm Back clears the first PIN and returns to Set. A phase handoff
uses opaque ground, never a captured secret image. Creation's covered-word
introduction, Check your paper and Backup confirmed use the shared Flutter
scaffold under the same native owner. Render only fixed decorative placeholders
before Show words. Authorized W uses the shared Flutter scaffold and a read-only
dark card with all 24 numbered cells, reflowing from three to one column with
available width and text scale. Keep word styling and the full warning; expose
only Word 1–24 semantics and the public accessibility privacy notice. Hide/Back
and Continue dispose before native cleanup or Q handoff, with no snapshot or
outgoing reveal. Quiz choices use the same Security exception; draft authority and proof stay
native. Restore keeps its
native word-24/checksum/Continue form through its covered-word busy state.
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

Render the PIN as six dots over
a round keypad. Show a back arrow on setup screens. The password setup screen
has two tall native inputs with persistent labels, a show or hide control on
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
Keep interactive content centered at a readable width on iPad and scroll it
when the keyboard or a narrow window reduces space.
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
of max(safe-area bottom, 16). Use three columns when they fit, then two or one at larger text sizes;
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
vault. Keep the Save vault caption in its disabled 54 pt minimum capsule,
with an 18 pt leading spinner and 8 pt gap; grow with large text. Announce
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
position with a critically damped 0.5-second spring; keep the native word owner
and mandatory concealment independent of that motion. Display only the typed
prefix in the field. Previous uses the existing native previous-selection
operation, and **View entered** opens the native indexed review sheet.
After word 24 the keyboard closes. Show **All 24 words entered.**
on the same screen, with **Continue** to check the checksum and commit. If
the checksum fails, show the invalid-phrase message in that status line and
replace Continue with **Start over**, which clears the native word buffer and
returns to word 1. Restoring does not collect a wallet start.

Use **secret passphrase** for the 24 words. A **hidden vault** opens with an
**extra word**. Its native entry has two obscured fields and a leading cancel
action. Fold the typo warning into the introduction instead of a separate
dashed notice. Open becomes available after both fields contain input. Keep
the exact-match, composition, required-input, invalid-input, resource-limit
and extra-space feedback. After accepted input, retain the entry page with
an indeterminate spinner inside the disabled Open button and disabled fields.
The native Cancel action keeps its existing cancellation and drain owner;
there is no separate finishing page or completed-open claim.
Reveal native content over an opaque cover with a 200 ms, 24-point rise.
Use 140 ms for changes within the PIN pad and 220 ms for the return cover.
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
- Both setup paths follow **Prepare**, **Lock**, and **Back up**. In **Prepare this phone**,
  put **Vault checks** above **You confirm** and enable **Check this phone**
  after the checklist is complete. Show the readiness badge and heading
  above the observations and completed checklist. Offer **Check again**
  after a result that needs attention. Observed connections and the phone
  passcode check are advisory here. Confirmed key protection enables
  native setup.
- Prepare and its readiness result separate actual observations from personal
  acknowledgments. Put only known observations in **Vault checks**, with their
  actual **On/Off** value. On iOS, a known **Network connection** uses
  **Detected/Not detected**; it never supplies a Wi-Fi, Bluetooth or Airplane
  switch value. Android reports its individual known switches and location,
  not an all-network-path observation. Split each fact so an active setting
  cannot hide an unknown sibling. Known phone-passcode advice is observed;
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
  the vault in the native flow. After word 24, **Continue** on the entry screen.
  An invalid checksum offers **Start over** in the same screen. Open Home with
  a persisted random **Adjective Archetype** name and one of the 15 profile
  pictures after native open and inventory checks succeed. Create and restore
  assign this pair at the setup commit; reopening keeps it. Rename the vault
  in Settings under **Name and picture**. Hidden vaults keep their fixed label
  and have no stored name or profile picture.
- Home puts the selected vault's picture and name at the top and Settings at
  the trailing edge, level with the 40 pt picture. Render the bundled 3D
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
  **Ignore until Vizor Vault locks** restores Scan and keeps the status below
  it as **Connected to a network · Until Vizor Vault locks**. Clear the choice
  on offline observation or Lock. Give the persistent status room from the
  decorative lock so default-size Home at 375×812 does not scroll. Large text
  keeps deliberate, stable scrolling. An online scanner shows **Connected to
  a network**; admitted reviews put that one-line note directly below their
  amount. Corrective instructions stay in the connection sheet. Preserve
  blocking connection facts and security-log history.
- The app runs on Zcash Mainnet. Settings has no network selector, and
  Welcome and Home have no network badge. Keep the verified network fact
  on transaction and account QR screens where it identifies what is reviewed
  or disclosed.
- Gate Scan, Connect, My address and Show secret passphrase on observed offline
  risks until the warning is explicitly ignored. Disabled Settings actions use
  0.4 opacity and retain their disabled semantics with the connection reason;
  tapping them opens the existing connection sheet. Android can
  report enabled Wi-Fi, Bluetooth and Location Services. iOS can report a
  detected network path and enabled Location Services. Keep unobservable
  checks unknown and show the manual checks. The connection sheet shows the
  observed causes and offers a recheck or an explicit confirmation to proceed.
- Share the signal panel between the Home warning and Settings offline check.
  Use an amber Wi-Fi alert for an observed cause, green with the ASCII field
  when Android confirms the checked settings are off, and neutral ink when
  checks are manual or unknown. The signal is decorative. The facts and
  actions remain in the surrounding accessible content.

### Settings and wallet actions

Offline check uses the same observed/personal classification for connection
and location items, without adding setup's phone-passcode, update or paper
tasks. Its checkboxes live only in the current detail presentation. Done and
Back close the detail; they do not acknowledge a Home risk, authenticate,
change a setting or grant any operation. A known Android Wi-Fi Off state does
not establish that every network is disconnected. Keep headings and signal
states limited to the actual observed facts, and preserve active warnings
even when every personal checkbox is checked.

- Start Settings with the selected vault's picture and name. Follow with
  Vault, Security, Experimental, Network and About groups, then the
  destructive removal row. The Vault group holds secret passphrase viewing,
  hidden-vault entry, adding more vaults and locking in that order.
  **Name and picture** uses the dark name card above the picture grid,
  marks the selected image and docks **Save**.
  A manual connection summary, pending native preference or failed preference
  read retains the existing body-sized rows, toggle behavior and supporting
  copy. Known observed Online/Offline states use the designed callout rows,
  status marks and press feedback. Unlock metadata loading and retry states
  retain their existing presentation and coalesced native reads.
- **Change PIN or password** and **Manage biometrics** live under Security.
  Both open native authorization for the exact selected vault. After a
  confirmed biometric enrollment change, explain that the extra check was
  turned off and can be enabled again in Settings.
- **Ask before signing** lives under Security and shows the selected native
  policy. Its page uses the existing large selection cards for two choices:
  **PIN** (or **Password**, matching the vault) and **PIN, then Face ID** (or
  the corresponding password and reported biometric name). The credential-only
  choice is the default. There is no biometric-only choice. When Extra security
  is off for this vault, dim the second card and show **Face ID is off for this
  vault.**, using the reported biometric name. Preserve a readable disabled
  reason at full text scale. The same choice applies before **Show account
  QR**; changing it uses native authorization and the authoritative readback.
- **Security log** follows **Unlock method** in Security and shows the selected
  vault's event count. Its page uses the compact, centred 17-point headline
  beside Back in the shared scaffold's navigation bar, without a duplicate
  display heading. Its page uses a newest-first timeline: 32-point symbol
  circles, 18-point symbols, a 14-point text gap and 22 points between entries.
  Warning events use the warning fill and its on-fill ink; other events use the
  primary fill and ink. Join circles with a two-point hairline, ending at the
  oldest entry. Keep the local-only note above the timeline, event time below
  each title and the 20-event retention footer below it. An empty log shows
  **No events yet.** A failed read offers the existing retry label, not an empty
  state. The row and page are unavailable in a hidden vault. Removal erases the
  removed vault's log, so no removed-vault or hidden-vault event is displayed.
- Keep the offline check's heading and signal above its check cards.
  On iOS, separate **Vault checked** and **You check**. On Android, use
  **This phone now**. Keep the offline update guide under About, with
  platform-specific numbered instructions and a pinned **Done**.
  Unknown observation details retain their grouped status cards and static signal.
  Connection remediation keeps one modal owner across observation changes,
  without reopening the route or granting an override.
- Use the selected vault's name and picture on the removal confirmation.
  State that removal affects this phone and that restoring needs the secret
  passphrase. Keep the danger badge and recessed slider, then require the
  selected vault's credential and enabled biometric check. **Vault removed**
  gives the close-and-reopen instruction.
  Busy removal, cancelled approval, uncertain outcomes and diagnostics retain
  the existing status layout and actions. Only the initial confirmation uses
  the designed Back control and recessed approval dock.

### Connect and addresses

- **Connect Vizor Wallet** shows three numbered steps with phone labels and
  app artwork. Direct the person to Import account on the second phone,
  then **Show account QR** on this phone, then scan and pick when the vault
  started on the second phone. Put the viewing-access disclosure before the
  QR action and move it into the scroll body at large text. The action
  explicitly acknowledges viewing access, then opens native credential
  authorization following **Ask before signing**. Show the account QR only
  after that exact reveal succeeds. Cancellation or failed authentication
  returns without displaying a QR.
- Open **Connect Vizor Wallet** from Home or Settings. On the account QR,
  **Done** conceals the QR and returns to the originating section. Completion
  confirms the local display ended. Keep viewing-QR metadata
  below the plate in the order vault name, network and applicable vault
  start. Show a month only when verified. Otherwise use the applicable
  wallet-start line and omit it for a hidden vault. Use the17/22 navigation
  title,272pt preferred QR plate,20pt gap before13pt metadata rows,and12pt
  before the dashed warning. Retain the native two primary frames and coarser
  four/eight-frame density controls on the designed base and hidden-vault
  pages; narrow screens scroll instead of compressing facts. A timed account
  display retains its centered body title, compact metadata layout and timer
  eight points below the QR/control card. The existing timer caption may wrap
  at full system scale so a narrow pill still exposes the complete lifetime.
  Its full warning retains the outlined amber mark and ordinary text wrapping;
  designed QR pages keep the filled warning and balanced copy.
- **My address** shows the receive QR with the full address and offers
  rotation where authorized. **Check an address** opens the scanner for
  address verification. Results lead with the verdict, then show the
  checked address and verified facts. Keep owned, foreign, partial and
  unconfirmed results distinct. **Done** conceals the checked address and
  returns from the task. The200pt receive QR is followed by the pool sign and
  owner,24pt before the full-address card with16pt padding,and a separate
  centered Rotate address action8pt below. Put Check an address above Done.
  Rotation conceals and releases the old native presentation first; only a
  confirmed new address receives the incoming6pt/240ms text motion,.96 QR
  scale settle and300ms half-turn icon. Never retain an old private frame for
  an outgoing animation. Reduce Motion suppresses travel.
  The owned-receive and proven foreign-address outcomes use the designed
  result layout. Native-only certainty, change, partial, availability and
  network outcomes retain their 16-point gutter, existing result sizes,
  prefix-aware address groups and action dock. Preserve every typed verdict
  and the native rendered-result acknowledgement before enabling exit.
  The native AddressScreen verification card is distinct from the full-screen
  scanner checking state. Keep its 16-point gutter, 68-point header slots and
  reserved action-dock height, with cancellation in the header.
- Request and address scanners use the same full-screen viewfinder, entry and
  bottom Cancel actions. This supersedes the prototype address scanner's top
  Close and separate chrome. Keep address-specific prompt, QR-only caption,
  checking/progress copy and native decoder purpose. Geometry and native
  admission stay fixed through reading. Designed address verdict badges are72pt; only a fully-proven
  foreign result uses the purple exclusion verdict. Orchard-only non-matches
  remain unconfirmed with their existing verification limits. Designed results
  retain32pt body entry,24pt badge-to-title,and28pt title-to-facts spacing;
  the owned Type row uses the pool sign and17pt body facts. Address result
  cards retain24pt page sides on tablets,without a680pt content cap. Fully-proven
  foreign guidance uses the lead role in primary ink with20pt title gap.
  Keep native progress/parts and the full checking copy in a readable inner
  viewport over the fixed camera. The bottom action remains reachable at full
  system text scale on short screens and tablets.

### Scan, review and response

- Use the labelled Close control and corner-bracket viewfinder in Scan.
  Request and address permission waiting, retry and denied states share one fullscreen dark
  page with a title at the start and Close at the end, without a card or grip.
  Use a neutral 56-point scan mark, 20 points before the title, 12 before the
  body and 24-point body sides. Center this group in the available body using
  the shared short-status layout; long content scrolls while the header and
  single action Dock stay fixed. Permission waiting has no duplicate action.
  Offer the labelled flashlight toggle when available and show a spinner with
  **Checking request…** during verification. Keep native camera content out
  of the accessibility tree and expose the task controls and status.
- Build review from verified facts and keep the selected wallet name in
  context. Present ordinary payments, multiple recipients, batches,
  votes, shielding and pool moves with their matching review sections.
  Keep the fee, recipient amounts, change and external debit distinct.
  Use the complete verified address in details and keep exact technical
  facts under the applicable disclosure. Exclude zero padding from
  recipient lists and summaries.
- Payment review shows the serif amount and a recipient card with the pool sign,
  address-type label and full grouped address. For multiple recipients
  and independent transactions, show the aggregate first and open each row's
  own amount, address, message and applicable fee. Return to the same
  summary. Details group Pools, Inputs, Outputs and Expiry, with exact
  technical facts in the disclosure. Voting shows delegated voting power,
  the voting key and the no-funds notice. Attribute the round name and
  snapshot to Vizor Wallet. A pool move shows the verified source and
  destination before fee and expiry.
- Show when an address or amount is public. Since protected and transparent
  outputs can appear together, count the public recipients from verified
  outputs and name each material exposure. For Sapling to Ironwood, state
  that the amount moving out of Sapling is visible on the blockchain.
  Report the verified pool direction and keep the applicable warning with
  the response QR.
- Pair each typed refusal with its own heading, detail and action. A request
  for another vault offers Lock, a wrong network offers Scan again, a disabled
  one-time setting offers Settings, an update requirement offers the offline
  guide, and unreadable QR input offers **Scan again**. Keep **Details for
  support** when available,
  **Back to Home**, and **Nothing was signed.** for unsigned refusals.
  Name a service-specific payment only when Vault can verify its purpose.
- Deliberate approval leads to fresh native authorization and then **Show to
  Vizor Wallet**. Give the response its step or round label. Keep the QR
  whole at large text and place the heading below it when space is limited.
  A continuing vote offers **Sign next round** and **Done**; other continuing
  requests retain **Scan next request** and **Done**. **Done**
  ends the acknowledged exchange and returns to Home.

### Page, card and warning roles

The product canvas is light grey in light appearance and graphite in dark.
Raised cards use white with a layered shadow in light appearance. Dark cards
use a brighter graphite surface without a shadow. The amber roles have
separate painted fill, legible ink and soft background values. On an amber
fill, use dark ink in both appearances. Use the darker crimson ink role for
small text, and reserve the accent for symbols.

Young Serif Medium is used for brand moments and figures. Use lining numerals
for monetary values. Task headings and labels use the platform system face.
Task sheets float with 16-point side margins, 32-point continuous corners on
all four edges, the canvas fill and a 36 × 5 grip. The bottom gap is 16 points
on iOS, including the home-indicator clearance; other hosts add their bottom
navigation inset. Above the keyboard, the gap is its inset plus 16 points.
The frame owns this clearance once; content does not add bottom safe padding.
Sheets have a semibold title at the start
and a 32-point circular Close at the directional end, inside a 48-point hit
target. Headers use 32-point top and 16-point side padding, with 16 points
between the title and body and 24 points below the body. The title wraps at full
system text scale and grows the fixed header while reserving space for Close.
It stays visible while the body scrolls. When a short keyboard viewport cannot
fit the title and body, they scroll together under the fixed Close. Existing
keyboard, draft-state and dismiss semantics are retained.
Hero-led informational sheets can hide the visual title while keeping the
same accessible route name and Close target. Their hero stays above the
scrolling facts and the existing actions stay fixed within the shared frame.

### Product language

A local slot is a vault. The 24 words are the secret passphrase. A hidden
vault uses an extra word, called a BIP39 passphrase once in its explanation.
Use Vizor Wallet for the connected app. Keep the names of stored fields,
accessibility identifiers and native methods as technical identifiers.

Payment review, receive address and address verdicts share aligned address
columns. Break only at established group boundaries, keep the full address
available to assistive technologies and preserve a single reading order.


### Settings presentation

Settings rows use system callout 16/22, medium titles and regular values. Give
short values their natural width up to 132 pt so titles keep room. Preserve full
native facts: when a whole word cannot fit or enlarged text crowds the two
columns, place the value below the title. Observed Online/Offline use source
20 pt warning/shield marks and semibold values; unknown remains neutral. Keep
the verified pressed contrast roles. When complete switch-row words need
more room than the trailing adaptive control leaves, place the switch below
the full-width label and detail. Preserve the whole native preference explanation.
Known settings keep the same opaque switch, label and Back presentation while
an operation temporarily fences input. Disable semantics and focus admission
and ignore pointer input; only genuinely unavailable settings use disabled
paint. The thumb follows native commit/readback, never a pending request or
drag preview. Show progress after 300 ms without changing row geometry, and
retain the biometric fence through its native readback. Settings opts into the
shared header's Back fence; other task cancellation keeps its existing rules.

Name and picture keeps the 72 pt avatar in a .9 scale Swap, quick 3 pt selection
ring, raised grid and one pick haptic when selection actually changes. Use Vault
name as the hint; keep its existing .6 on-dark alpha for readable contrast.
Existing native-bound editing, saving, replacement and error states remain
authoritative.

The shared device-check groups label observed facts **Vizor Vault checks**
and keep personal confirmations separate.

The connection panel uses source 164 pt height, 64 pt symbol, 4800 ms amber ripples
and green ASCII texture. Manual/unknown is a separate neutral state. Stop its
decorative clocks when inactive, concealed or reduced. Ignore until Vizor Vault
locks retains the captured wallet epoch; unknown never becomes observed-off.
The source check-result notice swaps in after the actual native refresh.

Switch and checkbox changes use one light impact on either platform, equally on
and off and wherever the person taps the row or control. Preserve adaptive
controls and native preference commit/readback. A control that emits its own
light feedback, such as CupertinoSwitch, owns that effect; add no second impact.
The pinned Material UI adaptive switch emits no haptic, so its row and control
callbacks share the app's light toggle feedback. Initial removal confirmation
uses top-aligned source hero/title spacing of 24 pt, subtitle gap of 10 pt,
card gap of 28 pt, a raised 24 pt selected-vault card and full 24 pt page sides.
Its existing exact selected-PIN and attempt-bound slider remain unchanged.

Phrase and hidden-vault headers have 10 pt sides, 48 pt control slots
and a growing system headline title. Phrase keeps all 24 words in one grid
under the recovery-word display security exception above; the complete range
and count stack before either label fragments. Hidden
entry groups each native masked field in a raised 16 pt card, with a footnote
label, body input and 3 pt focus border. Animate only its public border color
over 180 ms with the shared ease-out; Reduce Motion applies it immediately.
Keep native validation, focus, clearing and concealment authority. Do not add
a Show/Hide interaction or a second plaintext representation. Native shadow
roles are platform adaptations rather than a proven four-layer shadow match.
The actual hidden-vault mismatch retains its 16/22 medium message and 34-point
reserve. Native input, composition and limit feedback wraps at 16/22. Finishing
uses the initiating Open button as described above. The exact-space warning keeps its existing native
label treatment; exact comparison alone does not supply a designed warning.
ResultScaffold titles keep title30/36 at normal size and scale up to 1.5x,
matching the existing native-only VaultStatusTitle ceiling. These headings
are already large; the shared ceiling keeps complete title words within the
272-point reading width of a 320-point phone. BalancedText never narrows below
a fitting word. Body, facts, assurance and actions retain full system scaling,
reflow and scrolling. Do not add screen-specific title fitting or size overrides.

### Blocking results and recovery guidance

Blocking request outcomes and refusals use ResultScaffold: the hero
stands 28 pt above a centered title30/36 and lead20/26 medium detail with20pt
between, and the hero and words are centered together in the room above the foot,
at least 24 pt below the bar; then plain green 18/24 semibold assurance with26pt
shield and36pt clearance above actions. Measure titles with the shared heading
ceiling and other words at full system scale; scale only artwork into remaining
room, or stack and scroll all body content. Update uses
logo176. Optional navigation context
stays in the bar. Only a confirmed pre-approval refusal receives Nothing was signed.
A signed/uncertain response, storage fault or phrase failure never inherits it.

Optional support actions belong to the measured Dock before the corrective
actions and final Close. Show support only when the reason is unclear and
sanitized diagnostics are available. Inline diagnostic contexts keep their
existing presentation. An unverified network does not establish a verified
network mismatch. Preserve typed causes, support sanitization, corrective
actions and route/lifecycle ownership.

Native-only storage, recovery guidance, phrase consent, capacity and confirmed
removal keep their existing presentation, 16-point page gutter and 68-point
navigation slots. Capacity keeps its title/body and Done callback without an
invented result badge. Removal keeps its no-action close/reopen terminal.
Phrase consent uses full-scaling title2 and the quiet DetailsLink with its
44-point hit target; preserve the full warning, native-view slider and binding.
VaultStatusBlock retains its status title, 10-point body gap and 16/24 secondary
body; VaultStatusPanel limits the status block to 310 points and uses VaultSurface
for support. Active loading keeps its original delay and owner.

Offline update retains its owned page route with icon→16→source→4→title2→6→callout
summary→22→grouped steps and pinned Done. Number circles are30pt minimum with
headline16 numbers, allowed to grow. Recovery guidance retains its existing
VaultSurface groups, numbered title-only steps, details disclosure, distinct
fault/exposure instructions, diagnostics, guarded danger, Back action and
conditional storage return.

Bind product names only when the complete name fits the text's available line.
At enlarged title sizes, allow a break between Vizor and Vault/Wallet rather
than inside a fitting word. Keep the actual system scaler. An individual word
wider than the entire page still uses normal wrapping; no fitting promise or
font reduction applies to a physically unfit word.
