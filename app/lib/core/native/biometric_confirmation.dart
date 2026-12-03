import 'dart:async';

import 'package:flutter/foundation.dart';

typedef BiometricConfirmationHandler = Future<bool> Function(
  BiometricConfirmation confirmation,
);

/// Public presentation data for one already-admitted native operation.
/// The ID correlates the UI reply; it grants no authorization or key access.
final class BiometricConfirmation extends ChangeNotifier {
  BiometricConfirmation({
    required this.id,
    required this.enable,
    required this.biometricName,
  });

  final String id, biometricName;
  final bool enable;
  bool _current = true;
  final _cancelled = Completer<bool>();

  bool get isCurrent => _current;
  Future<bool> get cancelled => _cancelled.future;

  String get action => enable ? 'Turn on' : 'Turn off';
  String get title => '$action $biometricName?';
  String get detail => enable
      ? 'You will be asked for $biometricName after your PIN or password.'
      : 'You will no longer be asked for $biometricName after your PIN or password.';

  void invalidate() {
    if (!_current) return;
    _current = false;
    _cancelled.complete(false);
    notifyListeners();
  }

  static BiometricConfirmation? parse(Object? value) {
    if (value is! Map ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'id', 'enable', 'biometricName'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(value['id'] as String) ||
        value['enable'] is! bool ||
        !const {
          'Face ID',
          'Touch ID',
          'Optic ID',
          'Biometrics',
        }.contains(value['biometricName'])) {
      return null;
    }
    return BiometricConfirmation(
      id: value['id'] as String,
      enable: value['enable'] as bool,
      biometricName: value['biometricName'] as String,
    );
  }
}
