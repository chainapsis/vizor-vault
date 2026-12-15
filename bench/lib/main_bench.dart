import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'bench.dart';

void main() {
  if (!kDebugMode) throw UnsupportedError('Debug bench only');
  runApp(const BenchApp());
}
