# Offline signer prototype

A self-contained, clickable mobile prototype of the proposed offline signer. The product specification it illustrates is [docs/PRODUCT_UX.md](../../docs/PRODUCT_UX.md). It is design-review material, not an implementation.

## Files

| File | Role |
| --- | --- |
| `index.html` | Review workspace shell, phone frame and Content Security Policy |
| `prototype.css` | Tokens, type scale, phone components and workspace styles |
| `prototype.js` | Fixtures, components, the 36 routes and the in-memory state machine |
| `fonts/` | Geist (400, 500, 600, 700), Geist Mono (400) and Young Serif (400), loaded with `@font-face` |

## Use

Serve the folder or open `index.html` in a Chromium-based browser. There is no build step and no dependency. The CSP allows only same-origin styles, scripts and fonts (`font-src 'self'`) and blocks every connection (`connect-src 'none'`). The page uses no storage; state lives in memory and resets on reload.

- The page opens on **Home** (`HOME-01`). The flow bar starts each critical flow.
- **Screen** picks a route by ID. **State** switches failure and variant states of that route.
- **Text** scales the phone to 130% or 200% to check reflow. At 200%, the action zone stops docking and multi-column parts stack.
- The theme button switches dark and light. The first theme follows the OS.
- **Simulate** chips under the phone stand in for camera, OS and signing-core events. They are designer chrome, never phone UI.
- **Reviewer notes** (collapsible) show the screen ID, capability status, back target, annotations and Vizor companion behavior.
- Deep link with `#ROUTE` or `#ROUTE:state`, for example `#BAT-02:2`, `#TEX-02:2` or `#ERR-01:net`.

The route picker deliberately allows review past setup gates. It is not a product navigation or custody state machine. The proposed independent batch and TEX flows track which transaction- or step-detail screens were opened and clear that state on a new scan, discard, lock, background, timeout or signing failure; opening is not treated as proof of understanding. Current TEX two-round signing is explanatory only.

## Visual direction

A quiet signing instrument rather than a wallet dashboard.

- **Signet ring.** One motif carries the identity: an engraved ring edge with fine ticks, a flat face and a short crimson arc. It is the Home scan action, the welcome and locked marks, the signing indicator and, with a full crimson ring and a check, the signed seal. It is a layout placeholder, not a logo or final brand.
- **One primary per screen.** A filled button (or the ring on Home) is the single primary action. Secondary actions are quiet text buttons or rows with a chevron. Task details such as fee and memo open from rows inside the content, so the action zone stays short.
- **Anchored review.** The amount is the visual anchor in Geist semibold with tabular figures. Addresses appear in full in Geist Mono, grouped in fours after the human-readable prefix, on a recessed well. Amounts, fee, total and change share one grouped list; expiry and timeout notes sit separately as footnotes above the action zone.
- **Three payment shapes.** One transaction with multiple recipients, an ordered batch of independent transactions and a dependent TEX plan have separate routes and language. The independent batch uses an item list and aggregate totals while preserving full per-transaction review. Multiple recipients share one fee, expiry and on-chain outcome. TEX alone uses the linked funding rail.
- **TEX as a path.** The linked payment is drawn as a connected rail: Account 0 → step 1 funding → wallet-owned temporary address → step 2 payment → TEX recipient. Each step row shows whether its details were opened, with an icon and a label, not color alone.
- **Errors as statements.** Error and result screens use an icon badge, one headline, one sentence and one next action, plus a comparison (`Request ≠ This signer`) where it explains the mismatch.
- **Native handoffs.** The OS key-unlock prompt is a system-sheet stand-in, and recovery words open on a "Protected screen" handoff panel. Neither collects anything.

## Typography and color

Geist covers UI text (400 body, 500 labels, 600 titles and amounts, 700 loaded but unused). Geist Mono renders addresses, transaction IDs, hex and code-point labels. Young Serif is used only for the wordmark on the welcome and locked screens and in the workspace header. `font-synthesis: none` prevents faux weights.

The welcome and locked marks use a provisional geometric engraving inside the ring; Home keeps the scan glyph. Font provenance and bundled OFL notices are in [fonts/README.md](fonts/README.md).

Colors are copied as values from Vizor's semantic theme sources at `vizor-wallet` revision `d7279650cfde8fbb20c820193b40d56bdc7037d0` (`app_background_colors.dart`, `app_text_colors.dart`, `app_border_colors.dart`, `app_button_colors.dart`, `app_state_colors.dart`). The prototype adds role tokens that point at them: `--screen`, `--group`, `--well`, `--tonal` and `--sep`. Dark uses ground as the screen and base for grouped surfaces; light inverts that so grouped surfaces read as white cards on base. The workspace canvas and device bezel are prototype-only values.

Measured pairs that shaped the system: destructive on the dark surfaces is 4.25:1 and 3.82:1, so it appears only as an outline or icon, never as text. Light positive (3.24:1) and warning (3.35:1) are icon colors only; status text uses the heading color. Brand crimson (2.70:1 on dark ground) is decorative and in the focus halo, which sits outside a heading-colored 2px outline.

## Accessibility

Native buttons, selects, checkboxes, `<progress>` and `<dialog>` keep their roles. Route changes move focus to the screen title and announce through a polite status region. The erase and retire dialog is modal, closes with Escape and returns focus to its trigger. Visible phone targets are at least 44 by 44 CSS pixels. Motion (ring rotation, scan line, press scale, dialog entrance) runs only under `prefers-reduced-motion: no-preference`. Below 32rem the browser becomes the phone: the frame drops and the tabs stick to the bottom.

## Mock limitations

- All addresses, amounts, fees, heights and transaction IDs are synthetic and invalid. Fees are illustrative, not a fee oracle.
- QR areas are hatched and labeled "Not a QR code"; they can't be scanned.
- The camera viewfinder, OS prompts and recovery-word screens are stand-ins. No words, passcodes or biometrics are collected. Their primary buttons jump to the state the native event would produce.
- Security profile values and the time on the signed note are simulated.
- There's no camera, signing, storage or network. Progress screens are static apart from decorative motion.
- General batches, multiple-recipient transactions and TEX plans are proposed synthetic examples. Protocol v1 carries one PCZT, and the current core accepts one external recipient; these screens do not establish implementation support.
- The Vizor box in the notes illustrates companion behavior. It is not signer UI or live status.
- Fonts are TTF files; WOFF2 conversion was not done. Rendering was checked in headless Chromium only.

## Unresolved

The general ordered-batch envelope and response, multiple-output policy, TEX batch approval and plan protocol, whether all detail screens must be opened, birthday handoff, TEE-only Android support, app-level lock, session behavior after denial, phrase length, timeout values, distribution lanes and the product name. See "Open decisions" in the specification.
