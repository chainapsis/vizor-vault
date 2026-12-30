import '../../settings/state/pin_shuffle_controller.dart';
import '../../../core/design/widgets/settings_toggle.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_text_link.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../model/setup_lock_options.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/copy/biometric_policy_copy.dart';

class SetupLockScreen extends StatelessWidget {
  const SetupLockScreen({
    super.key,
    this.shuffle,
    this.onShuffleChanged,
    this.shuffleError,
    this.onShuffleRetry,
    required this.method,
    required this.useBiometrics,
    required this.biometricName,
    required this.biometricAvailability,
    required this.onMethodChanged,
    required this.onUseBiometricsChanged,
    required this.onContinue,
    required this.onBack,
  });

  final bool? shuffle;
  final String? shuffleError;
  final ValueChanged<bool>? onShuffleChanged;
  final VoidCallback? onShuffleRetry;
  bool get showShuffle =>
      shuffle != null && method == SetupCredentialMethod.pin;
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
    minimum: VaultTaskMinimum.withContent(context, 100),
    child: _page(context),
  );

  Widget _page(BuildContext context) => VaultIdentifiedSemantics(
    identifier: VaultSemanticIds.screenSetupLock,
    child: StepScaffold(
      progress: SetupStage.lock.at(SetupLockProgress.unlockMethod),
      title: l10n.howDoYouWantToUnlock,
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
                  title: l10n.sixDigitPin,
                  detail: l10n.fastToEnter1PinPer,
                  icon: VaultIcons.pin,
                  selected: method == SetupCredentialMethod.pin,
                  onPressed: onMethodChanged == null
                      ? null
                      : () => onMethodChanged!(SetupCredentialMethod.pin),
                ),
                const SizedBox(height: 10),
                _MethodChoice(
                  identifier: VaultSemanticIds.setupLockMethodPassword,
                  title: l10n.password,
                  detail: l10n.lettersNumbersAndSymbols,
                  icon: VaultIcons.password,
                  selected: method == SetupCredentialMethod.password,
                  onPressed: onMethodChanged == null
                      ? null
                      : () => onMethodChanged!(SetupCredentialMethod.password),
                ),
                _SecurityExpansion(
                  child:
                      showShuffle ||
                          biometricAvailability !=
                              SetupBiometricAvailability.noHardware
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 28),
                            SectionLabel(l10n.extraSecurity),
                            _SecurityChoices(
                              shuffle: showShuffle ? shuffle : null,
                              shuffleError: shuffleError,
                              onShuffleRetry: onShuffleRetry,
                              onShuffleChanged: onShuffleChanged,
                              name: biometricName,
                              availability: biometricAvailability,
                              value: useBiometrics,
                              onChanged: onUseBiometricsChanged,
                            ),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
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
      child: AnimatedContainer(
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.press,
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
          semanticLabel: '$title${vaultLanguage.sentenceEnd}$detail',
          checked: selected,
          onPressed: onPressed == null
              ? null
              : () {
                  Haptics.pick();
                  onPressed!();
                },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 100),
            child: AnimatedContainer(
              duration: VaultMotion.reduced(context)
                  ? Duration.zero
                  : VaultMotion.press,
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

class _SecurityChoices extends StatelessWidget {
  final bool? shuffle;
  final String? shuffleError;
  final ValueChanged<bool>? onShuffleChanged;
  final VoidCallback? onShuffleRetry;
  const _SecurityChoices({
    required this.shuffle,
    required this.shuffleError,
    required this.onShuffleRetry,
    required this.onShuffleChanged,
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
      SetupBiometricAvailability.available => l10n.anExtraCheckAfterYourPin,
      SetupBiometricAvailability.notEnrolled =>
        android
            ? l10n.setUpAStrongFingerprintOr
            : l10n.biometricNotSetUp(biometricLabel(name)),
      SetupBiometricAvailability.lockedOut =>
        name == 'Biometrics'
            ? l10n.biometricsAreTemporarilyLocked
            : l10n.biometricLocked(biometricLabel(name)),
      SetupBiometricAvailability.unavailable => ShellCopy.biometricUnavailable(
        name,
        android: android,
      ),
      SetupBiometricAvailability.noHardware => '',
    };
    final c = context.colors;
    final biometric = availability != SetupBiometricAvailability.noHardware;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shadows: VaultShadows.raised(c),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
          ),
          child: Column(
            children: [
              if (biometric)
                _choice(
                  context,
                  VaultSemanticIds.setupLockBiometricsSwitch,
                  biometricLabel(name),
                  l10n.useBiometricAfterCredential(biometricLabel(name)),
                  detail,
                  value,
                  available ? onChanged : null,
                  available: available,
                ),
              if (shuffle case final enabled?) ...[
                if (biometric)
                  Divider(
                    height: 1,
                    indent: 18,
                    endIndent: 18,
                    color: c.hairline,
                  ),
                if (shuffleError == PinShuffleCopy.readError)
                  VaultTextLink(
                    onPressed: onShuffleRetry,
                    child: Text(l10n.couldntLoadThePinKeypadSettingTryAgain),
                  )
                else
                  _choice(
                    context,
                    VaultSemanticIds.setupPinShuffle,
                    PinShuffleCopy.title,
                    PinShuffleCopy.title,
                    shuffleError ?? PinShuffleCopy.detail,
                    enabled,
                    onShuffleChanged,
                  ),
              ],
            ],
          ),
        ),
        if (biometric && !available) ...[
          const SizedBox(height: 12),
          Text(
            l10n.youCanTurnThisOnLater,
            style: context.type.footnote.copyWith(color: c.inkSecondary),
          ),
        ],
      ],
    );
  }

  Widget _choice(
    BuildContext context,
    String id,
    String title,
    String label,
    String detail,
    bool selected,
    ValueChanged<bool>? changed, {
    bool available = true,
  }) {
    final c = context.colors;
    final flip = changed == null
        ? null
        : (bool next) {
            Haptics.toggle();
            changed(next);
          };
    return Semantics(
      key: ValueKey(id),
      identifier: id,
      label: label,
      hint: detail,
      toggled: selected,
      enabled: flip != null,
      onTap: flip == null ? null : () => flip(!selected),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: flip == null ? null : () => flip(!selected),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: context.type.headline.copyWith(
                        color: available ? c.ink : c.inkSecondary,
                      ),
                    ),
                  ),
                  VaultSettingsToggle(
                    value: selected,
                    available: available && flip != null,
                    onChanged: flip,
                  ),
                ],
              ),
              Text(
                detail,
                style: context.type.callout.copyWith(color: c.inkSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SecurityExpansion extends StatelessWidget {
  const _SecurityExpansion({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => VaultMotion.reduced(context)
      ? child
      : AnimatedSize(
          alignment: Alignment.topCenter,
          duration: VaultMotion.disclosure,
          curve: VaultMotion.easeOut,
          child: child,
        );
}
