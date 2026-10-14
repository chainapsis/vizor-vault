---
version: alpha
name: Vizor Offline Signer
description: Visual contract for the QR-only Android and iOS offline signer.
colors:
  accent: "#A83861"
  bg-ground: "#1B1F1F"
  bg-base: "#232828"
  bg-raised: "#2D3232"
  text-heading: "#FFFFFF"
  text-body: "#C2C3C3"
  text-secondary: "#A3A4A4"
  border: "#4D5252"
  btn-primary-bg: "#F7F7F7"
  btn-primary-text: "#1B1F1F"
  positive: "#3BD38B"
  destructive: "#B85BC8"
  warning: "#CD9F64"
typography:
  sans:
    fontFamily: Geist
  mono:
    fontFamily: Geist Mono
omitted:
  - section: rounded
    reason: Components use explicit radii documented below rather than a named scale.
  - section: spacing
    reason: Layout uses the explicit spacing values documented below rather than a named scale.
  - section: components
    reason: Component behavior is governed in prose, without a component-token schema.
---

## Overview

The offline signer is a quiet signing instrument for reviewing and authorizing exact transaction requests received from Vizor by QR. It should read as a focused native utility rather than a wallet dashboard: one task, a clear review hierarchy, and no online account activity or market context.

This contract governs the Android and iOS product UI. The ordinary review and Home, Security and Settings shells use this direction in Flutter. The HTML study supplies additional proposed flows; its browser checks do not establish Flutter parity, native behavior or product readiness. The signet-ring motif is confirmed as a concept, while the product name and final logo remain undecided. The interface does not depend on medieval ornament or a serif wordmark.

The accepted basic reconstruction uses the **Statement** hierarchy: one task, exact numerical ledgers, thin rules and one quiet address well. Ordinary single-transaction signing, creation/restoration, account reveal, receive checking, recovery and security/settings are the primary experience. Multiple-recipient, independent-batch and linked TEX designs remain separate support profiles; TEX does not delay basic delivery. Applying a layout never grants a native capability.

## Colors

Use the semantic roles in the frontmatter rather than raw colors in product components. Ground is the screen field, base separates grouped content, and raised marks controls or nested emphasis. Heading, body, and secondary text preserve an explicit reading hierarchy.

The crimson accent is decorative and may reinforce focus outside the heading-colored focus outline. Do not use it as ordinary text or as the sole carrier of state. Positive, warning, and destructive colors belong to icons, outlines, and supporting marks; status copy keeps the normal text hierarchy.

## Themes

The frontmatter records the default dark theme. Until the DESIGN.md format supports theme modes, apply these exact light-theme replacements:

| Token | Light theme |
| --- | --- |
| `bg-ground` | `#FFFFFF` |
| `bg-base` | `#F7F7F7` |
| `bg-raised` | `#EBEBEB` |
| `text-heading` | `#141818` |
| `text-body` | `#4D5252` |
| `text-secondary` | `#626767` |
| `border` | `#D4D4D4` |
| `btn-primary-bg` | `#2E3232` |
| `btn-primary-text` | `#EBEBEB` |
| `positive` | `#00A460` |
| `destructive` | `#AB40BF` |
| `warning` | `#B0844F` |

Both themes use ground for the screen and base for grouped data. Keep the ordinary review largely on the screen surface, with one quiet address well and thin rules. Use tonal separation before adding elevation. Status colors decorate marks; status text retains the normal reading hierarchy. The light-theme state colors above are design targets, not evidence that a native platform has accepted a security state.

## Typography

Bundled Geist carries interface text. Regular is the reading weight; medium establishes display amounts and headlines; semibold distinguishes totals and primary actions. Keep tabular figures for amounts, fees, heights and counts. Use 44px/1.1 at weight 500 for a payment amount, 36px/1.12 for a cover headline, 28px/1.2 for a task headline and 22px/1.2 for a detail headline. These are base values that scale with the OS text preference.

Geist Mono carries full addresses, transaction identifiers, hexadecimal data, and visible code-point labels. Preserve wrapping and legibility; never truncate a value the user must verify.

Use Geist Mono at 13px for full addresses and technical values. Young Serif remains in inherited assets but is unused in this direction. Fonts are local assets, with no runtime download.

## Layout

