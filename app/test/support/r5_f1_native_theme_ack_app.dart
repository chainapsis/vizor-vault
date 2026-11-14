// Test-only delivery gate: all stores/services are native, and only the
// already successful appearance ACK is held until its requesting sheet closes.
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/vault_controller.dart';

final class NativeAppearanceAckGate implements AppAppearanceStore {
  final _native = PlatformAppAppearanceStore();
  bool _gateNextWrite = true;

  @override
  Future<AppAppearance> read() => _native.read();

  @override
  Future<void> write(AppAppearance value) async {
    if (!_gateNextWrite) return _native.write(value);
    _gateNextWrite = false;
    final navigators = <NavigatorState>[];
    void visit(Element element) {
      if (element case StatefulElement(state: final NavigatorState state)) {
        navigators.add(state);
      }
      element.visitChildElements(visit);
    }

    WidgetsBinding.instance.rootElement!.visitChildElements(visit);
    if (navigators.length != 1) throw StateError('Expected one test navigator');
    Route<dynamic>? owner;
    // The predicate succeeds on the first route; this observes without popping.
    navigators.single.popUntil((route) {
      owner = route;
      return true;
    });
    if (owner is! PopupRoute) throw StateError('Expected a Theme sheet owner');
    await _native.write(value);
    while (owner!.isCurrent) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    debugPrint(
      'F1_NATIVE_THEME_ACK ${jsonEncode({'nativeWriteAck': true, 'appearance': value.name, 'ownerCurrentAtRelease': owner!.isCurrent, 'ownerActiveAtRelease': owner!.isActive})}',
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final appearance = AppAppearanceController(NativeAppearanceAckGate());
  await appearance.load();
  runApp(
    VaultApp(
      controller: VaultController(PlatformNativeService()),
      appearance: appearance,
      accountDisplayNameStore: PlatformAccountDisplayNameStore(),
      setupMetadataService: PlatformSetupMetadataService(),
    ),
  );
}
