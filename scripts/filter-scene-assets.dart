// Run with the pinned Flutter SDK's flutter_tools package configuration so
// AssetManifest.bin is decoded and encoded by the bundler's own codec.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:standard_message_codec/standard_message_codec.dart';

void main(List<String> arguments) {
  final target = switch (arguments.first) {
    'android' => 'openglEs,vulkan',
    'ios' => 'metalIos',
    _ => throw ArgumentError('Unsupported platform'),
  };
  final root = Directory(arguments.last);
  File asset(String name) => File('${root.path}/$name');
  const generated = 'flutter_scene_generated';
  final scene = asset('$generated/manifest.json');
  final manifest = jsonDecode(scene.readAsStringSync()) as Map;
  final entries = manifest['entries'] as List;
  final keep = <String>{};
  entries.removeWhere((entry) {
    if (entry['target'] != null && entry['target'] != target) return true;
    final name = entry['file'] as String;
    if (!asset('$generated/$name').existsSync()) {
      throw StateError('Missing generated asset $name');
    }
    keep.add('$generated/$name');
    return false;
  });
  if (!keep.any((path) => path.endsWith('.shaderbundle'))) {
    throw StateError('Missing material shaders for $target');
  }
  const codec = StandardMessageCodec();
  final binary = asset('AssetManifest.bin');
  final assets = codec.decodeMessage(
    ByteData.sublistView(binary.readAsBytesSync()),
  ) as Map;
  final remove = <String>{
    'packages/flutter_scene/assets/royal_esplanade.png',
    '$generated/.gitignore',
    for (final file in Directory(
      '${root.path}/$generated',
    ).listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.shaderbundle') ||
          file.path.endsWith('.index.json') ||
          file.path.endsWith('.fmat.json'))
        file.path.substring(root.path.length + 1),
  }..removeAll(keep);
  for (final name in remove) {
    assets.remove(name);
    if (asset(name).existsSync()) asset(name).deleteSync();
  }
  scene.writeAsStringSync(jsonEncode(manifest));
  // WriteBuffer can have spare capacity. Trailing bytes invalidate the
  // StandardMessageCodec envelope even when every asset entry is correct.
  final encoded = Uint8List.sublistView(codec.encodeMessage(assets)!);
  codec.decodeMessage(ByteData.sublistView(encoded));
  binary.writeAsBytesSync(encoded);
}
