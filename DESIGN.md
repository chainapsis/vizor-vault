---
version: alpha
name: Vizor Offline Signer
description: Proposed visual contract for the QR-only Android and iOS offline signer.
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
  serif:
    fontFamily: Young Serif
omitted:
  - section: rounded
    reason: The prototype has no governing named radius scale.
  - section: spacing
    reason: The prototype has no governing named spacing scale.
  - section: components
    reason: Component behavior is governed in prose, without a component-token schema.
---

## Overview

The offline signer is a quiet signing instrument for reviewing and authorizing exact transaction requests received from Vizor by QR. It should read as a focused native utility rather than a wallet dashboard: one task, a clear review hierarchy, and no online account activity or market context.

This contract governs the proposed Android and iOS product UI. The HTML wireframe is its current design-review reference, not evidence of Flutter parity or product readiness. The signet-ring motif is confirmed as a concept, while the product name and final logo remain undecided.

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

In dark mode, grouped surfaces use base over the ground screen and address wells return to ground. In light mode, the screen uses base, grouped surfaces use ground, and address wells return to base. Use tonal separation before adding elevation.

## Typography

Geist carries interface text. Regular is the reading weight, medium distinguishes labels and metadata, and semibold establishes titles, amounts, totals, and primary actions. Keep tabular figures for amounts, fees, heights, counts, and progress.

Geist Mono carries full addresses, transaction identifiers, hexadecimal data, and visible code-point labels. Preserve wrapping and legibility; never truncate a value the user must verify.

Young Serif is limited to welcome, locked, and other identity-cover moments. It must not enter transaction review, settings, status copy, or technical data.

## Layout

Build the phone surface around a scrollable content column and an action area that remains in normal document flow when type grows. Content wraps and scrolls without reducing type, clipping disclosures, or hiding actions. Reviewer controls, design-status badges, simulated events, and companion annotations live outside the product surface. Measured device-protection information belongs in the product's security and setup screens.

Make amount and destination the first reading anchors of every payment review. Follow them with the fee, total debit, change, source, expiry, and technical disclosures. Keep full addresses in dedicated monospace wells, and keep expiry and offline limitations visually separate from the main value summary.

An ordinary single-transaction review presents one immutable transaction without batch framing. A general batch review presents the batch-wide transaction count and aggregate debit first, followed by an ordered list whose rows expose each transaction's destination, amount, fee, and full detail. Do not draw connections between independent transactions.

A linked TEX payment uses a continuous path from the account through funding and the wallet-owned temporary address to the TEX recipient. The dependency, per-step fee, per-step expiry, and partial-submission consequence stay visible as properties of the linked plan; the internal funding output is not counted twice in the aggregate debit.

## Elevation & Depth

Create hierarchy with tonal layers, dividers, recessed address wells, and type before shadows. Grouped surfaces remain flat in dark mode and use only restrained separation in light mode. Transaction importance must come from reading order and typography rather than floating-card stacks.

## Shapes

Use the signet ring as the single recurring identity motif for scan, lock, signing, and signed states. Its engraved edge, flat face, and short crimson arc may change state, but the signed impression must mean only that local signing finished. The motif remains provisional artwork and must not be treated as the final logo.

Keep status and step markers geometric and legible without color. Shape changes, icons, text labels, and ordering must preserve meaning in monochrome and forced-color modes.

## Components

**Payment review.** Lead with the exact amount and recipient. Group fee, aggregate debit, and verified change as one value summary. Open memo and fee explanations from content rows so the approval area stays focused.

**Batch review.** State whether the items are independent or linked. Show the exact batch scope before approval and make every constituent transaction reachable for full review. For independent batches, use an ordered transaction list and per-item disclosure. For TEX, use the dependency rail and step language; payment steps, QR rounds, and camera frames are distinct concepts.

**Approval actions.** Give each screen one filled primary action. Use quiet buttons or rows for secondary navigation, discard, and supporting detail. Approval applies to the immutable review already shown; the following OS authentication surface controls key access and does not approve transaction content.

**Addresses and technical data.** Show complete values in monospace with wrapping. Mark locally verified ownership with text and an icon. Render memo controls visibly and isolate bidirectional text.

**Receive checks.** Only external ownership may use **Receive address verified**. Give internal change and not-owned results distinct text and icons, the full canonical address, the fixed account/network/pool and a clear next action. Ownership does not authenticate Vizor or establish balances or confirmations. Hide private results before returning home; never add clipboard or share export to this flow.

**Errors and results.** Use one status mark, one direct headline, one explanatory sentence, and one next action. When a mismatch explains the rejection, compare the request with this signer. A failed or stopped batch exports no partial response. Signed means the signer's work is complete; broadcast, confirmation, and partial-submission recovery belong to Vizor.

**QR and native handoffs.** QR surfaces identify their direction and payload role without implying network activity. Camera permission, key authentication, and recovery-word entry are native handoffs; the app UI must not imitate credential collection.

**Signed response.** Give the QR a white four-module quiet zone and square black modules in every theme. Keep the exact signed payment details available. Use **Vizor scanned it** for the user's handoff acknowledgement and a separate **Discard response** action. Clear the QR and finish exact native cleanup before showing **Signed locally** and **Back to home**. The acknowledgement cannot prove that Vizor received, submitted or confirmed a payment.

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
