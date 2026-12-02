import 'package:material_ui/material_ui.dart';

import '../../../core/design/haptics.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultSizing, VaultSheetTokens;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/motion/swap.dart';
import '../../../core/design/motion/shaker.dart';

import '../native/connection_state_client.dart';
import '../../../app/app_controller.dart';
import 'connection_path_notice.dart';
import 'connection_signal_panel.dart';
import '../state/connection_state_controller.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_components.dart';

import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/motion/vault_motion.dart' show VaultIosEdgeBack;

bool homeConnectionWarningNeedsCurrentUi(ConnectionObservation observation) =>
    [
      observation.airplaneMode,
      observation.wifi,
      observation.bluetooth,
      observation.locationServices,
    ].contains(ConnectionSetting.unknown) ||
    (observation.support != ConnectionSupport.observed &&
        observation.networkStatus == NetworkConnectionStatus.unknown);

/// Owns only this informational sheet, so a private-state notice can replace it.
class HomeConnectionWarningPresentation {
  HomeConnectionWarningPresentation({this.onCurrentUiChanged});

  final ValueChanged<bool>? onCurrentUiChanged;
  ModalRoute<dynamic>? _route;
  bool _retired = false;
  bool _usesCurrentUi = false;

  bool get isCurrent => !_retired && _route?.isCurrent == true;
  bool get usesCurrentUi => _usesCurrentUi;

