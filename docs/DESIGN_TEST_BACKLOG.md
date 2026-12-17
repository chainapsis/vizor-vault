# Screen guidance awaiting test conversion

This is a non-routed backlog, not a required agent entry point or a new product contract. Covered screen rules now live in their tests. Shared tokens, components and motion remain in DESIGN.md. The remaining rules below require editorial judgment; their presence does not authorize a product change.

### Page, card and warning roles

**Judgment retained.** Use the darker crimson ink role for small text, and reserve the accent for symbols.

Why: Choose crimson text and symbol roles by semantic context. A universal token-usage assertion cannot decide which content deserves the accent; review each new use.

### Product language

**Judgment retained.** A local slot is a vault. The 24 words are the secret passphrase. A hidden vault uses an extra word, called a BIP39 passphrase once in its explanation. Use Vizor Wallet for the connected app. Keep the names of stored fields, accessibility identifiers and native methods as technical identifiers.

Why: Terminology and identifier naming remain editorial/API review rules: fixed-string tests cannot judge every future phrase or whether an identifier is a stored contract. Existing concrete copy assertions remain in their screen tests.

### Settings presentation

**Judgment retained.** Review shadow rendering on each platform and the exact-space warning in context. Do not add screen-specific title fitting or size overrides.

Why: Platform shadow equivalence needs visual judgment on each native renderer; a numeric shadow match is not proof of visual equivalence. A warning's meaning and label treatment require design/content judgment; byte-for-byte comparison alone does not establish the intended visual warning. Future screen-specific fitting/override proposals require design review; shared heading and word-fit behavior is already executable, but organizational policy is not a finite rendering predicate.
