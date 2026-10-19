import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the decorative seal ships its exact resolution variants', () async {
    const asset = AssetImage('assets/marks/zcash-seal.webp');
    for (final scale in [1.0, 2.0, 3.0]) {
      final key = await asset.obtainKey(
        ImageConfiguration(devicePixelRatio: scale),
      );
      final folder = scale == 1 ? '' : '${scale.toStringAsFixed(1)}x/';
      expect(key.name, 'assets/marks/${folder}zcash-seal.webp');
      expect(key.scale, scale);
      expect((await rootBundle.load(key.name)).lengthInBytes, greaterThan(0));
    }
  });
}