  void showCurrentUi(bool value) {
    if (_retired || value == _usesCurrentUi) return;
    _usesCurrentUi = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isCurrent && _usesCurrentUi == value) {
        onCurrentUiChanged?.call(value);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void attach(ModalRoute<dynamic> route) {
    _route = route;
    if (_retired) _remove(route);
  }

  void retire() {
    _retired = true;
    if (_route case final route?) _remove(route);
  }

  void _remove(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (route.isActive && navigator?.mounted == true) {
        navigator!.removeRoute(route);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

Future<void> showHomeConnectionWarning(
  BuildContext context,
  AppController controller, {
  required HomeConnectionWarningPresentation presentation,
}) async {
  final connections = controller.connections;
  if (connections == null ||
      connections.observation.homeBlockingCauses.isEmpty) {
    return;
  }
  final walletEpoch = controller.walletPresentationEpoch;
  final maxHeight = VaultFloatingSheet.maxHeightFor(context);
  final initialCurrent =
      homeConnectionWarningNeedsCurrentUi(connections.observation) ||
      connections.settingsFailure != null;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    clipBehavior: Clip.none,
    showDragHandle: false,
    elevation: initialCurrent ? 0 : null,
    barrierColor: initialCurrent ? VaultSheetTokens.scrim : null,
    constraints: initialCurrent
        ? const BoxConstraints(maxWidth: VaultSizing.contentWidth)
        : null,
    sheetAnimationStyle: initialCurrent
        ? VaultMotion.reduced(context)
              ? AnimationStyle.noAnimation
              : const AnimationStyle(
                  duration: VaultSheetTokens.enter,
                  reverseDuration: VaultSheetTokens.exit,
                )
        : null,
    backgroundColor: Colors.transparent,
    builder: (context) {
      presentation.attach(ModalRoute.of(context)!);
      return _ConnectionRemediation(
        connections: connections,
        maxHeight: maxHeight,
        onCurrentUiChanged: presentation.showCurrentUi,
        onIgnore: () {
          if (!presentation.isCurrent) return false;
          controller.ignoreHomeConnectionWarning(walletEpoch: walletEpoch);
          return true;
        },
      );
    },
  );
}

class _ConnectionRemediation extends StatefulWidget {
  const _ConnectionRemediation({
    required this.connections,
    required this.onIgnore,
    required this.maxHeight,
    required this.onCurrentUiChanged,
  });

  final ConnectionStateController connections;
  final bool Function() onIgnore;
  final double maxHeight;
  final ValueChanged<bool> onCurrentUiChanged;

  @override
  State<_ConnectionRemediation> createState() => _ConnectionRemediationState();
}

class _ConnectionRemediationState extends State<_ConnectionRemediation> {
  bool _checking = false;
  int _misses = 0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.connections,
    builder: (context, _) {
      final observation = widget.connections.observation;
      final useCurrent =
          _checking ||
          widget.connections.settingsFailure != null ||
          homeConnectionWarningNeedsCurrentUi(observation);
      widget.onCurrentUiChanged(useCurrent);
      if (useCurrent) return _currentFrame(context);
      final android = observation.support == ConnectionSupport.observed;
      final active = observation.homeBlockingCauses;
      final c = context.colors;
      final online = active.isNotEmpty;
      final clean =
          android &&
          observation.wifi == ConnectionSetting.off &&
          observation.bluetooth == ConnectionSetting.off &&
          observation.locationServices == ConnectionSetting.off;
      StatusRow radio(
        String label,
        ConnectionSetting state, {
        bool attention = false,
        bool safeWhenOn = false,
      }) => StatusRow(
        label: label,
        state:
            attention ||
                (safeWhenOn
                    ? state == ConnectionSetting.off
                    : state == ConnectionSetting.on)
            ? CheckState.warn
            : (safeWhenOn
                  ? state == ConnectionSetting.on
                  : state == ConnectionSetting.off)
            ? CheckState.ok
            : CheckState.idle,
        value: switch (state) {
          ConnectionSetting.on => ShellCopy.on,
          ConnectionSetting.off => ShellCopy.off,
          ConnectionSetting.unknown => ShellCopy.checkManually,
        },
      );
      final facts = GroupCard(
        children: [
          if (!android &&
              observation.networkStatus == NetworkConnectionStatus.unknown)
            const StatusRow(
              label: ScreenCopy.networkConnection,
              state: CheckState.idle,
              value: ShellCopy.checkManually,
            ),
          radio(
            ShellCopy.airplaneMode,
            observation.airplaneMode,
            safeWhenOn: true,
          ),
          radio(
            ShellCopy.wiFi,
            observation.wifi,
            attention: active.contains(ConnectionWarningCause.wifiOn),
          ),
          radio(
            ShellCopy.bluetooth,
            observation.bluetooth,
            attention: active.contains(ConnectionWarningCause.bluetoothOn),
          ),
          radio(
            ScreenCopy.locationServices,
            observation.locationServices,
            attention: active.contains(
              ConnectionWarningCause.locationServicesOn,
            ),
          ),
        ],
      );
      final notice = Swap(
        child: _misses == 0 || !online
            ? const SizedBox(key: ValueKey('none'), width: double.infinity)
            : Padding(
                key: ValueKey(_misses),
                padding: const EdgeInsets.only(bottom: 12),
                child: Semantics(
                  liveRegion: true,
                  child: BalancedText(
                    'This phone is still not offline.',
                    textAlign: TextAlign.center,
                    style: context.type.callout.copyWith(
                      color: c.warnInk,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
      );
      return VaultFloatingSheet(
        maxHeight: widget.maxHeight,
        child: VaultSheetContents(
          title: ScreenCopy.thisPhoneNow,
          onClose: _close,
          constrainBody: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: EdgeFade.whenScrollable(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.zero,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConnectionSignalPanel(
                          signal: online
                              ? ConnectionSignal.active
                              : clean
                              ? ConnectionSignal.observedOff
                              : ConnectionSignal.manual,
                          surface: c.canvas,
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Swap(
                                child: BalancedText(
                                  online
                                      ? 'This phone is connected to a network'
                                      : clean
                                      ? 'This phone is offline'
                                      : 'Check this phone',
                                  key: ValueKey((online, clean)),
                                  textAlign: TextAlign.center,
                                  style: context.type.title2.copyWith(
                                    color: c.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Swap(
                                child: BalancedText(
                                  online
                                      ? 'Turn on Airplane mode before you sign.'
                                      : clean
                                      ? 'Nothing is on. You can sign now.'
                                      : 'Confirm the settings this phone cannot read.',
                                  key: ValueKey((online, clean)),
                                  textAlign: TextAlign.center,
                                  style: context.type.callout.copyWith(
                                    color: c.inkSecondary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 22),
                              if (!android) ConnectionPathNotice(observation),
                              if (VaultMotion.reduced(context))
                                facts
                              else
                                Shaker(trigger: _misses, child: facts),
                              const SizedBox(height: 16),
                              if (android) ...[
                                if (active.contains(
                                      ConnectionWarningCause.wifiOn,
                                    ) ||
                                    active.contains(
                                      ConnectionWarningCause.bluetoothOn,
                                    ))
                                  foundation.VaultButton.secondary(
                                    label: ShellCopy.openConnectionSettings,
                                    onPressed: widget.connections.openSettings,
                                  ),
                                if (active.contains(
                                  ConnectionWarningCause.locationServicesOn,
                                )) ...[
                                  const SizedBox(height: 8),
                                  foundation.VaultButton.secondary(
                                    label: ScreenCopy.openLocationSettings,
                                    onPressed: () =>
                                        widget.connections.openSettings(
                                          target:
                                              ConnectionSettingsTarget.location,
                                        ),
                                  ),
                                ],
                              ] else ...[
                                BalancedText(
                                  ScreenCopy.openControlCenterAdvice,
                                  style: context.type.callout.copyWith(
                                    color: c.inkSecondary,
                                  ),
                                ),
                                if (active.contains(
                                  ConnectionWarningCause.locationServicesOn,
                                )) ...[
                                  const SizedBox(height: 8),
                                  BalancedText(
                                    ScreenCopy.locationSettingsAdvice,
                                    style: context.type.callout.copyWith(
                                      color: c.inkSecondary,
                                    ),
                                  ),
                                ],
                              ],
                              if (widget.connections.settingsFailure
                                  case final failure?)
                                Semantics(
                                  liveRegion: true,
                                  child: Text(controllerMessageText(failure)),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Dock(
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (VaultMotion.reduced(context))
                        notice
                      else
                        AnimatedSize(
                          duration: VaultMotion.base,
                          curve: VaultMotion.easeOut,
                          alignment: Alignment.topCenter,
                          child: notice,
                        ),
                      foundation.VaultButton(
                        label: ScreenCopy.checkAgain,
                        onPressed: _checking ? null : _check,
                      ),
                      if (online) ...[
                        const SizedBox(height: Dock.gap),
                        foundation.VaultButton.plain(
                          identifier:
                              VaultSemanticIds.homeIgnoreConnectionWarning,
                          label: ScreenCopy.ignoreAndProceed,
                          onPressed: () {
                            Haptics.warning();
                            if (widget.onIgnore() &&
                                ModalRoute.of(context)?.isCurrent == true) {
                              Navigator.of(context).pop();
                            }
                          },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _currentFrame(BuildContext context) => PopScope(
    child: VaultIosEdgeBack(
      enabled: true,
      onBack: _close,
      child: VaultFloatingSheet(
        maxHeight: widget.maxHeight,
        child: VaultSheetContents(
          title: ScreenCopy.thisPhoneNow,
          onClose: _close,
          child: _currentContents(context),
        ),
      ),
    ),
  );

  Widget _currentContents(BuildContext context) {
    final observation = widget.connections.observation;
    final android = observation.support == ConnectionSupport.observed;
    final active = observation.homeBlockingCauses;
    final incomplete = active.isEmpty ? observation.warning : null;
    String setting(ConnectionSetting value) => switch (value) {
      ConnectionSetting.on => ShellCopy.on,
      ConnectionSetting.off => ShellCopy.off,
      ConnectionSetting.unknown => ShellCopy.checkManually,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ConnectionSignalPanel(
          currentUi: true,
          signal: active.isEmpty
              ? ConnectionSignal.manual
              : ConnectionSignal.active,
          height: 120,
        ),
        if (!android) ConnectionPathNotice(observation),
        if (!android &&
            observation.networkStatus == NetworkConnectionStatus.unknown)
          const ConnectionFactRow(
            label: ScreenCopy.networkConnection,
            value: ShellCopy.checkManually,
          ),
        ConnectionFactRow(
          label: ShellCopy.airplaneMode,
          value: setting(observation.airplaneMode),
        ),
        ConnectionFactRow(
          label: ShellCopy.wiFi,
          value: setting(observation.wifi),
          attention: active.contains(ConnectionWarningCause.wifiOn),
        ),
        ConnectionFactRow(
          label: ShellCopy.bluetooth,
          value: setting(observation.bluetooth),
          attention: active.contains(ConnectionWarningCause.bluetoothOn),
        ),
        ConnectionFactRow(
          label: ScreenCopy.locationServices,
          value: setting(observation.locationServices),
          attention: active.contains(ConnectionWarningCause.locationServicesOn),
        ),
        if (android) ...[
          if (active.contains(ConnectionWarningCause.wifiOn) ||
              active.contains(ConnectionWarningCause.bluetoothOn))
            VaultButton(
              label: ShellCopy.openConnectionSettings,
              kind: VaultButtonKind.secondary,
              onPressed: widget.connections.openSettings,
            ),
          if (active.contains(ConnectionWarningCause.locationServicesOn))
            VaultButton(
              label: ScreenCopy.openLocationSettings,
              kind: VaultButtonKind.secondary,
              onPressed: () => widget.connections.openSettings(
                target: ConnectionSettingsTarget.location,
              ),
            ),
        ] else ...[
          const Text(ScreenCopy.openControlCenterAdvice),
          if (active.contains(ConnectionWarningCause.locationServicesOn))
            const Text(ScreenCopy.locationSettingsAdvice),
        ],
        if (incomplete != null) Text(incomplete),
        if (widget.connections.settingsFailure case final failure?)
          Text(controllerMessageText(failure)),
        VaultButton(
          label: ScreenCopy.checkAgain,
          onPressed: _checking ? null : _check,
        ),
        if (active.isNotEmpty)
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.homeIgnoreConnectionWarning,
            child: TextButton(
              onPressed: () {
                if (widget.onIgnore() &&
                    ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.of(context).pop();
                }
              },
              child: const Text(ScreenCopy.ignoreAndProceed),
            ),
          ),
      ],
    );
  }

  void _close() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop();
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    await widget.connections.refresh();
    if (!mounted) return;
    final observation = widget.connections.observation;
    final offline =
        widget.connections.settingsFailure == null &&
        switch (observation.support) {
          ConnectionSupport.observed =>
            observation.wifi == ConnectionSetting.off &&
                observation.bluetooth == ConnectionSetting.off &&
                observation.locationServices == ConnectionSetting.off,
          ConnectionSupport.iosPath =>
            observation.networkStatus == NetworkConnectionStatus.notDetected &&
                observation.locationServices == ConnectionSetting.off,
          ConnectionSupport.staticOnly => false,
        };
    final currentUi =
        widget.connections.settingsFailure != null ||
        homeConnectionWarningNeedsCurrentUi(widget.connections.observation);
    setState(() {
      _checking = false;
      if (!offline && !currentUi) _misses++;
    });
    if (!currentUi) {
      if (offline) {
        Haptics.success();
      } else {
        Haptics.warning();
      }
    }
    if (offline && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }
}

/// A display-only warning for an admitted scan or frozen review.
class HomeConnectionWarningStrip extends StatelessWidget {
  const HomeConnectionWarningStrip({super.key, required this.connections});

  final ConnectionStateController connections;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connections,
    builder: (context, _) {
      final observation = connections.observation;
      final text = _activeConnectionWarning(observation);
      if (text.isEmpty) return const SizedBox.shrink();
      return Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: VaultCautionCard(text: text),
        ),
      );
    },
  );
}

class HomeConnectionWarningAction extends StatelessWidget {
  const HomeConnectionWarningAction({
    super.key,
    required this.observation,
    required this.onPressed,
  });

  final ConnectionObservation observation;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.center,
    child: VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.homeConnectionWarning,
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(foregroundColor: context.warningMark),
        icon: const VaultIcon(VaultGlyph.warning, size: 20),
        label: Text(
          _activeConnectionWarning(observation),
          textAlign: TextAlign.center,
        ),
      ),
    ),
  );
}

String _activeConnectionWarning(ConnectionObservation observation) {
  final causes = observation.homeBlockingCauses;
  return [
    if (causes.contains(ConnectionWarningCause.networkDetected))
      ModelCopy.connectionPath(observation)!,
    if (causes.contains(ConnectionWarningCause.wifiOn))
      ShellCopy.turnOffWiFiBeforeSigning,
    if (causes.contains(ConnectionWarningCause.bluetoothOn))
      ShellCopy.turnOffBluetoothBeforeSigning,
    if (causes.contains(ConnectionWarningCause.locationServicesOn))
      ScreenCopy.turnOffLocationServices,
  ].join(' ');
}
