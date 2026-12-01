import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _family = 'MaterialSymbolsRounded';

Future<void>? _registration;
bool _registered = false;

/// Load the same font declared by the app. Older capture baselines can omit it
/// when they still use vector glyphs.
Future<void> loadMaterialSymbolsTestFont() =>
    _registration ??= _loadFromFontManifest();

Future<void> _loadFromFontManifest() async {
  final families = jsonDecode(
    await rootBundle.loadString('FontManifest.json'),
  ) as List<dynamic>;
  final matches = families.cast<Map<String, dynamic>>().where(
    (entry) => entry['family'] == _family,
  );
  if (matches.isEmpty) return;

  final font =
      (matches.single['fonts'] as List<dynamic>).single as Map<String, dynamic>;
  final loader = FontLoader(_family)
    ..addFont(rootBundle.load(font['asset'] as String));
  await loader.load();
  _registered = true;
}

/// An Icon's fixed layout can pass geometry tests even when it paints tofu.
void requireMaterialSymbolsForCapture(GlobalKey boundaryKey) {
  final symbols = find.descendant(
    of: find.byKey(boundaryKey),
    matching: find.byWidgetPredicate(
      (widget) => widget is Icon && widget.icon?.fontFamily == _family,
    ),
  );
  if (symbols.evaluate().isNotEmpty && !_registered) {
    throw StateError(
      'Capture contains $_family icons before the test font was registered.',
    );
  }
}
