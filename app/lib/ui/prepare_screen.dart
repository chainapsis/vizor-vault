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
import 'setup_components.dart';
import 'task_components.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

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

  @override
  Widget build(BuildContext context) => SetupPage(
    title: ScreenCopy.prepareVaultPhone,
    onBack: () => unawaited(widget.controller.goBack()),
    action: SetupButton(
      label: ScreenCopy.checkMyPhoneProtection,
      identifier: VaultSemanticIds.setupCheckProtection,
      onPressed: widget.controller.busy
          ? null
          : widget.controller.inspectProtection,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SetupAdviceRow(
          title: ScreenCopy.setPhonePasscode,
          description: ScreenCopy.setScreenLockAdvice,
          checked: _lock == ScreenLockAdvice.unknown
              ? null
              : _lock == ScreenLockAdvice.set,
        ),
        const SizedBox(height: 20),
        SetupAdviceRow(
          title: ScreenCopy.updatePhoneOs,
          description: ScreenCopy.updatePhoneOsAdvice,
          checked: _updated,
          onTap: () => setState(() => _updated = !_updated),
        ),
        const SizedBox(height: 20),
        SetupAdviceRow(
          title: ScreenCopy.preparePaper,
          description: ScreenCopy.preparePaperAdvice,
          checked: _paper,
          onTap: () => setState(() => _paper = !_paper),
        ),
        const SizedBox(height: 28),
        _OfflineAdvice(
          state: widget.connectionState,
          openSettings: widget.controller.openPreparationSettings,
          enabled: !widget.controller.busy,
        ),
      ],
    ),
  );
}

class _OfflineAdvice extends StatelessWidget {
  const _OfflineAdvice({
    required this.state,
    required this.openSettings,
    required this.enabled,
  });
  final ConnectionStateController? state;
  final bool enabled;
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
      return DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.lightPrimary,
          borderRadius: BorderRadius.circular(24),
          boxShadow: VaultSheetTokens.shadows,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                ScreenCopy.setPhoneOffline,
                style: setupHeadingStyle(context)
                    .copyWith(color: AppColors.lightBase),
              ),
              const SizedBox(height: 4),
              Text(
                ScreenCopy.phoneOfflineAdvice,
                style: setupBodyStyle(context)
                    .copyWith(color: AppColors.darkBody),
              ),
              const SizedBox(height: 20),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (target, glyph, label, value) in [
                    (
                      ConnectionSettingsTarget.cellular,
                      VaultGlyph.cellular,
                      ScreenCopy.cellular,
                      observation.cellular,
                    ),
                    (
                      ConnectionSettingsTarget.bluetooth,
                      VaultGlyph.bluetooth,
                      ScreenCopy.bluetooth,
                      observation.bluetooth,
                    ),
                    (
                      ConnectionSettingsTarget.wifi,
                      VaultGlyph.wifi,
                      ScreenCopy.wifi,
                      observation.wifi,
                    ),
                    (
                      ConnectionSettingsTarget.airplane,
                      VaultGlyph.airplane,
                      ScreenCopy.airplaneMode,
                      observation.airplaneMode,
                    ),
                  ])
                    Expanded(
                      child: _ConnectionControl(
                        target: target,
                        glyph: glyph,
                        label: label,
                        value: value,
                        onTap: enabled ? () => _open(context, target) : null,
                      ),
                    ),
                ],
              ),
              if (state?.settingsFailure case final failure?) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    controllerMessageText(failure),
                    style: setupBodyStyle(context)
                        .copyWith(color: AppColors.lightBase),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class _ConnectionControl extends StatelessWidget {
  const _ConnectionControl({
    required this.target,
    required this.glyph,
    required this.label,
    required this.value,
    required this.onTap,
  });
  final ConnectionSettingsTarget target;
  final VaultGlyph glyph;
  final String label;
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
      child: Opacity(
        opacity: onTap == null ? .38 : 1,
        child: Column(
          children: [
            Material(
              color: airplaneOn
                  ? AppColors.offlineAirplaneFill
                  : AppColors.cameraTrack,
              shape: const CircleBorder(),
              child: InkWell(
                onTap: onTap,
                customBorder: const CircleBorder(),
                child: SizedBox.square(
                  dimension: 50,
                  child: VaultIcon(glyph, size: 30, color: AppColors.lightBase),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (status != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (value == ConnectionSetting.on) ...[
                    const VaultIcon(
                      VaultGlyph.warning,
                      size: 14,
                      color: AppColors.cautionInkDark,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    status,
                    style: setupBodyStyle(context).copyWith(
                      color: value == ConnectionSetting.on
                          ? AppColors.cautionInkDark
                          : AppColors.darkBody,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
