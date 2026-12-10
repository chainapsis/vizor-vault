import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

import '../motion/key_disintegration_motion.dart';

/// Owns the key-only cutout materials and a fixed pool of neutral grains.
class KeyDisintegration {
  KeyDisintegration._(this._materials, this._grainRoot, this._grains);

  @visibleForTesting
  KeyDisintegration.withResources({
    required Map<String, PreprocessedMaterial> materials,
    required Node grainRoot,
    required List<Node> grains,
  }) : this._(materials, grainRoot, grains);

  static const asset = 'assets/home3d/materials/key_disintegration.fmat';
  final Map<String, PreprocessedMaterial> _materials;
  final Node _grainRoot;
  final List<Node> _grains;
  final _bindings =
      <(MeshPrimitive, PhysicallyBasedMaterial, PreprocessedMaterial)>[];
  final _meshNodes = <Node>{};
  final _origins = List<vm.Vector3?>.filled(
    KeyDisintegrationMotion.samples.length,
    null,
  );
  Node? _key;
  bool _active = false;

  static Iterable<(Node, String, MeshPrimitive)> _parts(Node key) sync* {
    final primitives = key.mesh?.primitives ?? const <MeshPrimitive>[];
    for (var i = 0; i < primitives.length; i++) {
      yield (key, '${key.name}:$i', primitives[i]);
    }
    for (final child in key.children) {
      yield* _parts(child);
    }
  }

  static Future<KeyDisintegration> load(Scene scene, Node model) async {
    final key = model.getChildByName('KEY');
    if (key == null) throw StateError('padlock.glb needs a KEY node.');
    final materials = <String, PreprocessedMaterial>{};
    for (final (_, name, _) in _parts(key)) {
      materials[name] = await loadFmatMaterial(asset);
    }
    final grainRoot = Node(name: 'key_grains');
    final geometry = CuboidGeometry(vm.Vector3.all(1));
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.36, 0.36, 0.36, 1)
      ..metallicFactor = 0.2
      ..roughnessFactor = 0.8;
    final mesh = Mesh(geometry, material);
    final grains = [
      for (var i = 0; i < KeyDisintegrationMotion.samples.length; i++)
        Node(name: 'key_grain_$i', mesh: mesh)
          ..position = vm.Vector3(0, -100, 0)
          ..scale = vm.Vector3.all(0.01),
    ];
    grainRoot.addAll(grains);
    scene.add(grainRoot);
    final effect = KeyDisintegration._(materials, grainRoot, grains);
    effect.bind(model);
    effect.reset();
    return effect;
  }

  /// Called after the look is applied, including a model hot reload.
  void bind(Node model) {
    _key = model.getChildByName('KEY')!;
    _bindings.clear();
    _meshNodes.clear();
    for (final (node, name, primitive) in _parts(_key!)) {
      final original = primitive.material as PhysicallyBasedMaterial;
      final dissolve = _materials[name];
      if (dissolve == null) {
        throw StateError('The key material layout changed.');
      }
      dissolve.parameters
        ..setVec4('base_color', original.baseColorFactor)
        ..setFloat('metallic', original.metallicFactor)
        ..setFloat('roughness', original.roughnessFactor);
      dissolve.doubleSided = original.doubleSided;
      _bindings.add((primitive, original, dissolve));
      _meshNodes.add(node);
    }
    _refreshMeshes();
  }

  void _refreshMeshes() {
    // The public mesh setter refreshes retained render items after a material
    // swap. Geometry and primitive slots stay shared; no GPU buffer is rebuilt.
    for (final node in _meshNodes) {
      node.mesh = Mesh.primitives(primitives: node.mesh!.primitives);
    }
  }

  /// Attach every effect pipeline for the existing offscreen warm-up.
  void prepareWarmUp() {
    update(0.5);
    _grainRoot.visible = true;
    for (final grain in _grains) {
      grain
        ..visible = true
        ..position = vm.Vector3(0, -100, 0)
        ..scale = vm.Vector3.all(0.01);
    }
  }

  Future<void> warmUp(Future<void> Function() draw) async {
    await draw();
    prepareWarmUp();
    try {
      await draw();
    } finally {
      reset();
    }
  }

  void reset() {
    if (_active) {
      for (final (primitive, original, _) in _bindings) {
        primitive.material = original;
      }
      _refreshMeshes();
    }
    _active = false;
    _grainRoot.visible = false;
    for (var i = 0; i < _origins.length; i++) {
      _origins[i] = null;
    }
  }

  void update(double progress) {
    final key = _key;
    if (key == null || progress <= 0 || progress >= 1) {
      reset();
      return;
    }
    final transform = key.globalTransform;
    final inverse = vm.Matrix4.inverted(transform);
    for (final (primitive, _, dissolve) in _bindings) {
      if (!_active) primitive.material = dissolve;
      dissolve.parameters
        ..setFloat('progress', progress)
        ..setMat4('key_to_local', inverse);
    }
    if (!_active) _refreshMeshes();
    _active = true;
    _grainRoot.visible = true;
    for (var i = 0; i < _grains.length; i++) {
      final pose = KeyDisintegrationMotion.grain(i, progress);
      final grain = _grains[i];
      grain.visible = pose != null;
      if (pose == null) continue;
      final point = KeyDisintegrationMotion.samples[i];
      final origin = _origins[i] ??= transform.transform3(
        vm.Vector3(point.$1, point.$2, point.$3),
      );
      grain
        ..position = origin + vm.Vector3(pose.x, pose.y, pose.z)
        ..scale = vm.Vector3.all(pose.size);
    }
  }
}
