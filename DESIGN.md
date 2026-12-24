# Vizor Vault Design System

Shared design tokens, components and motion live in code and tests; this file records only cross-cutting design invariants that code cannot express on its own.

## Authoritative code owners

- **Colors, typography, spacing, radii & themes**: `app/lib/core/design/theme/tokens.dart` (`VaultColors`, derived Material `ColorScheme`), `app/ios/Runner/NativeSecretPresentation.swift`, `app/android/app/src/main/kotlin/com/keplr/vizor/vault/NativeVizorPresentation.kt`
- **Components & motion**: `app/lib/core/design/widgets/`, `app/lib/core/design/motion/`, `app/lib/core/design/haptics.dart`
- **Copy & routes**: `app/lib/app/product_shell.dart`, `app/lib/app/app_navigation.dart`, `app/lib/app/scan_routes.dart`, `app/lib/app/setup_shell.dart`, `app/lib/core/copy/`, `app/ios/Runner/Localizable.xcstrings`, `app/android/app/src/main/res/values/strings.xml`
- **Icons**: [design/icons/README.md](design/icons/README.md) (verified by `scripts/generate-vault-icons.py --check`)

## Design invariants

- **Appearance and themes**: Persist one app-wide, non-secret theme preference (`system`, `light`, or `dark`) and apply it consistently across Flutter, native screens, and system bar content. `system` follows the device appearance. The launch screen starts in the system appearance. On iOS, the first window waits up to `launchReadBudget` for the stored theme before its first frame. If the read times out or fails, iOS uses `system` until the channel read succeeds. Android starts with an `AppTheme.SYSTEM` snapshot and applies the stored theme after a successful channel read. Match system bar content to the displayed surface.
- **Semantic roles**: Use `VaultColors` semantic roles rather than raw hex literals. Pair status colors with an icon or explicit status text. Reserve `danger` for PIN errors, wait states and vault removal. Draw QR modules in black on a light plate (`#FFFFFF` light, `#EBEBEB` dark).
- **Launch & privacy cover continuity**: The launch screen (`VaultLaunchGround` / `vault_launch_ground`), native privacy cover, and Flutter waiting surface share the same 88pt tile with 20pt corners centered on canvas so cross-fades are seamless. Fault guidance or lifecycle pause never releases the privacy cover early.
- **Product language**: Call a local slot a *vault*, the 24 words the *secret passphrase*, the connected app *Vizor Wallet*, and a hidden vault's passphrase an *extra word* (mention "BIP39 passphrase" once in its explanation). Keep stored field names, accessibility identifiers and native methods as technical identifiers.
- **Result pages**: Center the badge, heading, guidance and inline support together above the action dock. Let the group scroll when expanded details or larger text need more room.
- **No screen-specific overrides**: Do not add screen-specific title fitting or size overrides; update shared components and tests in `app/test/` instead.

### Unlock method and optional Vault keyboard

PIN and password entry, keyboard preference, and the optional in-app Vault keyboard follow the operation-scoped credential boundary in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#operation-scoped-credential-boundary) and [docs/SECURITY.md](docs/SECURITY.md#flutter-credential-entry). Screen-specific layouts, haptics, and state transitions are owned by `app/lib/core/design/widgets/secret_text_field.dart`, `app/lib/features/`, native credential views, and their unit/widget tests.
