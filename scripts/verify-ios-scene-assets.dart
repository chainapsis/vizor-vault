// Read-only check of Flutter's signed output. Use flutter_tools' package config.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:standard_message_codec/standard_message_codec.dart';

void main(List<String> arguments) {
  final root = Directory(arguments.single);
  File asset(String path) => File('${root.path}/$path');
  final assets = const StandardMessageCodec().decodeMessage(
    ByteData.sublistView(asset('AssetManifest.bin').readAsBytesSync()),
  ) as Map;
  const sample = 'packages/flutter_scene/assets/royal_esplanade.png';
  if (assets.containsKey(sample) || asset(sample).existsSync()) {
    throw StateError('Unused sample environment bundled');
  }
  verifyTree(root, assets, 'flutter_scene_generated', {
    'materials#shaderbundle',
  });
  verifyTree(root, assets, 'packages/flutter_scene/flutter_scene_generated', {
    'physical#shaderbundle',
    'base',
  });
}

void verifyTree(
  Directory root,
  Map assets,
  String generated,
  Set<String> requiredShaders,
) {
  File asset(String path) => File('${root.path}/$path');
  final manifest =
      jsonDecode(asset('$generated/manifest.json').readAsStringSync()) as Map;
  final expected = <String>{'$generated/manifest.json'};
  // flutter_scene creates these two metadata files in its own package.
  if (generated.startsWith('packages/')) {
    for (final path in [
      '$generated/.gitignore',
      '$generated/metal_ios/.gitignore',
    ]) {
      if (asset(path).existsSync()) expected.add(path);
    }
  }
  final shaders = <String>{};
  for (final entry in manifest['entries'] as List) {
    final target = entry['target'];
    final file = entry['file'] as String;
    if (target != null && target != 'metalIos') {
      throw StateError('Unexpected shader target $target');
    }
    if (file.endsWith('.shaderbundle')) {
      if (target != 'metalIos' || asset('$generated/$file').lengthSync() == 0) {
        throw StateError('Invalid Metal shader $file');
      }
      shaders.add(entry['id'] as String);
    }
    expected.add('$generated/$file');
  }
  if (!shaders.containsAll(requiredShaders)) {
    throw StateError(
      'Missing Metal shaders: ${requiredShaders.difference(shaders)}',
    );
  }
  final bundled = Directory('${root.path}/$generated')
      .listSync(recursive: true)
      .whereType<File>()
      .map((file) => file.path.substring(root.path.length + 1))
      .toSet();
  final listed = assets.keys
      .cast<String>()
      .where((path) => path.startsWith('$generated/'))
      .toSet();
  for (final actual in [bundled, listed]) {
    final diff = {
      ...expected.difference(actual),
      ...actual.difference(expected),
    };
    if (diff.isNotEmpty) throw StateError('Scene asset mismatch: $diff');
  }
  for (final path in expected) {
    final variants = assets[path] as List;
    if (!variants.any((variant) => variant['asset'] == path)) {
      throw StateError('Missing default asset variant for $path');
    }
    if (path.endsWith('.index.json')) {
      final index = jsonDecode(asset(path).readAsStringSync()) as Map;
      for (final key in ['shaderBundleFileName', 'sidecarFileName']) {
        final reference = Uri.parse(path).resolve(index[key] as String).path;
        if (!expected.contains(reference)) {
          throw StateError('Missing $reference referenced by $path');
        }
      }
    }
  }
  print(
    'Verified $shaders Metal material shaders and ${expected.length} scene assets.',
  );
}
