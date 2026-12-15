import '../../../core/design/accessibility/vault_semantic_ids.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../model/setup_lock_options.dart';

class SetupLockScreen extends StatelessWidget {
  const SetupLockScreen({
    super.key,
    required this.method,
    required this.useBiometrics,
    required this.biometricName,
    required this.biometricAvailability,
    required this.onMethodChanged,
    required this.onUseBiometricsChanged,
    required this.onContinue,
    required this.onBack,
  });

  final SetupCredentialMethod method;
  final bool useBiometrics;
  final String biometricName;
  final SetupBiometricAvailability biometricAvailability;
  final ValueChanged<SetupCredentialMethod>? onMethodChanged;
  final ValueChanged<bool>? onUseBiometricsChanged;
  final VoidCallback? onContinue;
  final VoidCallback? onBack;

  static const _contentWidth = 520.0;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the progress bar, Continue dock and one scrollable choice.
    minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(100)),
    child: _page(),
  );

  Widget _page() => VaultIdentifiedSemantics(
    identifier: VaultSemanticIds.screenSetupLock,
    child: StepScaffold(
      progress: SetupStage.lock.at(SetupLockProgress.unlockMethod),
      title: 'How do you want to unlock Vizor Vault?',
      titleMaxWidth: _contentWidth,
      showBack: onBack != null,
      onBack: onBack,
      handlesSystemBack: false,
      content: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _contentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _MethodChoice(
                  identifier: VaultSemanticIds.setupLockMethodPin,
                  title: '6-digit PIN',
                  detail: 'Fast to enter · 1 PIN per vault',
                  icon: VaultIcons.pin,
                  selected: method == SetupCredentialMethod.pin,
                  onPressed: onMethodChanged == null
                      ? null
                      : () => onMethodChanged!(SetupCredentialMethod.pin),
                ),
                const SizedBox(height: 10),
                _MethodChoice(
                  identifier: VaultSemanticIds.setupLockMethodPassword,
                  title: 'Password',
                  detail: 'Letters, numbers and symbols.',
                  icon: VaultIcons.password,
                  selected: method == SetupCredentialMethod.password,
                  onPressed: onMethodChanged == null
                      ? null
                      : () => onMethodChanged!(SetupCredentialMethod.password),
                ),
                if (biometricAvailability !=
                    SetupBiometricAvailability.noHardware) ...[
                  const SizedBox(height: 28),
                  const SectionLabel('Extra security'),
                  _BiometricChoice(
                    name: biometricName,
                    availability: biometricAvailability,
                    value: useBiometrics,
                    onChanged: onUseBiometricsChanged,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
      actions: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _contentWidth),
            child: VaultButton(
              identifier: VaultSemanticIds.setupLockContinue,
              label: ScreenCopy.continueAction,
              onPressed: onContinue,
            ),
          ),
        ),
      ],
    ),
  );
}

class _MethodChoice extends StatelessWidget {
  const _MethodChoice({
    required this.identifier,
    required this.title,
    required this.detail,
    required this.icon,
    required this.selected,
    required this.onPressed,
  });

  final String identifier;
  final String title;
  final String detail;
  final IconData icon;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final stacked = MediaQuery.textScalerOf(context).scale(17) > 25.5;
    final opacity = onPressed == null ? .4 : 1.0;
    final leading = Opacity(
      opacity: opacity,
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 22, color: c.ink),
      ),
    );
    final radio = Opacity(
      opacity: opacity,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? c.ink : c.inkTertiary,
            width: selected ? 7 : 1.5,
          ),
        ),
      ),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Opacity(
          opacity: opacity,
          child: Text(
            title,
            style: context.type.headline.copyWith(color: c.ink),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          detail,
          style: context.type.callout.copyWith(color: c.inkSecondary),
        ),
      ],
    );
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        child: Pressable(
          identifier: identifier,
          semanticLabel: '$title. $detail',
          checked: selected,
          onPressed: onPressed == null
              ? null
              : () {
                  Haptics.pick();
                  onPressed!();
                },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 100),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: c.surface,
                shadows: VaultShadows.raised(c),
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(VaultRadius.card),
                  side: selected
                      ? BorderSide(color: c.ink, width: 3)
                      : BorderSide.none,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: stacked
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [leading, const Spacer(), radio]),
                          const SizedBox(height: 12),
                          words,
                        ],
                      )
                    : Row(
                        children: [
                          leading,
                          const SizedBox(width: 14),
                          Expanded(child: words),
                          const SizedBox(width: 12),
                          radio,
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BiometricChoice extends StatelessWidget {
  const _BiometricChoice({
    required this.name,
    required this.availability,
    required this.value,
    required this.onChanged,
  });

  final String name;
  final SetupBiometricAvailability availability;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final available = availability == SetupBiometricAvailability.available;
    final android = Theme.of(context).platform == TargetPlatform.android;
    final detail = switch (availability) {
      SetupBiometricAvailability.available =>
        'An extra check after your PIN or password.',
      SetupBiometricAvailability.notEnrolled =>
        android
            ? 'Set up a strong fingerprint or face on this phone first.'
            : "$name isn't set up on this device.",
      SetupBiometricAvailability.lockedOut =>
        name == 'Biometrics'
            ? 'Biometrics are temporarily locked.'
            : '$name is temporarily locked.',
      SetupBiometricAvailability.unavailable => ShellCopy.biometricUnavailable(
        name,
        android: android,
      ),
      SetupBiometricAvailability.noHardware => '',
    };
    final c = context.colors;
    final flip = !available || onChanged == null
        ? null
        : (bool next) {
            Haptics.toggle();
            onChanged!(next);
          };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: const ValueKey(VaultSemanticIds.setupLockBiometricsSwitch),
          identifier: VaultSemanticIds.setupLockBiometricsSwitch,
          label: 'Use $name after the PIN or password',
          hint: detail,
          toggled: value,
          enabled: flip != null,
          onTap: flip == null ? null : () => flip(!value),
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: flip == null ? null : () => flip(!value),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: c.surface,
                shadows: VaultShadows.raised(c),
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(VaultRadius.card),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            style: context.type.headline.copyWith(
                              color: available ? c.ink : c.inkSecondary,
                            ),
                          ),
                        ),
                        Switch.adaptive(
                          value: value,
                          onChanged: flip,
                          activeTrackColor: c.ok,
                        ),
                      ],
                    ),
                    Text(
                      detail,
                      style: context.type.callout.copyWith(
                        color: c.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!available) ...[
          const SizedBox(height: 12),
          Text(
            'You can turn this on later in Settings › Unlock method.',
            style: context.type.footnote.copyWith(color: c.inkSecondary),
          ),
        ],
      ],
    );
  }
}
