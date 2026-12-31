import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_text_link.dart';

import '../../connectivity/native/connection_state_client.dart';
import '../../connectivity/presentation/device_check_projection.dart';
import '../widgets/setup_device_check_groups.dart';
import '../native/recovery_client.dart';
import '../native/screen_lock_advice_client.dart';
import '../../../app/app_controller.dart';
import '../../connectivity/state/connection_state_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_text_action.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class SetupPreparationScreen extends StatelessWidget {
  const SetupPreparationScreen({
    super.key,
    required this.controller,
    required this.connections,
    this.checking = false,
    this.onBack,
    this.preview = false,
    this.screenLockAdvice = const PlatformScreenLockAdviceClient(),
  });

  final AppController controller;
  final ConnectionStateController? connections;
  final bool checking;
  final VoidCallback? onBack;
  final bool preview;
  final ScreenLockAdviceClient screenLockAdvice;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    // Allow for the progress bar, action dock and a visible scroll row.
    backgroundColor: context.colors.canvas,
    minimum: VaultTaskMinimum.withContent(context, 54),
    child: _Preparation(
      key: ValueKey(checking),
      controller: controller,
      connections: connections,
      checking: checking,
      onBack: onBack,
      preview: preview,
      screenLockAdvice: screenLockAdvice,
    ),
  );
}

class _Preparation extends StatefulWidget {
  const _Preparation({
    super.key,
    required this.controller,
    required this.connections,
    required this.checking,
    required this.onBack,
    required this.preview,
    required this.screenLockAdvice,
  });
  final AppController controller;
  final ConnectionStateController? connections;
  final bool checking;
  final VoidCallback? onBack;
  final bool preview;
  final ScreenLockAdviceClient screenLockAdvice;

  @override
  State<_Preparation> createState() => _PreparationState();
}

