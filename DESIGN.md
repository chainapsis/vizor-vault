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
  text-field:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.ink}"
    typography: "{typography.body}"
    rounded: "{rounded.row}"
---

# Vizor Vault

## Overview

Vizor Vault creates and opens local wallets, verifies requests presented by
Vizor, and displays responses as QR codes. Use Nikita's Vizor Vault reference app
for elements, order, copy, layout and flow. Use the screen rules below for approved
differences involving verified data, native secret handling, and screens unique
to Vault. See [Architecture](docs/ARCHITECTURE.md), [Security](docs/SECURITY.md)
and [QR transport](docs/QR_TRANSPORT.md).

## Colors

Use the semantic role for its surface and state. Grouped pages lift cards off
the page ground. Recessed wells hold secondary controls or exact values.
Primary actions use the primary fill and on-primary ink. On press, use the
crimson fill and on-primary-pressed ink. Accent highlights guidance such as
the seed phrase protection badge. Pair status colors with an icon or explicit
status text. Use the dedicated danger role for PIN errors, wait states and
wallet removal. Draw QR modules in black on a white plate in either theme.

## Themes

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
headings and title2 for result and card headings. Headline is the action and
emphasis role. Body is the reading role. Callout, footnote and caption are the
supporting roles at a base size of 16. Native secret surfaces match the size
roles with the platform's font scaling.

Use tabular figures for the keypad, supporting counters and amounts that need
to align. Give addresses, voting keys and other exact values a grouped,
fixed-width treatment. Shorten an address only in a summary with the full
verified address available in the flow. Preserve verified amount precision.
Allow display titles to wrap at word boundaries and leave room for the full
glyph height. Keep words, controls and explanations readable at large text.

## Layout

The spacing scale follows an 8-point grid with a 4-point half step and 24-point
page insets. Measurements use logical points or density-independent units.
Keep content inside system safe areas. The shared step scaffold centres the
heading and places its action in a 52-point top bar with a leading control.
Setup progress occupies the centre of that bar when present. Use a single
navigation action. A chevron goes back and an X cancels a task. Android Back
and the iOS edge gesture use the screen's same action and availability.

Let the body scroll above a dock that reserves space for its controls and
at least 16 points at the bottom. A scroll fade indicates overflow. Fixed
actions remain legible and reachable while content or the keyboard moves.
Use the compact layout where needed and preserve the reading order when
columns or rows stack.

## Elevation & Depth

Light raised surfaces have four soft `#1418180D` shadow layers. Their
vertical offsets are 0, 2, 1 and 0 points, with blur radii of 1, 4, 2 and 1.
Dark surfaces use the raised fill for separation.

## Shapes

Use continuous corners on shared cards and wells. Cards use 24 points, rows
16 and chips 10. Main actions use capsules. A round Back or
Close is 40 points inside a 48-point target. Grouped lists use 0.5-point
hairlines inset from the leading content. The outlined input uses a 16-point
radius and a 3-point stroke.

## Components

- **Button.** The shared capsule has a 54-point minimum height. Extend the
  height when the label wraps. Secondary uses the sunken surface and pressed
  surface. Plain uses a clear ground and sunken pressed fill. Disabled uses
  the sunken surface and secondary ink, with activation removed.
- **Field.** The shared text field is for public data such as the wallet
  label. Use a surface fill, a visible secondary hint and an outline that
  changes from hairline to ink on focus or danger on error.
- **Grouped rows.** Use a leading section label, a grouped card and dividers
  between rows. Settings rows are at least 60 points tall. Separate the
  label, value and trailing navigation or status control. Use an ink check
  for the selected network and a filled check for a ticked confirmation.
  Expose selection and disabled state to assistive technology. Keep a
  visible focus ring for enabled keyboard-operated controls.
- **Glyphs.** Use filled Material Symbols Rounded for matched shared glyphs.
  Use approved vectors for the brand and unmatched glyphs, including the
  scan flashlight. Store the vectors in `design/icons/` and declare their
  Flutter and native targets in `icons.json`. Give icon-only actions a
  spoken label.
- **Result and review.** Result badges distinguish positive, caution, danger
  and neutral outcomes. Pair the icon ink and fill from the same status role.
  Review uses type chips, amount and address blocks,
  disclosure rows and a fixed approval area. Slide to confirm is a
  deliberate action and has an accessible alternative.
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
| Scan card exit | 440 ms |
| Paper reveal | 1200 ms |

The shared ease-out curve is `(0.23, 1, 0.32, 1)` and the ease-in-out
curve is `(0.77, 0, 0.175, 1)`. The spring uses unit mass, damping ratio
1 and a 0.4 s response. Use Reveal for entrance, Swap for sequential label
changes, PhaseSlide for changes within a flow, Shaker for feedback, Pressable
for press states, and ResultBadge for result animation. Flutter haptics use
the platform HapticFeedback API.

Cut between pages. Reveal the new content with a fade and upward movement.
Stagger separate header, body and action regions when the screen uses them.
Keep the setup canvas opaque and the progress value continuous within the
same setup. Reduce Motion removes travel and stagger, allowing a short fade
or an immediate change.

Keep Home still when Scan opens and closes. Animate the scrim and card around
the camera surface. Stop capture and acknowledge concealment before the
bounded exit. When a response changes density or closes, clear the old QR
immediately. Keep the empty plate during a short wait. Done dissolves the
empty plate over stationary Home.

### Native secret screens

Keep PINs, all 24 words and extra words in the native views. Match the shared
roles, palette, scale and progress. Place a static Vault mark above the PIN prompt.
Render the PIN as six dots over a round
keypad. Show Delete when there is a digit to remove, keep all six dots while a
submission is checked, and dim the keys while entry is disabled. Give
headings, status copy and dots room above the keys at large text. Use danger
for a wrong PIN or a timed wait. Show the remaining delay. Waits start
after the sixth wrong PIN with tiers of 1, 5, 15 and 60 minutes. Opening
an existing wallet uses its PIN.

