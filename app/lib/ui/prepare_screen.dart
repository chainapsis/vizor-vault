import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/connection_state_service.dart';
import '../data/screen_lock_advice_service.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'connection_state_controller.dart';
import 'copy/controller_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'how_it_works_screen.dart' show SetupPhoneIcon;
import 'setup_components.dart';
import 'task_components.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';
import 'vault_sheet.dart';

class PreparationScreen extends StatefulWidget {
  const PreparationScreen({
    super.key,
    required this.controller,
    this.connectionState,
    this.screenLockAdvice = const PlatformScreenLockAdviceService(),
  });
  final AppController controller;
  final ConnectionStateController? connectionState;
  final ScreenLockAdviceService screenLockAdvice;
  @override
  State<PreparationScreen> createState() => _PreparationScreenState();
}

class _PreparationScreenState extends State<PreparationScreen>
    with WidgetsBindingObserver {
  ScreenLockAdvice _lock = ScreenLockAdvice.unknown;
  bool _updated = false, _paper = false;
  int _epoch = 0;
  bool _showingConfirmation = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_readLock());
  }

  Future<void> _readLock() async {
    final epoch = ++_epoch;
    ScreenLockAdvice state;
    try {
      state = await widget.screenLockAdvice.read();
    } catch (_) {
      state = ScreenLockAdvice.unknown;
    }
    if (mounted && epoch == _epoch) setState(() => _lock = state);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ++_epoch;
    if (state == AppLifecycleState.resumed) unawaited(_readLock());
  }

  @override
  void dispose() {
    ++_epoch;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _confirmOffline() async {
    if (_showingConfirmation || widget.controller.busy) return;
    _showingConfirmation = true;
    try {
      final accepted = await showVaultSheet<bool>(
        context,
        builder: (sheetContext, onClose) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: VaultSheetContents(
                title: ScreenCopy.confirmOffline,
                onClose: onClose,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      ScreenCopy.offlineExplanation,
                      style: setupBodyStyle(sheetContext),
                    ),
                    const SizedBox(height: 16),
                    _OfflineAdvice(
                      state: widget.connectionState,
                      openSettings: widget.controller.openPreparationSettings,
                      enabled: !widget.controller.busy,
                      horizontal: true,
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                VaultSheetTokens.side,
                0,
                VaultSheetTokens.side,
                VaultSheetTokens.bottom,
              ),
              child: ListenableBuilder(
                listenable:
                    widget.connectionState ?? const AlwaysStoppedAnimation(0),
                builder: (context, _) {
                  final observation = widget.connectionState?.observation;
                  final radioOn =
                      observation != null &&
                      [
                        observation.wifi,
                        observation.bluetooth,
                        observation.cellular,
                      ].contains(ConnectionSetting.on);
                  return SetupButton(
                    label: radioOn
                        ? ScreenCopy.continueAction
                        : ScreenCopy.offlineAcknowledgement,
                    identifier: VaultSemanticIds.setupConfirmOffline,
                    onPressed: () => Navigator.of(sheetContext).pop(true),
                  );
                },
              ),
            ),
          ],
        ),
      );
      if (accepted != true ||
          !mounted ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          widget.controller.busy ||
          widget.controller.stage != AppStage.checklist ||
          widget.controller.setupIntroductionPending) {
        return;
      }
      await widget.controller.inspectProtection();
    } finally {
      _showingConfirmation = false;
    }
  }

  @override
  Widget build(BuildContext context) => SetupPage(
    title: ScreenCopy.prepareVaultPhone,
    onBack: () => unawaited(widget.controller.goBack()),
    action: SetupButton(
      label: ScreenCopy.continueAction,
      identifier: VaultSemanticIds.setupCheckProtection,
      onPressed: widget.controller.busy ? null : _confirmOffline,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Center(
          child: SetupPhoneIcon(online: false, badge: true, size: 76),
        ),
        const SizedBox(height: 20),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Text(
              ScreenCopy.increaseVaultSecurity,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: VaultType.brandFamily,
                fontSize: 34,
                height: 1.08,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Stack(
          children: [
            Positioned(
              left: 19,
              top: 24,
              bottom: 24,
              width: 2,
              child: ColoredBox(color: context.mutedIcon),
            ),
            Column(
              children: [
                _StepRow(
                  glyph: VaultGlyph.lock,
                  label: ScreenCopy.setPhonePasscode,
                  description: ScreenCopy.setScreenLockAdvice,
                  checked: _lock == ScreenLockAdvice.unknown
                      ? null
                      : _lock == ScreenLockAdvice.set,
                ),
                _StepRow(
                  glyph: VaultGlyph.settings,
                  label: ScreenCopy.updatePhoneOs,
                  checked: _updated,
                  onTap: () => setState(() => _updated = !_updated),
                ),
                _StepRow(
                  glyph: VaultGlyph.document,
                  label: ScreenCopy.preparePaper,
                  checked: _paper,
                  onTap: () => setState(() => _paper = !_paper),
                ),
                _OfflineAdvice(
                  state: widget.connectionState,
                  openSettings: widget.controller.openPreparationSettings,
                  enabled: !widget.controller.busy,
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  );
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.glyph,
    required this.label,
    this.description,
    this.checked,
    this.onTap,
  });
  final VaultGlyph glyph;
  final String label;
  final String? description;
  final bool? checked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 50),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: checked == true
                  ? colors.primary
                  : context.raisedSurface,
              child: VaultIcon(
                checked == true ? VaultGlyph.check : glyph,
                size: 23,
                color: checked == true ? colors.onPrimary : colors.onSurface,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: setupBodyStyle(context, weight: FontWeight.w500),
                  ),
                  if (description != null)
                    Text(
                      description!,
                      style: setupBodyStyle(context, secondary: true),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      checked: checked,
      button: onTap == null ? null : true,
      child: onTap == null ? row : InkWell(onTap: onTap, child: row),
    );
  }
}

class _OfflineAdvice extends StatelessWidget {
  const _OfflineAdvice({
    required this.state,
    required this.openSettings,
    required this.enabled,
    this.horizontal = false,
  });
  final ConnectionStateController? state;
  final bool enabled;
  final bool horizontal;
  final Future<void> Function(Future<bool> Function()) openSettings;
  void _open(BuildContext context, ConnectionSettingsTarget target) {
    if (state?.service.support == ConnectionSupport.observed) {
      unawaited(
        openSettings(() async {
          await state!.openSettings(target: target);
          return state!.settingsFailure == null;
        }),
      );
    } else {
      unawaited(
        showVaultDetailsSheet<void>(
          context,
          title: ScreenCopy.setPhoneOffline,
          child: Text(
            ScreenCopy.openControlCenterAdvice,
            style: setupBodyStyle(context),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) {
      final observation =
          state?.observation ??
          const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
      final controls = [
        for (final (target, glyph, label, instruction, value) in [
          (
            ConnectionSettingsTarget.cellular,
            VaultGlyph.cellular,
            ScreenCopy.cellular,
            ScreenCopy.turnOffCellular,
            observation.cellular,
          ),
          (
            ConnectionSettingsTarget.wifi,
            VaultGlyph.wifi,
            ScreenCopy.wifi,
            ScreenCopy.turnOffWifi,
            observation.wifi,
          ),
          (
            ConnectionSettingsTarget.bluetooth,
            VaultGlyph.bluetooth,
            ScreenCopy.bluetooth,
            ScreenCopy.turnOffBluetooth,
            observation.bluetooth,
          ),
          (
            ConnectionSettingsTarget.airplane,
            VaultGlyph.airplane,
            ScreenCopy.airplaneMode,
            ScreenCopy.turnOnAirplane,
            observation.airplaneMode,
          ),
        ])
          _ConnectionControl(
            target: target,
            glyph: glyph,
            label: label,
            instruction: instruction,
            value: value,
            horizontal: horizontal,
            onTap: enabled ? () => _open(context, target) : null,
          ),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (horizontal)
            LayoutBuilder(
              builder: (context, bounds) {
                final columns =
                    bounds.maxWidth /
                            MediaQuery.textScalerOf(context).scale(16) <
                        15
                    ? 2
                    : 4;
                return Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    for (final control in controls)
                      SizedBox(
                        width: bounds.maxWidth / columns,
                        child: control,
                      ),
                  ],
                );
              },
            )
          else
            ...controls,
          if (state?.settingsFailure case final failure?)
            Semantics(
              liveRegion: true,
              child: Text(
                controllerMessageText(failure),
                style: setupBodyStyle(context),
              ),
            ),
        ],
      );
    },
  );
}

class _ConnectionControl extends StatelessWidget {
  const _ConnectionControl({
    required this.target,
    required this.glyph,
    required this.label,
    required this.instruction,
    required this.horizontal,
    required this.value,
    required this.onTap,
  });
  final ConnectionSettingsTarget target;
  final VaultGlyph glyph;
  final String label, instruction;
  final bool horizontal;
  final ConnectionSetting value;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final status = switch (value) {
      ConnectionSetting.on => ScreenCopy.settingOn,
      ConnectionSetting.off => ScreenCopy.settingOff,
      ConnectionSetting.unknown => null,
    };
    final airplaneOn =
        target == ConnectionSettingsTarget.airplane &&
        value == ConnectionSetting.on;
    return Semantics(
      label: label,
      value: status,
      button: true,
      enabled: onTap != null,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Flex(
            direction: horizontal ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: horizontal ? 24 : 20,
                backgroundColor: airplaneOn
                    ? AppColors.offlineAirplaneFill
                    : context.raisedSurface,
                child: VaultIcon(
                  glyph,
                  size: 23,
                  color: airplaneOn
                      ? AppColors.lightHeading
                      : Theme.of(context).colorScheme.onSurface,
                ),
              ),
              if (horizontal) ...[
                const SizedBox(height: 6),
                Text(
                  status ?? label,
                  textAlign: TextAlign.center,
                  style: setupBodyStyle(context, secondary: true),
                ),
              ] else ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    instruction,
                    style: setupBodyStyle(context, weight: FontWeight.w500),
                  ),
                ),
                if (status != null) ...[
                  if (value == ConnectionSetting.on && !airplaneOn)
                    VaultIcon(
                      VaultGlyph.warning,
                      size: 16,
                      color: context.warningMark,
                    ),
                  const SizedBox(width: 4),
                  Text(status, style: setupBodyStyle(context, secondary: true)),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
