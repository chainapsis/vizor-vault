import 'package:material_ui/material_ui.dart';

import '../../../core/design/haptics.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultSizing, VaultSheetTokens;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart' show VaultSpace;
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/motion/swap.dart';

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

import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/note.dart';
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

  bool get _hasDetectedNetwork =>
      widget.connections.observation.networkStatus ==
      NetworkConnectionStatus.detected;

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
      final online = observation.homeBlockingCauses.isNotEmpty;
      final c = context.colors;
      final notice = useCurrent
          ? const SizedBox(width: double.infinity)
          : Swap(
              child: _misses == 0 || !online
                  ? const SizedBox(
                      key: ValueKey('none'),
                      width: double.infinity,
                    )
                  : Padding(
                      key: ValueKey(_misses),
                      padding: const EdgeInsets.only(top: VaultSpace.sm),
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
      return _frame(context, online: online, notice: notice);
    },
  );

  Widget _frame(
    BuildContext context, {
    required bool online,
    required Widget notice,
  }) => PopScope(
    child: VaultIosEdgeBack(
      enabled: true,
      onBack: _close,
      child: VaultFloatingSheet(
        maxHeight: widget.maxHeight,
        child: VaultSheetContents(
          title: online
              ? ScreenCopy.setPhoneOffline
              : ScreenCopy.checkThisPhone,
          showTitle: !online,
          onClose: _close,
          constrainBody: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (online && widget.connections.settingsFailure == null)
                ConnectionSignalPanel(
                  signal: _hasDetectedNetwork
                      ? ConnectionSignal.active
                      : ConnectionSignal.manual,
                  currentUi: !_hasDetectedNetwork,
                  height: 144,
                  surface: context.colors.canvas,
                )
              else if (online)
                const SizedBox(height: VaultSpace.lg),
              Flexible(
                key: const ValueKey('connection-remediation-body'),
                child: EdgeFade.whenScrollable(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: VaultSpace.sm),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: _currentContents(context),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: VaultMotion.reduced(context)
                              ? notice
                              : AnimatedSize(
                                  duration: VaultMotion.base,
                                  curve: VaultMotion.easeOut,
                                  alignment: Alignment.topCenter,
                                  child: notice,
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
                      foundation.VaultButton(
                        key: ValueKey(_checking),
                        label: _checking
                            ? ScreenCopy.homeCheckingConnection
                            : ScreenCopy.checkAgain,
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
    Widget fact(
      String label,
      ConnectionSetting state, {
      bool safeWhenOn = false,
    }) {
      final unknown = state == ConnectionSetting.unknown;
      final ok =
          state == (safeWhenOn ? ConnectionSetting.on : ConnectionSetting.off);
      final ink = unknown
          ? context.colors.inkSecondary
          : ok
          ? context.colors.ok
          : context.colors.warnInk;
      return MergeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              ExcludeSemantics(
                child: SizedBox.square(
                  dimension: 18,
                  child: unknown
                      ? Center(
                          child: Text(
                            '—',
                            style: context.type.callout.copyWith(color: ink),
                          ),
                        )
                      : VaultIcon(
                          ok ? VaultGlyph.check : VaultGlyph.warning,
                          size: 18,
                          color: ink,
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: context.type.callout.copyWith(
                    color: context.colors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  setting(state),
                  textAlign: TextAlign.end,
                  style: context.type.callout.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget settingsLink(String label, String help, VoidCallback onTap) =>
        VaultRowPress(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: context.type.body.copyWith(
                          color: context.colors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        help,
                        style: context.type.footnote.copyWith(
                          color: context.colors.inkSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                VaultIcon(
                  VaultGlyph.chevronRight,
                  size: 16,
                  color: context.colors.inkTertiary,
                ),
              ],
            ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (active.isNotEmpty)
          Column(
            children: [
              BalancedText(
                _hasDetectedNetwork
                    ? 'This phone is connected to a network'
                    : ScreenCopy.setPhoneOffline,
                textAlign: TextAlign.center,
                style: context.type.title2.copyWith(color: context.colors.ink),
              ),
              const SizedBox(height: 6),
              BalancedText(
                ShellCopy.turnOnAirplaneModeBeforeSigning,
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
            ],
          ),
        if (incomplete != null) Note(incomplete),
        if (!android && ModelCopy.connectionPath(observation) != null)
          ConnectionPathNotice(observation),
        GroupCard(
          dividerIndent: 16,
          children: [
            if (!android &&
                observation.networkStatus == NetworkConnectionStatus.unknown)
              fact(ScreenCopy.networkConnection, ConnectionSetting.unknown),
            fact(
              ScreenCopy.homeTurnOnAirplaneMode,
              observation.airplaneMode,
              safeWhenOn: true,
            ),
            fact(ScreenCopy.turnOffWifi, observation.wifi),
            fact(ScreenCopy.turnOffBluetooth, observation.bluetooth),
            fact(
              ScreenCopy.homeTurnOffLocationServices,
              observation.locationServices,
            ),
          ],
        ),
        if (android) ...[
          if (!active.contains(ConnectionWarningCause.wifiOn) &&
              !active.contains(ConnectionWarningCause.bluetoothOn) &&
              [
                observation.airplaneMode,
                observation.wifi,
                observation.bluetooth,
              ].contains(ConnectionSetting.unknown))
            Text(
              ScreenCopy.homeConnectionSettingsAdvice,
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          if (observation.locationServices == ConnectionSetting.unknown)
            Text(
              ScreenCopy.homeLocationSettingsAdvice,
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          if (!_checking &&
              (active.contains(ConnectionWarningCause.wifiOn) ||
                  active.contains(ConnectionWarningCause.bluetoothOn) ||
                  active.contains(ConnectionWarningCause.locationServicesOn)))
            GroupCard(
              dividerIndent: 16,
              children: [
                if (active.contains(ConnectionWarningCause.wifiOn) ||
                    active.contains(ConnectionWarningCause.bluetoothOn))
                  settingsLink(
                    ShellCopy.openConnectionSettings,
                    '${ScreenCopy.airplaneMode}, ${ScreenCopy.wifi} & ${ScreenCopy.bluetooth}',
                    widget.connections.openSettings,
                  ),
                if (active.contains(ConnectionWarningCause.locationServicesOn))
                  settingsLink(
                    ScreenCopy.openLocationSettings,
                    ScreenCopy.locationServices,
                    () => widget.connections.openSettings(
                      target: ConnectionSettingsTarget.location,
                    ),
                  ),
              ],
            ),
        ] else ...[
          const Text(ScreenCopy.openControlCenterAdvice),
          if (active.contains(ConnectionWarningCause.locationServicesOn) ||
              observation.locationServices == ConnectionSetting.unknown)
            const Text(ScreenCopy.locationSettingsAdvice),
        ],
        if (widget.connections.settingsFailure case final failure?)
          Note(controllerMessageText(failure), tone: NoteTone.danger),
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
