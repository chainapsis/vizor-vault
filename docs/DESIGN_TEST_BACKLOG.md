# Screen guidance awaiting test conversion

This is a non-routed backlog, not a required agent entry point or a new product contract. Covered screen rules now live in their tests. Shared tokens, components and motion remain in DESIGN.md. The remaining rules below require native verification, editorial judgment or resolution of a documented implementation difference; their presence does not authorize a product change.

### Settings and wallet actions

**Unresolved implementation difference.**

> On iOS, separate **Vault checked** and **You check**.

Observed: Shared device_check_groups.dart renders "Vizor Vault checks" and "You confirm" on both platforms.

**Unresolved implementation difference.**

> On Android, use **This phone now**.

Observed: Shared device_check_groups.dart renders "Vizor Vault checks" and "You confirm" on both platforms.

### Connect and addresses

**Unresolved implementation difference.**

> Use the17/22 navigation title,272pt preferred QR plate,20pt gap before13pt metadata rows,and12pt before the dashed warning.

Observed: DetailRow uses the 17/24 body role, not 13-point metadata (review_parts.dart); plate and navigation portions remain covered.

**Unresolved implementation difference.**

> A timed account display retains its centered body title, compact metadata layout and timer eight points below the QR/control card.

Observed: Timed and untimed pages share the navigation title "Vault QR code"; timed page has no separate centered body title. The timer gap is implemented as 8 points.

**Unresolved implementation difference.**

> Its full warning retains the outlined amber mark and ordinary text wrapping; designed QR pages keep the filled warning and balanced copy.

Observed: Both timed and untimed account pages use the same filled WarnMark and default balanced BadgeNote, rather than a timed-only outlined/plain variant.

**Unresolved implementation difference.**

> Native-only certainty, change, partial, availability and network outcomes retain their 16-point gutter, existing result sizes, prefix-aware address groups and action dock.

Observed: Non-designed/unavailable address results use _AddressOutcome/ResultScaffold and a 24-point gutter, rather than retaining the prior 16-point result layout.

### Page, card and warning roles

**Judgment retained.** Use the darker crimson ink role for small text, and reserve the accent for symbols.

Why: Choose crimson text and symbol roles by semantic context. A universal token-usage assertion cannot decide which content deserves the accent; review each new use.

### Product language

**Judgment retained.** A local slot is a vault. The 24 words are the secret passphrase. A hidden vault uses an extra word, called a BIP39 passphrase once in its explanation. Use Vizor Wallet for the connected app. Keep the names of stored fields, accessibility identifiers and native methods as technical identifiers.

Why: Terminology and identifier naming remain editorial/API review rules: fixed-string tests cannot judge every future phrase or whether an identifier is a stored contract. Existing concrete copy assertions remain in their screen tests.

**Unresolved implementation difference.**

> Payment review, receive address and address verdicts share aligned address columns.

Observed: Primary payment PayeeCard/AddressBlock, receive and designed verdicts use aligned columns, but some reachable payment review details still use ordinary VaultChunkedValue wrapping (for example SpendReviewDetails retained-output addresses and SigningIntentReview transaction details). Keep the broad rule rather than treating signing-account alignment as address coverage; no product layout is changed.

### Settings presentation

**Judgment retained.** Native shadow roles are platform adaptations rather than a proven four-layer shadow match. The exact-space warning keeps its existing native label treatment; exact comparison alone does not supply a designed warning. Do not add screen-specific title fitting or size overrides.

Why: Platform shadow equivalence needs visual judgment on each native renderer; a numeric shadow match is not proof of visual equivalence. A warning's meaning and label treatment require design/content judgment; byte-for-byte comparison alone does not establish the intended visual warning. Future screen-specific fitting/override proposals require design review; shared heading and word-fit behavior is already executable, but organizational policy is not a finite rendering predicate.

**Native scope still unconverted.** Android public-presentation tests cover the hidden header, masked cards, border timing, feedback, finishing button and shared phrase card. They do not establish iOS parity or the complete Android phrase-overlay header. Native validation/clearing/concealment authority also remains outside these public fixtures. Retain these cross-platform rules until the missing platform/boundary tests exist:

- Native phrase and hidden-vault headers have 10 pt sides, 48 pt control slots and a growing system headline title.

- Phrase keeps all 24 words in one native grid; the complete range and count stack before either label fragments.

- Hidden entry groups each native masked field in a raised 16 pt card, with a footnote label, body input and 3 pt focus border.

- Animate only its public border color over 180 ms with the shared ease-out; Reduce Motion applies it immediately.

- Keep native validation, focus, clearing and concealment authority.

- Do not add a Show/Hide interaction or a second plaintext representation.

- The actual hidden-vault mismatch retains its 16/22 medium message and 34-point reserve.

- Native input, composition and limit feedback wraps at 16/22.

- Finishing uses the initiating Open button as described above.

### Blocking results and recovery guidance

**Unresolved implementation difference.**

> Blocking request outcomes and refusals use ResultScaffold: the hero stands 28 pt above a centered title30/36 and lead20/26 medium detail with20pt between, and the hero and words are centered together in the room above the foot, at least 24 pt below the bar; then plain green 18/24 semibold assurance with26pt shield and36pt clearance above actions.

Observed: New tests verify hero/title/detail/assurance typography. Original 36-point action clearance is ambiguous: assurance row to button is 40 (36 foot padding + 4 dock padding), text to button measured 41. Preserve rule rather than silently redefine the measurement.

**Unresolved implementation difference.**

> Native-only storage, recovery guidance, phrase consent, capacity and confirmed removal keep their existing presentation, 16-point page gutter and 68-point navigation slots.

Observed: Recovery retains 16-point/68-point chrome, but capacity and confirmed removal now use ResultScaffold with 24-point sides; the combined native-only presentation rule no longer holds across all listed screens.

**Unresolved implementation difference.**

> Capacity keeps its title/body and Done callback without an invented result badge.

Observed: WalletFullScreen currently supplies a warning ResultBadge to ResultScaffold, contrary to the no-invented-result-badge rule. Title/body/Done are covered; product and original rule are unchanged.