Show all 24 numbered words in one scrolling grid, in row order. Use three
columns when they fit and two at larger sizes. Deliberately reveal the words
and put the dashed protection note below the grid. In the read-only grid,
fit each complete word horizontally when needed and keep its full line height
and the gap after its ordinal. The setup quiz uses numbered
prompts and five choices, with the remaining wrong picks visible. **Check your
paper** keeps the Back up progress and offers to view the words again.
Restore uses one numbered entry at a time and offers to check all 24 words.

Use **secret passphrase** for the 24 words. A **hidden vault** opens with an
**extra word**. Its native entry has two obscured fields, a dashed warning
and a leading cancel action. Open becomes available after both fields
contain input. Keep the exact-match and extra-space feedback.
Reveal native content over an opaque cover with a 200 ms, 24-point rise.
Use 140 ms for changes within the PIN pad and 220 ms for the return cover.
Reduce Motion removes travel. Locking, backgrounding, concealment and
cleanup run independently of animation.

## Do's and Don'ts

### Setup and Home

- Follow Prepare, Lock, Back up, Name and Connect. Welcome opens How it
  works and Prepare. Separate readiness observations from the person's
  checklist. The key protection result decides whether setup can proceed.
  Set and confirm the PIN before creating or entering words.
  Complete the native wallet-open check before Name. Connect Vizor can
  return to Name or use Later to open Home.
- Home centres the selected wallet's picture and name, with Settings at the
  trailing edge. Place Scan request below the flat lock and keep Connect
  Vizor and My address in a two-column row. At 393 × 852 and normal text,
  both tiles and their labels fit with the connection notice. Keep the
  Testnet indication and any current event or Get started guidance.
- Block scan entry for an observed offline risk. Android can report enabled
  Wi-Fi, Bluetooth and Location Services. iOS can report a detected network
  path and enabled Location Services. Keep unobservable checks unknown and
  show the manual checks. Use the existing confirmation sheet to proceed
  despite an observed risk.
- Share the signal panel between the Home warning and Settings offline check.
  Use an amber Wi-Fi alert for an observed cause, green with the ASCII field
  when Android confirms the checked settings are off, and neutral ink when
  checks are manual or unknown. The signal is decorative. The facts and
  actions remain in the surrounding accessible content.

### Settings and wallet actions

- Keep actions grouped under the selected wallet and by purpose. Keep the
  offline update guide under About, with platform-specific numbered
  instructions and a pinned Done. Name the current network and the selected
  wallet using its display name.
- Use the selected wallet's name and picture on the removal confirmation.
  Keep the danger badge and recessed slider, then require the selected
  wallet's PIN. The removal result carries the close-and-reopen instruction.
- Connect shows the selected wallet's viewing QR after explicit
  acknowledgement without PIN re-entry. Show a month only when verified.
  The QR page otherwise uses the applicable wallet-start line. Preserve
  the separate address-display and address-check purposes. A checked
  address result describes what Vault could actually verify.

### Scan, review and response

- Use the labelled Close control and corner-bracket viewfinder in Scan.
  Show progress while checking a request. Keep native camera content out
  of the accessibility tree and expose the task controls and status.
- Build review from verified facts and keep the selected wallet name in
  context. Present ordinary payments, multiple recipients, batches,
  votes, shielding and pool moves with their matching review sections.
  Keep the fee, recipient amounts, change and external debit distinct.
  Use the complete verified address in details and keep exact technical
  facts under the applicable disclosure. Exclude zero padding from
  recipient lists and summaries.
- Show when an address or amount is public. Since protected and transparent
  outputs can appear together, count the public recipients from verified
  outputs and name each material exposure. For Sapling to Ironwood, state
  that the amount moving out of Sapling is visible on the blockchain.
  Report the verified pool direction and keep the applicable warning with
  the response QR.
- Use the typed refusal for malformed, unsupported or otherwise inadmissible
  requests. Keep the existing support and return actions and the
  **Nothing was signed.** result where it applies. Name a service-specific
  payment only when Vault can verify its purpose. For an admitted request,
  approval leads to fresh native PIN entry and then the QR response.
  Keep the meaning of Done: end the acknowledged exchange and return to Home.

### Page, card and warning roles

The product canvas is light grey in light appearance and graphite in dark.
Raised cards use white with a layered shadow in light appearance. Dark cards
use a brighter graphite surface without a shadow. The amber roles have
separate painted fill, legible ink and soft background values. On an amber
fill, use dark ink in both appearances. Use the darker crimson ink role for
small text, and reserve the accent for symbols.

Young Serif Medium is used for brand moments and figures. Use lining numerals
for monetary values. Task headings and labels use the platform system face.
Task sheets use continuous corners and retain their existing dismiss semantics.

### Product language

A local slot is a vault. The 24 words are the secret passphrase. A hidden
vault uses an extra word, called a BIP39 passphrase once in its explanation.
Use Vizor Wallet for the connected app. Keep the names of stored fields,
accessibility identifiers and native methods as technical identifiers.

Welcome and Home use a faint decorative ASCII field behind content.
Welcome presents the metal logo, the product name and the two setup actions
on a dark ground. Home keeps the flat lock and its existing actions. Disabled
shortcuts use secondary ink on a sunken surface with at least 4.5:1 contrast.
Connect identifies each phone with its app artwork. Its viewing-access
disclosure precedes QR reveal, with scrollable placement at large text.

Payment review, receive address and address verdicts share aligned address
columns. Break only at established group boundaries, keep the full address
available to assistive technologies and preserve a single reading order.
