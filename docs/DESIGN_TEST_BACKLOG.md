# Screen guidance awaiting test conversion

This is a non-routed backlog, not a required agent entry point or a new product contract. Covered screen rules now live in their tests. Shared tokens, components and motion remain in DESIGN.md. The remaining rules below require native verification or editorial judgment; their presence does not authorize a product change.

### Page, card and warning roles

**Judgment retained.** Use the darker crimson ink role for small text, and reserve the accent for symbols.

Why: Choose crimson text and symbol roles by semantic context. A universal token-usage assertion cannot decide which content deserves the accent; review each new use.

### Product language

**Judgment retained.** A local slot is a vault. The 24 words are the secret passphrase. A hidden vault uses an extra word, called a BIP39 passphrase once in its explanation. Use Vizor Wallet for the connected app. Keep the names of stored fields, accessibility identifiers and native methods as technical identifiers.

Why: Terminology and identifier naming remain editorial/API review rules: fixed-string tests cannot judge every future phrase or whether an identifier is a stored contract. Existing concrete copy assertions remain in their screen tests.

### Settings presentation

**Judgment retained.** Native shadow roles are platform adaptations rather than a proven four-layer shadow match. The exact-space warning keeps its existing native label treatment; exact comparison alone does not supply a designed warning. Do not add screen-specific title fitting or size overrides.

Why: Platform shadow equivalence needs visual judgment on each native renderer; a numeric shadow match is not proof of visual equivalence. A warning's meaning and label treatment require design/content judgment; byte-for-byte comparison alone does not establish the intended visual warning. Future screen-specific fitting/override proposals require design review; shared heading and word-fit behavior is already executable, but organizational policy is not a finite rendering predicate.

**Native scope still unconverted.** Android public-presentation tests cover the hidden header, masked cards, border timing, feedback and finishing button. The current shared W display is covered by all 24 position nodes and phone/tablet reflow checks in app/test/word_display_screen_test.dart, using a non-mnemonic public fixture. The removed native range/count-header stacking rule below has no equivalent in the current W card and remains unconverted. These tests do not establish iOS native parity or the complete Android phrase-overlay header. Native validation/clearing/concealment authority also remains outside these public fixtures. Retain these cross-platform rules until the missing platform/boundary tests exist:

- Native phrase and hidden-vault headers have 10 pt sides, 48 pt control slots and a growing system headline title.

- Phrase keeps all 24 words in one native grid; the complete range and count stack before either label fragments.

- Hidden entry groups each native masked field in a raised 16 pt card, with a footnote label, body input and 3 pt focus border.

- Animate only its public border color over 180 ms with the shared ease-out; Reduce Motion applies it immediately.

- Keep native validation, focus, clearing and concealment authority.

- Do not add a Show/Hide interaction or a second plaintext representation.

- The actual hidden-vault mismatch retains its 16/22 medium message and 34-point reserve.

- Native input, composition and limit feedback wraps at 16/22.

- Finishing uses the initiating Open button as described above.
