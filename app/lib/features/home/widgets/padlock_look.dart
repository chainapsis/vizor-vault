import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

/// One part's finish, as exported by the Padlock Playground.
class PartFinish {
  const PartFinish({
    required this.color,
    required this.metallic,
    required this.roughness,
    this.clearcoat = 0,
    this.clearcoatRoughness = 0,
  });

  factory PartFinish.fromJson(Map<String, dynamic> json) => PartFinish(
    color: (json['color'] as String?) ?? '#FFFFFF',
    metallic: (json['metallic'] as num?)?.toDouble() ?? 1,
    roughness: (json['roughness'] as num?)?.toDouble() ?? 0.5,
    clearcoat: (json['clearcoat'] as num?)?.toDouble() ?? 0,
    clearcoatRoughness: (json['clearcoatRoughness'] as num?)?.toDouble() ?? 0,
  );

  /// sRGB hex, e.g. "#E7E7E7".
  final String color;
  final double metallic;
  final double roughness;
  final double clearcoat;
  final double clearcoatRoughness;
}

/// The lock's look: lighting levels, tone and per-part materials, loaded from
/// assets/home3d/look/padlock_look.json (the JSON the Padlock Playground
/// copies, in the padlock prototype).
///
/// The studio lighting itself is baked into product_studio.hdr by the
/// prototype's tools/playground/make_env.py from the same file.
class PadlockLook {
  const PadlockLook({
    required this.background,
    required this.toneMapping,
    required this.exposure,
    required this.environmentIntensity,
    required this.environmentRotationDeg,
    required this.materials,
  });

  static const String asset = 'assets/home3d/look/padlock_look.json';

  /// Which glTF nodes each playground part covers.
  static const Map<String, List<String>> partNodes = {
    'body': ['Cube.004'],
    'plates': ['Cube.001', 'Cube.003'],
    'shackle': ['SHACKLE'],
    'plug': ['Cylinder.001'],
    'key': ['KEY'],
    'logo': ['Curve'],
  };

  final Color background;
  final ToneMappingMode toneMapping;
  final double exposure;
  final double environmentIntensity;
  final double environmentRotationDeg;
  final Map<String, PartFinish> materials;

  static Future<PadlockLook> load() async => PadlockLook.fromJson(
    jsonDecode(await rootBundle.loadString(asset)) as Map<String, dynamic>,
  );

  factory PadlockLook.fromJson(Map<String, dynamic> json) {
    final env = (json['environment'] as Map<String, dynamic>?) ?? const {};
    final materials = (json['materials'] as Map<String, dynamic>?) ?? const {};
    return PadlockLook(
      background: _hexColor((json['background'] as String?) ?? '#F7F7F7'),
      toneMapping: ToneMappingMode.values.firstWhere(
        (m) => m.name == json['toneMapping'],
        orElse: () => ToneMappingMode.pbrNeutral,
      ),
      exposure: (json['exposure'] as num?)?.toDouble() ?? 1,
      environmentIntensity: (env['intensity'] as num?)?.toDouble() ?? 1,
      environmentRotationDeg: (env['rotationDeg'] as num?)?.toDouble() ?? 0,
      materials: {
        for (final entry in materials.entries)
          entry.key: PartFinish.fromJson(entry.value as Map<String, dynamic>),
      },
    );
  }

  /// Exposure, tone mapping, light level and studio rotation.
  void applyToScene(Scene scene) {
    scene
      ..toneMapping = toneMapping
      ..exposure = exposure
      ..environmentIntensity = environmentIntensity
      // flutter_scene mirrors the model's depth on import, so a turn that
      // reads clockwise in the (three.js) playground is the opposite here.
      ..environmentTransform = vm.Matrix3.rotationY(
        -environmentRotationDeg * math.pi / 180,
      );
  }

  /// Gives every part its own material with the look's finish. In the model
  /// several parts share one material, so each part gets a fresh one rather
  /// than editing the shared original.
  void applyToModel(Node model) {
    for (final MapEntry(key: part, value: nodes) in partNodes.entries) {
      final finish = materials[part];
      if (finish == null) continue;
      final material = PhysicallyBasedMaterial()
        ..name = 'look:$part'
        ..baseColorFactor = _linearColor(finish.color)
        ..metallicFactor = finish.metallic
        ..roughnessFactor = finish.roughness;
      // Clearcoat switches to the heavier physical shader; only opt in when used.
      if (finish.clearcoat > 0) {
        material
          ..clearcoat = finish.clearcoat
          ..clearcoatRoughness = finish.clearcoatRoughness;
      }
      var found = false;
      for (final name in nodes) {
        final primitives = model.getChildByName(name)?.mesh?.primitives;
        if (primitives == null) continue;
        found = true;
        for (final primitive in primitives) {
          material.doubleSided = primitive.material.doubleSided;
          primitive.material = material;
        }
      }
      if (!found) {
        debugPrint(
          'PadlockLook: no node for part "$part" (${nodes.join(', ')})',
        );
      }
    }
  }

  static Color _hexColor(String hex) =>
      Color(0xFF000000 | int.parse(hex.replaceFirst('#', ''), radix: 16));

  /// glTF/flutter_scene base colours are linear; the playground's are sRGB hex.
  static vm.Vector4 _linearColor(String hex) {
    final value = int.parse(hex.replaceFirst('#', ''), radix: 16);
    double channel(int shift) {
      final c = ((value >> shift) & 0xFF) / 255;
      return c <= 0.04045
          ? c / 12.92
          : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    }

    return vm.Vector4(channel(16), channel(8), channel(0), 1);
  }
}
