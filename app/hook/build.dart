import 'dart:io';

import 'package:flutter_scene/build_hooks.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    buildScenes(buildInput: input, buildOutput: output);
    await buildMaterials(buildInput: input, buildOutput: output);
    // The Xcode build owns a private generated tree. Keep its Git metadata
    // out of the asset bundle without touching the shared checkout.
    if (File.fromUri(
      input.packageRoot.resolve('.dart_tool/flutter_scene/pubspec.yaml'),
    ).existsSync()) {
      final ignore = File.fromUri(
        input.packageRoot.resolve('flutter_scene_generated/.gitignore'),
      );
      if (ignore.existsSync()) ignore.deleteSync();
    }
  });
}