Build the phone surface around a scrollable content column and an action area that remains in normal document flow when type grows. Content wraps and scrolls without reducing type, clipping disclosures, or hiding actions. Reviewer controls, design-status badges, simulated events, and companion annotations live outside the product surface. Measured device-protection information belongs in the product's security and setup screens.

Use 24px horizontal content insets, reducing to 20px at narrow widths, and 8, 12, 16, 24, 28 or 32px gaps according to grouping. Actions have at least 52px height and 12px radius; protected handoff wells use 16px radius. Height remains a minimum, not a fixed text container. At 200% text, labels and exact ledger values stack and the whole screen, including actions, remains scrollable. The body-size ledger repeats the exact display amount so wrapping a large headline never hides precision. The existing Home/Security/Settings bottom navigation is an accepted shell; the prototype's top-right settings entry is not a requirement to replace it.

Make amount and destination the first reading anchors of every payment review. Follow them with the fee, total debit, change, source, expiry, and technical disclosures. Keep full addresses in dedicated monospace wells, and keep expiry and offline limitations visually separate from the main value summary.

An ordinary single-transaction review presents one immutable transaction without batch framing. A general batch review presents the batch-wide transaction count and aggregate debit first, followed by an ordered list whose rows expose each transaction's destination, amount, fee, and full detail. Do not draw connections between independent transactions.

A linked TEX payment uses a continuous path from the account through funding and the wallet-owned temporary address to the TEX recipient. The dependency, per-step fee, per-step expiry, and partial-submission consequence stay visible as properties of the linked plan; the internal funding output is not counted twice in the aggregate debit.

## Elevation & Depth

Create hierarchy with tonal layers, dividers, recessed address wells, and type before shadows. Grouped surfaces remain flat in dark mode and use only restrained separation in light mode. Transaction importance must come from reading order and typography rather than floating-card stacks.

## Shapes

The signet-ring concept remains provisional identity artwork. The basic interface uses quiet outlined geometric task markers and does not depend on that artwork. Any future signed impression must mean only that local signing finished, and must not be treated as the final logo or proof of submission.

Keep status and step markers geometric and legible without color. Shape changes, icons, text labels, and ordering must preserve meaning in monochrome and forced-color modes.

## Components

**Payment review.** Lead with the exact amount and recipient. Group fee, aggregate debit, and verified change as one value summary. Open memo and fee explanations from content rows so the approval area stays focused.

**Scrollable content.** Use a subtle 32px bottom fade inside the content viewport and a thin scrollbar. The fade ignores pointer events, disappears at the content end, and yields to focused controls and their full choice labels. Keep navigation and decision areas outside it. Do not add reading-position text or a section-progress strip. At large text, actions remain in the scrollable flow. A scroll indication never records comprehension or changes signing authority.

**Pool disclosure.** Show the validated privacy type and pool in a compact information control with a minimum 44px target. Its expanded detail separates input funds, recipient outputs and change; avoid repeating a full pool card in the first ordinary viewport. The ordinary executable profile is shielded Ironwood on testnet. Derive disclosure from the locally validated review, never from a unified-address prefix, a guessed wallet-wide pool or a future prototype example. Keep the exact amount prominent and its currency unit smaller and quieter.

**Batch review.** State whether the items are independent or linked. Show the exact batch scope before approval and make every constituent transaction reachable for full review. For independent batches, use an ordered transaction list and per-item disclosure. For TEX, use the dependency rail and step language; payment steps, QR rounds, and camera frames are distinct concepts.

**Approval actions.** Give each screen one filled primary action. Use quiet buttons or rows for secondary navigation, discard, and supporting detail. Approval applies to the immutable review already shown; the following OS authentication surface controls key access and does not approve transaction content.

For an unsigned ordinary payment, use the top **X** as the cancellation action and a full-width **Hold to approve** control. Require 1200ms of continuous primary-pointer or Space/Enter input; show inset progress and **Release to cancel** while held. Release, leaving the control, interrupted input, lost focus, backgrounding, route changes or a changed request/account owner cancels pending intent. Bind completion to the exact immutable review and active owner, and invoke approval at most once. Standard assistive-technology activation is an intentional equivalent through the same bound approval and native-authentication path, without a separate confirmation surface.

