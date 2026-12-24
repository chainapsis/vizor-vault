import 'package:material_ui/material_ui.dart';

import 'android_connection_facts.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/design/widgets/vault_toast.dart';

import '../../../core/design/haptics.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/theme/tokens.dart' show VaultSpace;
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/widgets/vault_text_action.dart';
import '../../../core/design/motion/swap.dart';

import '../native/connection_state_client.dart';
import '../../../app/app_controller.dart';
import 'connection_signal_panel.dart';
import '../state/connection_state_controller.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/task_components.dart' show showVaultSheet;
import '../../../core/l10n/vault_l10n.dart';

part 'connection_remediation.dart';
part 'home_connection_warning_strip.dart';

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
  final cleared = await showVaultSheet<bool>(
    context,
    builder: (context, _) {
      presentation.attach(ModalRoute.of(context)!);
      return _ConnectionRemediation(
        connections: connections,
        presentation: presentation,
        onIgnore: () {
          if (!presentation.isCurrent) return false;
          controller.ignoreHomeConnectionWarning(walletEpoch: walletEpoch);
          return true;
        },
      );
    },
  );
  if (cleared == true &&
      context.mounted &&
      walletEpoch == controller.walletPresentationEpoch &&
      _confirmedClear(connections)) {
    Haptics.success();
    showVaultToast(
      context,
      connections.observation.locationServices == ConnectionSetting.on
          ? ControllerMessageCode.connectionClearedWithLocation
          : ControllerMessageCode.connectionCleared,
    );
  }
}

// Absence of a blocker during a lifecycle reset is not a completed check.
bool _confirmedClear(ConnectionStateController connections) {
  final observation = connections.observation;
  if (!connections.hasObservation ||
      connections.settingsFailure != null ||
      observation.homeBlockingCauses.isNotEmpty ||
      observation.locationServices == ConnectionSetting.unknown) {
    return false;
  }
  return switch (observation.support) {
    ConnectionSupport.observed => !homeConnectionWarningNeedsCurrentUi(
      observation,
    ),
    ConnectionSupport.iosPath =>
      observation.networkStatus == NetworkConnectionStatus.notDetected,
    ConnectionSupport.staticOnly => false,
  };
}
