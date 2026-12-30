import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_text_action.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/native_client.dart';
import '../../wallet/native/vault_client.dart';
import '../../wallet/screens/wallet_entry_public_screen.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/copy/biometric_policy_copy.dart';

class VaultSigningSettingsScreen extends StatefulWidget {
  const VaultSigningSettingsScreen({
    super.key,
    required this.controller,
    required this.initialReadFailed,
    required this.onChanged,
    required this.onOpenUnlockMethod,
    this.initial,
  });

  final AppController controller;
  final VaultSigningSettings? initial;
  final bool initialReadFailed;
  final ValueChanged<VaultSigningSettings?> onChanged;
  final Future<void> Function() onOpenUnlockMethod;

  @override
  State<VaultSigningSettingsScreen> createState() =>
      _VaultSigningSettingsScreenState();
}

class _VaultSigningSettingsScreenState
    extends State<VaultSigningSettingsScreen> {
  late final int _epoch = widget.controller.walletPresentationEpoch;
  late VaultSigningSettings? _settings = widget.initial;
  late VaultSigningPolicy? _draft = widget.initial?.policy;
  late bool _failed = widget.initialReadFailed;
  bool _hasEntered = false;
  bool _onStage = false;
  bool _revealFirstEntry = false;
  bool _reading = false;
  bool _saving = false;
  bool _openingUnlockMethod = false;
  bool _saveBecameInactive = false;
  bool _readBecameInactive = false;
  bool _refreshAfterResume = false;
  Completer<void>? _savePresentation;
  int _readGeneration = 0;

  bool get _backFenced =>
      _saving || _openingUnlockMethod || widget.controller.busy;

  bool get _current =>
      mounted &&
      _epoch == widget.controller.walletPresentationEpoch &&
      widget.controller.stage == AppStage.shell &&
      widget.controller.section == AppSection.settings &&
      !widget.controller.hasPassphraseWallet;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current) unawaited(_refresh());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onStage = TickerMode.valuesOf(context).enabled;
    if (onStage && !_onStage) {
      _revealFirstEntry = !_hasEntered;
      _hasEntered = true;
    } else if (!onStage) {
      _revealFirstEntry = false;
    }
    _onStage = onStage;
  }

  void _controllerChanged() {
    if (_saving && !widget.controller.isActive) _saveBecameInactive = true;
    if (_reading && !widget.controller.isActive) _readBecameInactive = true;
    if (!_refreshAfterResume ||
        _reading ||
        _saving ||
        _openingUnlockMethod ||
        !_current ||
        !widget.controller.canManageWalletSecurity) {
      return;
    }
    unawaited(_refresh(preserveDraft: false));
  }

  Future<void> _refresh({bool preserveDraft = true}) async {
    if (!_current || _reading || _saving || _openingUnlockMethod) return;
    final generation = ++_readGeneration;
    final recoveringSave = _refreshAfterResume && !preserveDraft;
    _readBecameInactive = false;
    setState(() {
      _reading = true;
      _failed = false;
    });
    final settings = await widget.controller.readVaultSigningSettings();
    if (!_current || generation != _readGeneration) return;
    setState(() => _reading = false);
    if (settings == null && _readBecameInactive) {
      _refreshAfterResume = true;
      _controllerChanged();
      return;
    }
    if (recoveringSave) _refreshAfterResume = false;
    _accept(settings, preserveDraft: preserveDraft);
  }

  void _accept(VaultSigningSettings? settings, {bool preserveDraft = false}) {
    setState(() {
      if (!preserveDraft ||
          _draft == null ||
          _draft == _settings?.policy ||
          settings == null ||
          (!settings.biometricEnabled &&
              _draft == VaultSigningPolicy.credentialThenBiometrics)) {
        _draft = settings?.policy;
      }
      _settings = settings;
      _failed = settings == null;
    });
    widget.onChanged(settings);
    _finishPresentation();
  }

  void _finishPresentation() {
    final presentation = _savePresentation;
    _savePresentation = null;
    if (presentation != null && !presentation.isCompleted) {
      presentation.complete();
    }
  }

  Future<void> _save() async {
    final policy = _draft;
    if (!_current ||
        _saving ||
        _openingUnlockMethod ||
        policy == null ||
        policy == _settings?.policy ||
        !widget.controller.canManageWalletSecurity) {
      return;
    }
    ++_readGeneration;
    _saveBecameInactive = false;
    _refreshAfterResume = false;
    setState(() {
      _saving = true;
      _reading = false;
    });
    VaultSigningSettings? settings;
    final presentation = _savePresentation = Completer<void>();
    try {
      settings = await widget.controller.configureVaultSigningSettings(
        policy,
        resultPresentation: presentation.future,
      );
    } on NativeFailure {
      if (_current) {
        settings = await widget.controller.readVaultSigningSettings();
      }
    } finally {
      if (_current) {
        setState(() => _saving = false);
        if (settings == null && _saveBecameInactive) {
          _refreshAfterResume = true;
          _controllerChanged();
        } else {
          _accept(settings);
        }
      } else {
        _finishPresentation();
      }
    }
  }

  Future<void> _openUnlockMethod() async {
    if (!_current ||
        _saving ||
        _openingUnlockMethod ||
        !widget.controller.canManageWalletSecurity) {
      return;
    }
    ++_readGeneration;
    setState(() {
      _openingUnlockMethod = true;
      _reading = false;
    });
    try {
      await widget.onOpenUnlockMethod();
    } finally {
      if (mounted) setState(() => _openingUnlockMethod = false);
      if (_current) {
        // Observe enrollment/policy after the real destination returns. Never
        // enable a factor, choose a policy or replay its authorization here.
        _refreshAfterResume = true;
        _controllerChanged();
      }
    }
  }

  @override
  void dispose() {
    _finishPresentation();
    widget.controller.removeListener(_controllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      if (_saveBecameInactive && (_saving || _refreshAfterResume)) {
        return const WalletEntryPublicScreen(
          state: WalletEntryPublicState.waiting,
        );
      }
      final settings =
          _epoch == widget.controller.walletPresentationEpoch &&
              widget.controller.hasLockedVault
          ? _settings
          : null;
      final active =
          !_saving &&
          !_openingUnlockMethod &&
          widget.controller.canManageWalletSecurity;
      final secondary = context.type.callout.copyWith(
        color: context.colors.inkSecondary,
      );
      final page = StepScaffold(
        onBack: () {
          if (!_backFenced) Navigator.of(context).pop();
        },
        backFenced: _backFenced,
        title: l10n.askBeforeSigning,
        animateContent: _revealFirstEntry,
        // One stable region keeps metadata and policy updates from starting
        // new reveals. Returning from Unlock method keeps it fully visible.
        content: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.vizorVaultAsksForThisEvery,
                textAlign: TextAlign.center,
                style: context.type.body.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
              const SizedBox(height: 28),
              if (settings != null) ...[
                _SigningChoice(
                  identifier: VaultSemanticIds.settingsSigningCredential,
                  title: settings.credentialLabel,
                  detail: l10n.signingDefaultDetail(
                    biometricLabel(settings.biometricName),
                  ),
                  icon: settings.usesPassword
                      ? VaultIcons.password
                      : VaultIcons.pin,
                  selected: _draft == VaultSigningPolicy.credential,
                  onPressed: active
                      ? () => setState(
                          () => _draft = VaultSigningPolicy.credential,
                        )
                      : null,
                ),
                const SizedBox(height: 10),
                _SigningChoice(
                  identifier: VaultSemanticIds.settingsSigningBiometrics,
                  title: credentialStepsLabel(
                    usesPassword: settings.usesPassword,
                    biometricName: settings.biometricName,
                  ),
                  detail: settings.biometricEnabled
                      ? l10n.bothChecksEveryTime
                      : l10n.biometricOffForVault(
                          biometricLabel(settings.biometricName),
                        ),
                  icon: VaultIcons.shield,
                  enabled: settings.biometricEnabled,
                  selected:
                      _draft == VaultSigningPolicy.credentialThenBiometrics,
                  onPressed: active && settings.biometricEnabled
                      ? () => setState(
                          () => _draft =
                              VaultSigningPolicy.credentialThenBiometrics,
                        )
                      : null,
                ),
                if (!settings.biometricEnabled) ...[
                  const SizedBox(height: 4),
                  Center(
                    child: Pressable(
                      identifier: VaultSemanticIds.settingsSigningUnlockMethod,
                      semanticLabel: l10n.turnOnInUnlockMethod,
                      onPressed: active
                          ? () => unawaited(_openUnlockMethod())
                          : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  l10n.turnOnInUnlockMethod,
                                  style: context.type.body.copyWith(
                                    color: context.colors.inkSecondary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                VaultIcons.chevronRight,
                                size: 22,
                                color: context.colors.inkTertiary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Center(
                  child: Text(
                    settings.usesPassword
                        ? l10n.wrongPasswordDelaysOnly
                        : l10n.wrongPinDelaysOnly,
                    textAlign: TextAlign.center,
                    style: secondary,
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    l10n.theSameCheckProtectsYourAccount,
                    textAlign: TextAlign.center,
                    style: secondary,
                  ),
                ),
              ] else if (_failed)
                VaultTextAction(
                  identifier: VaultSemanticIds.settingsSigningRetry,
                  label: ShellCopy.couldnTLoadTapToRetry,
                  onPressed: active && !_reading
                      ? () => unawaited(_refresh())
                      : null,
                )
              else
                Text(
                  ShellCopy.loading,
                  textAlign: TextAlign.center,
                  style: secondary,
                ),
            ],
          ),
        ],
        actions: [
          VaultButton(
            identifier: VaultSemanticIds.settingsSigningSave,
            label: l10n.save,
            onPressed: settings != null && active && _draft != settings.policy
                ? () => unawaited(_save())
                : null,
          ),
        ],
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Reserve the title bar, Save dock and a visible part of the choices.
        minimum: VaultTaskMinimum.withContent(context, 54),
        child: page,
      );
    },
  );
}

class _SigningChoice extends StatelessWidget {
  const _SigningChoice({
    required this.identifier,
    required this.title,
    required this.detail,
    required this.icon,
    required this.selected,
    required this.onPressed,
    this.enabled = true,
  });

  final String identifier;
  final String title;
  final String detail;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final opacity = enabled ? 1.0 : .4;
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
                child: Row(
                  children: [
                    Opacity(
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
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Opacity(
                            opacity: opacity,
                            child: Text(
                              title,
                              style: context.type.headline.copyWith(
                                color: c.ink,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            style: context.type.callout.copyWith(
                              color: c.inkSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Opacity(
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
                    ),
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