class _PreparationState extends State<_Preparation>
    with WidgetsBindingObserver {
  ScreenLockAdvice _lock = ScreenLockAdvice.unknown;
  bool _lockResolved = false;
  int _epoch = 0;
  int _resolved = 0;
  Timer? _checkTimer;
  bool _foreground = true;
  bool _onStage = true;
  bool _announced = false;
  bool _manualReturnScheduled = false;
  AppController get controller => widget.controller;
  bool get ios => Theme.of(context).platform == TargetPlatform.iOS;

  DeviceCheckProjection get _projection => DeviceCheckProjection(
    observation: widget.connections?.observation,
    support:
        widget.connections?.service.support ?? ConnectionSupport.staticOnly,
    phonePasscode: switch (_lock) {
      ScreenLockAdvice.set => ConnectionSetting.on,
      ScreenLockAdvice.notSet => ConnectionSetting.off,
      ScreenLockAdvice.unknown => ConnectionSetting.unknown,
    },
    phonePasscodePending: !_lockResolved,
    observationPending: !(widget.connections?.hasObservation ?? true),
    setup: true,
  );

  void _observationsChanged() {
    if (!mounted) return;
    controller.reconcileSetupConfirmations(_projection.manual);
    _announceResult();
  }

  @override
  void initState() {
    super.initState();
    if (widget.preview) {
      _resolved = 3;
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    controller.addListener(_announceResult);
    widget.connections?.addListener(_observationsChanged);
    unawaited(_readLock());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onStage = TickerMode.valuesOf(context).enabled;
    _scheduleCheck();
    _announceResult();
  }

  @override
  void didUpdateWidget(_Preparation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.preview) return;
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_announceResult);
      controller.addListener(_announceResult);
    }
    if (oldWidget.connections != widget.connections) {
      oldWidget.connections?.removeListener(_observationsChanged);
      widget.connections?.addListener(_observationsChanged);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _observationsChanged(),
      );
    }
  }

  @override
  void dispose() {
    ++_epoch;
    _checkTimer?.cancel();
    controller.removeListener(_announceResult);
    widget.connections?.removeListener(_observationsChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ++_epoch;
    _foreground = state == AppLifecycleState.resumed;
    _scheduleCheck();
    if (state == AppLifecycleState.resumed) unawaited(_readLock());
  }

  bool get _done => _resolved >= 3 && !controller.signer.busy;

  void _openSettings(ConnectionSettingsTarget target) {
    final connections = widget.connections;
    if (connections == null || controller.busy) return;
    unawaited(
      controller.openPreparationSettings(() async {
        await connections.openSettings(target: target);
        return connections.settingsFailure == null;
      }),
    );
  }

  bool get _needsManualConfirmation {
    final checks = _projection;
    return _done &&
        controller.recoveryProfiles.isNotEmpty &&
        !(widget.connections?.observation.homeBlockingCauses.isNotEmpty ??
            false) &&
        checks.observed.every(deviceCheckIsSafe) &&
        !controller.setupConfirmationsComplete(checks.manual);
  }

  void _goBack() {
    if (widget.onBack case final back?) {
      back();
    } else {
      unawaited(controller.goBack());
    }
  }

  void _returnToPreparation() {
    if (_manualReturnScheduled || !_foreground || !_onStage) return;
    _manualReturnScheduled = true;
    final owner = controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _manualReturnScheduled = false;
      if (!mounted ||
          !identical(owner, controller) ||
          !widget.checking ||
          !_foreground ||
          !_onStage ||
          controller.busy ||
          controller.stage != AppStage.protection ||
          !_needsManualConfirmation) {
        return;
      }
      _goBack();
    });
  }

  void _scheduleCheck() {
    if (!widget.checking || !_foreground || !_onStage || _resolved >= 3) {
      _checkTimer?.cancel();
      _checkTimer = null;
      return;
    }
    // Timing is presentation only. A row never resolves before the real
    // capability probe has completed. Optional public lock advice remains
    // honest and live, without becoming a new recovery-admission gate.
    if (controller.signer.busy || _checkTimer != null) return;
    _checkTimer = Timer(const Duration(milliseconds: 420), () {
      _checkTimer = null;
      if (!mounted) return;
      if (!controller.signer.busy) {
        setState(() => _resolved++);
      }
      _scheduleCheck();
      _announceResult();
    });
  }

  void _announceResult() {
    _scheduleCheck();
    if (!mounted ||
        !widget.checking ||
        !_foreground ||
        !_onStage ||
        !_done ||
        controller.recoveryProfiles.isEmpty ||
        !controller.setupConfirmationsComplete(_projection.manual) ||
        _announced) {
      return;
    }
    _announced = true;
    final attention =
        (widget.connections?.observation.homeBlockingCauses.isNotEmpty ??
            false) ||
        _projection.observed.any((fact) => !deviceCheckIsSafe(fact));
    if (controller.recoveryProfiles.isNotEmpty && !attention) {
      Haptics.success();
    } else {
      Haptics.warning();
    }
  }

  Future<void> _readLock() async {
    final epoch = ++_epoch;
    ScreenLockAdvice lock;
    try {
      lock = await widget.screenLockAdvice.read().timeout(
        const Duration(milliseconds: 1500),
      );
    } catch (_) {
      lock = ScreenLockAdvice.unknown;
    }
    if (mounted && epoch == _epoch) {
      setState(() {
        _lock = lock;
        _lockResolved = true;
      });
      _observationsChanged();
    }
  }

  Future<void> _rerun() async {
    setState(() {
      _resolved = 0;
      _announced = false;
    });
    _scheduleCheck();
    await Future.wait([
      _readLock(),
      controller.runCapabilityProbe(),
      if (widget.connections case final connections?) connections.refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, widget.connections]),
    builder: (context, _) {
      final data = widget.connections?.observation;
      final radioRisk = data?.homeBlockingCauses.isNotEmpty ?? false;
      final checks = _projection;
      final confirmed =
          !checks.pending &&
          controller.setupConfirmationsComplete(checks.manual);
      final checking = widget.checking;
      final ready = controller.recoveryProfiles.isNotEmpty;
      final pending = controller.signer.busy;
      final attention =
          radioRisk || checks.observed.any((fact) => !deviceCheckIsSafe(fact));
      final launch = !ready || controller.busy
          ? null
          : () => unawaited(controller.launchRecovery(controller.setupMode));
      if (!checking || _needsManualConfirmation) {
        if (checking) _returnToPreparation();
        return StepScaffold(
          progress: SetupStage.prepare.at(.5),
          title: 'Prepare this phone',
          subtitle:
              'Vizor Vault keeps your keys on a phone that stays offline.',
          onBack: _goBack,
          handlesSystemBack: false,
          content: [
            ...SetupDeviceCheckGroups(
              checks: checks,
              preparing: true,
              confirmed: controller.setupConfirmed,
              onToggle: controller.busy
                  ? null
                  : controller.toggleSetupConfirmation,
              onOpenSettings: ios || controller.busy ? null : _openSettings,
            ).sections,
            if (!ios) ...[
              const SizedBox(height: 24),
              const Note(
                'Screenshots are off in Vizor Vault.',
                icon: VaultIcons.screenshotOff,
              ),
            ],
          ],
          actions: [
            VaultButton(
              label: 'Check this phone',
              identifier: VaultSemanticIds.setupCheckProtection,
              onPressed: controller.busy || !confirmed
                  ? null
                  : () => unawaited(controller.inspectProtection()),
            ),
          ],
        );
      }

      if (!ready && !pending) {
        return _unconfirmedResult(checks);
      }

      final done = _done;
      final result = !done
          ? 'Checking this phone…'
          : !ready
          ? 'Protection could not be confirmed'
          : attention
          ? 'Turn off active connections first'
          : 'This phone is ready for Vizor Vault';
      final (check, recheck) = (
        ready && !attention && confirmed,
        done && (!ready || attention),
      );
      return StepScaffold(
        progress: SetupStage.prepare.at(1),
        centered: true,
        onBack: _goBack,
        handlesSystemBack: false,
        hero: Column(
          children: [
            SizedBox(
              height: 72,
              child: Swap(
                duration: VaultMotion.base,
                scale: .9,
                child: !done
                    ? Container(
                        key: const ValueKey('checking'),
                        width: 72,
                        height: 72,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: context.colors.surfaceSunken,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          VaultIcons.timer,
                          color: context.colors.inkSecondary,
                        ),
                      )
                    : ResultBadge(
                        key: ValueKey(check),
                        tone: check ? ResultTone.ok : ResultTone.warn,
                      ),
              ),
            ),
            const SizedBox(height: 20),
            Semantics(
              header: true,
              liveRegion: true,
              child: Swap(
                duration: VaultMotion.base,
                rise: 4,
                child: BalancedText(
                  result,
                  key: ValueKey(result),
                  textAlign: TextAlign.center,
                  style: context.type.title2,
                ),
              ),
            ),
          ],
        ),
        content: [
          if (controller.recoveryMessage case final message?) ...[
            Note(AppCopy.message(message), tone: NoteTone.warn),
            if (message == AppMessage.recoveryScreenshotExposure)
              VaultTextLink(
                onPressed: controller.canOpenRecoveryGuide
                    ? controller.reviewRecoveryWordExposure
                    : null,
                child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
              ),
            const SizedBox(height: 24),
          ],
          ...SetupDeviceCheckGroups(
            checks: checks,
            preparing: false,
            confirmed: controller.setupConfirmed,
            onToggle: controller.busy
                ? null
                : controller.toggleSetupConfirmation,
            pending: pending,
            resolved: _resolved,
            onOpenSettings: ios || controller.busy ? null : _openSettings,
          ).sections,
          AnimatedSize(
            duration: VaultMotion.base,
            curve: VaultMotion.easeOut,
            alignment: Alignment.topCenter,
            child: recheck
                ? Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Note(
                      !ready
                          ? 'Protection could not be confirmed'
                          : _lock == ScreenLockAdvice.notSet
                          ? 'Set a passcode in Settings before this phone holds your keys.'
                          : ios
                          ? 'Swipe down from the top-right corner to turn on Airplane mode and turn off Bluetooth. Location Services is in Settings › Privacy & Security.'
                          : 'Swipe down from the top of the screen to turn on Airplane mode and turn off Bluetooth and Location.',
                      tone: NoteTone.warn,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
        actions: [
          if (recheck)
            VaultButton(
              label: 'Check again',
              identifier: VaultSemanticIds.actionRetry,
              onPressed: controller.busy ? null : _rerun,
            ),
          if (recheck)
            VaultTextAction(
              label: 'Continue anyway',
              identifier: controller.setupMode == RecoveryMode.restore
                  ? VaultSemanticIds.setupRestore
                  : VaultSemanticIds.setupCreate,
              onPressed: !done || !confirmed ? null : launch,
            )
          else
            VaultButton(
              label: 'Continue',
              identifier: controller.setupMode == RecoveryMode.restore
                  ? VaultSemanticIds.setupRestore
                  : VaultSemanticIds.setupCreate,
              onPressed: !done || !confirmed ? null : launch,
            ),
        ],
      );
    },
  );

  Widget _unconfirmedResult(DeviceCheckProjection checks) => ResultScaffold(
    progress: SetupStage.prepare.at(1),
    showBack: true,
    onBack: _goBack,
    handlesSystemBack: false,
    hero: const ResultBadge(tone: ResultTone.warn),
    title: 'Protection could not be confirmed',
    detail: '',
    supplement: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (controller.recoveryMessage case final message?) ...[
          Note(AppCopy.message(message), tone: NoteTone.warn),
          if (message == AppMessage.recoveryScreenshotExposure)
            VaultTextLink(
              onPressed: controller.canOpenRecoveryGuide
                  ? controller.reviewRecoveryWordExposure
                  : null,
              child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
            ),
          const SizedBox(height: 24),
        ],
        ...SetupDeviceCheckGroups(
          checks: checks,
          preparing: true,
          confirmed: controller.setupConfirmed,
          onToggle: controller.busy ? null : controller.toggleSetupConfirmation,
          onOpenSettings: ios || controller.busy ? null : _openSettings,
        ).sections,
      ],
    ),
    actions: [
      VaultTextAction(
        label: 'Check again',
        identifier: VaultSemanticIds.actionRetry,
        onPressed: controller.busy ? null : _rerun,
      ),
      VaultButton.secondary(
        label: ScreenCopy.close,
        identifier: VaultSemanticIds.actionClose,
        onPressed: _goBack,
      ),
    ],
  );
}
