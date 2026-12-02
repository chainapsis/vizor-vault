import 'package:material_ui/material_ui.dart';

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
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_components.dart';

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
  await showVaultDetailsSheet<void>(
    context,
    title: ScreenCopy.thisPhoneNow,
    child: Builder(
      builder: (context) {
        presentation.attach(ModalRoute.of(context)!);
        return _ConnectionRemediation(
          connections: connections,
          onCurrentUiChanged: presentation.showCurrentUi,
          onIgnore: () {
            if (!presentation.isCurrent) return false;
            controller.ignoreHomeConnectionWarning(walletEpoch: walletEpoch);
            return true;
          },
        );
      },
    ),
  );
}

class _ConnectionRemediation extends StatefulWidget {
  const _ConnectionRemediation({
    required this.connections,
    required this.onIgnore,
    required this.onCurrentUiChanged,
  });

  final ConnectionStateController connections;
  final bool Function() onIgnore;
  final ValueChanged<bool> onCurrentUiChanged;

  @override
  State<_ConnectionRemediation> createState() => _ConnectionRemediationState();
}

class _ConnectionRemediationState extends State<_ConnectionRemediation> {
  bool _checking = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.connections,
    builder: (context, _) {
      final observation = widget.connections.observation;
      final android = observation.support == ConnectionSupport.observed;
      final active = observation.homeBlockingCauses;
      widget.onCurrentUiChanged(
        _checking ||
            widget.connections.settingsFailure != null ||
            homeConnectionWarningNeedsCurrentUi(observation),
      );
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
            attention: active.contains(
              ConnectionWarningCause.locationServicesOn,
            ),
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
    },
  );

  Future<void> _check() async {
    setState(() => _checking = true);
    await widget.connections.refresh();
    if (!mounted) return;
    setState(() => _checking = false);
    if (widget.connections.observation.homeBlockingCauses.isEmpty &&
        ModalRoute.of(context)?.isCurrent == true) {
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