The ordinary decision area retains the exact total leaving Account 0 and its included network fee without repeating the single-transaction scope. Show the full **Single payment · 1 transaction** scope and the same exact values during native signing authentication. At normal text, a compact bottom decision area may remain visible without covering the review. At large text, the same values and actions move into the scrollable flow. Neither layout changes the approved snapshot or original native deadline.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** Only external ownership may use **Receive address verified**. Give internal change and not-owned results distinct text and icons, the full canonical address, the fixed account/network/pool and a clear next action. Ownership does not authenticate Vizor or establish balances or confirmations. Hide private results before returning home; never add clipboard or share export to this flow.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to Vizor.

**QR and native handoffs.** QR surfaces identify their direction and payload role without implying network activity. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Signed response.** Put the real QR first, with a white four-module quiet zone and square black modules in every theme. Preserve its scan geometry instead of reproducing the prototype placeholder. Follow it with compact transaction/account/network context and scan guidance; full immutable signed payment details remain expandable. Use **Vizor scanned it** for the user's handoff acknowledgement and a separate **Discard response** action. Keep completion reachable in the first normal-text viewport; large-text actions remain in the scrollable flow. Clear the QR and finish exact native cleanup before showing **Signed locally** and **Back to home**. The acknowledgement cannot prove that Vizor received, submitted or confirmed a payment, and hiding the QR cannot revoke an already copied response.

## Basic screen contracts

| Surface | Hierarchy and state meaning |
| --- | --- |
| Home | A 112px scan aperture, **Review before you sign.**, supporting **Scan a payment request from Vizor.**, and primary **Scan request**. Account 0 and Testnet provide quiet context; omit the technical pool and repeated custody slogans. Account reveal and receive verification are secondary. Never imply radio, pairing, balance or chain success |
| Preparation/protection | Radio preparation is a user checklist. Distinguish disposable assessment, explicit selection and the stored native profile; no preselected profile or silent weaker fallback |
| Create/restore | Explain the native word/backup handoff. Completion requires fresh matching stored inventory before entering Home; Flutter never draws recovery words or OS credentials |
| Account reveal | Warning and acknowledgement precede fresh protected access. Put the actual account QR first, show its exact scope, and provide deliberate Hide; export does not prove pairing |
| Receive check | Stop and freeze capture before fresh native verification. External receive, internal change, not-owned and rejected input have distinct full-address results and next actions |
| Recovery words | One private-viewing task heading, clear exposure warning and acknowledgement, then native access. Keep the protected words, paging and concealment in native controls |
| Recovery guidance | Device failure and possible word exposure remain distinct. Connect and verify the fresh account/address before transferring to it; confirm the transfer before retiring old custody |
| Removal | Explain loss of this phone's signing access before native final intent. During pending or unconfirmed removal use neutral Close removal, preserving exact drain/reconciliation; do not imply that closing reverses committed deletion |
| Security/settings | Show actual stored protection and its limits, recovery actions and observable inventory. Pair **View recovery words** with **Compare with your paper backup** without inventing a backup-status claim or showing internal metadata explanations. Keep device observations collapsed and remove static QR, radio and authentication repetition; no unsupported maintenance or debug controls |

Native privacy, one-use authorization, the original 120-second lifetime and exact concealed-frame acknowledgement/drain remain authoritative on every screen. A visual comparison records theme, viewport, text scale, fixture and source revision separately; widget captures do not replace actual simulator or physical acceptance.

## Do's and Don'ts

- Do derive every reviewed value and ownership claim locally from the parsed request and vault state.
- Do keep the exact immutable scope visible through review, approval, authentication, and signing.
- Do distinguish a single transaction, an independent batch, and a linked TEX plan in both language and structure.
- Do preserve full addresses, exact amounts, per-transaction fees, safe memo rendering, and accessible non-color status cues.
- Don't show balances, fiat prices, history, chain tip, confirmations, sync state, or any other online-wallet dashboard signal.
- Don't use the signet, accent, or success treatment to imply that a payment was sent or confirmed.
- Don't hide a TEX dependency or present its funding and payment transactions as independent items.
- Don't allow a host summary, generic hash, or blind-sign path to replace locally derived transaction review.
- Don't place reviewer chrome, design-status badges, or simulated native controls inside the product UI.
