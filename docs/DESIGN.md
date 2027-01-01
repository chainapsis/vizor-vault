# Vizor Vault Design System

Shared design tokens, components and motion live in code and tests; this file records only cross-cutting design invariants that code cannot express on its own.

## Authoritative code owners

- **Flutter themes** in `app/lib/core/design/theme/` use `tokens.dart` for `VaultColors`, spacing and radii, `typography.dart` for `VaultType`, `design_tokens.dart` for sizing and motion, and `app_theme.dart` for the Material `ColorScheme`.
- **Native presentation** uses `app/ios/Runner/NativeSecretPresentation.swift` for `IOSRecoveryStyle`, `app/ios/Runner/ScanPreviewPresentation.swift` for the cover mark and `app/android/app/src/main/kotlin/com/keplr/vizor/vault/NativeVizorPresentation.kt` for Android cover styling.
- **Components & motion**: `app/lib/core/design/widgets/`, `app/lib/core/design/motion/`, `app/lib/core/design/haptics.dart`
- **Copy & routes**: `app/lib/app/product_shell.dart`, `app/lib/app/app_navigation.dart`, `app/lib/app/scan_routes.dart`, `app/lib/app/setup_shell.dart`, `app/lib/core/copy/`, `app/ios/Runner/Localizable.xcstrings`, `app/android/app/src/main/res/values/strings.xml`
- **Icons**: [app/design/icons/README.md](../app/design/icons/README.md) (verified by `python3 -I -B scripts/generate-vault-icons.py --check`)

## Design invariants

- **Appearance and themes**: Persist one app-wide, non-secret theme preference (`system`, `light`, or `dark`) and apply it consistently across Flutter, native launch/privacy surfaces, and system bar content (`system` follows the device appearance; see [ARCHITECTURE.md](ARCHITECTURE.md#app-appearance) for startup read timing). Match system bar content to the displayed surface.
- **Semantic roles**: Use `VaultColors` semantic roles rather than raw hex literals. Pair status colors with an icon or explicit status text. Reserve `danger` for PIN errors, wait states and vault removal. Draw QR modules in black on a light plate (`#FFFFFF` light, `#EBEBEB` dark).
- **Launch and privacy cover continuity**. Match the launch ground (`VaultLaunchGround` / `vault_launch_ground`) and center the mark on the native cover and Flutter waiting surface. The cover tile is 88 logical units across with 20-unit corners (pt on iOS, dp on Android). Android 12+ also supplies a system splash icon. Keep the cover in place during fault handling and lifecycle pauses.
- **Product language**. Call a local slot a *vault*, the 24 words the *secret passphrase*, the companion app *Vizor Wallet* and an account opened with an additional BIP39 passphrase a *passphrase account*. Name an address or its funds from one table: *Shielded*, *Shielded · old keys*, *Shielded · Hybrid*, *Transparent* and *Transparent · Post-quantum*. Shielded funds on new keys and standard transparent ones carry no qualifier, so a key upgrade moves *Shielded · old keys* to *Shielded*. In a sentence, say *post-quantum transparent*. There are two pool signs, shielded and transparent. Every transparent kind uses the transparent pool sign and warning ink. Keep stored field names, accessibility identifiers and native methods as technical identifiers.
- **Whole addresses**: Where a screen shows a whole address, it is one wrapping string that is never grouped, shaded or shortened. The exception is a hybrid address, the only kind longer than 512 characters. Check an address and the review's recipient card open it as its first and last 24 characters, with a *Show full address* control that shows every character in place until *Hide full address* folds it again. Transaction details always show it whole.
- **Result pages**: Center the badge, heading, guidance and inline support together above the action dock. Let the group scroll when expanded details or larger text need more room.
- **No screen-specific overrides**: Do not add screen-specific title fitting or size overrides; update shared components and tests in `app/test/` instead.

### Unlock method and optional Vault keyboard

PIN and password entry, keyboard preference, and the optional in-app Vault keyboard follow the operation-scoped credential boundary in [ARCHITECTURE.md](ARCHITECTURE.md#operation-scoped-credential-boundary) and [SECURITY.md](SECURITY.md#flutter-credential-entry). Screen-specific layouts, haptics, and state transitions are owned by `app/lib/core/design/widgets/secret_text_field.dart`, `app/lib/features/`, and their unit/widget tests.
