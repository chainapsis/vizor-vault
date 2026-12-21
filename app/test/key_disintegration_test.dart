import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:vizor_vault/features/home/motion/key_disintegration_motion.dart';
import 'package:vizor_vault/features/home/widgets/key_disintegration.dart';

// Resource doubles exercise the real graph/material lifetime without a host GPU.
class _Parameters implements MaterialParameters {
  final values = <String, Object>{};
  @override
  void setFloat(String name, double value) => values[name] = value;
  @override
  void setVec4(String name, vm.Vector4 value) => values[name] = value.clone();
  @override
  void setMat4(String name, vm.Matrix4 value) => values[name] = value.clone();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cutout implements PreprocessedMaterial {
  @override
  final _Parameters parameters = _Parameters();
  @override
  bool doubleSided = false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Geometry implements Geometry {
  @override
  int get localBoundsVersion => 0;
  @override
  vm.Aabb3? get localBounds => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Rig {
  final original = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(0.8, 0.8, 0.8, 1)
    ..metallicFactor = 1
    ..roughnessFactor = 0.15;
  final cutout = _Cutout();
  final model = Node();
  final grainRoot = Node();
  final grains = [
    for (var i = 0; i < KeyDisintegrationMotion.samples.length; i++) Node(),
  ];
  late final key = Node(name: 'KEY', mesh: Mesh(_Geometry(), original));
  late final effect = KeyDisintegration.withResources(
    materials: {'KEY:0': cutout},
    grainRoot: grainRoot,
    grains: grains,
  );
  _Rig() {
    model.add(key);
    grainRoot.addAll(grains);
    effect.bind(model);
    effect.reset();
  }
  Material get material => key.mesh!.primitives.single.material;
}

void main() {
  test(
    'warm-up draws ordinary and cutout materials with every grain attached',
    () async {
      final rig = _Rig();
      final geometry = rig.key.mesh!.primitives.single.geometry;
      var draws = 0;
      await rig.effect.warmUp(() async {
        if (draws++ == 0) {
          expect(rig.material, same(rig.original));
          expect(rig.grainRoot.visible, isFalse);
        } else {
          expect(rig.material, same(rig.cutout));
          expect(rig.grainRoot.visible, isTrue);
          expect(rig.grains, hasLength(24));
          expect(rig.grains.every((grain) => grain.visible), isTrue);
          expect(rig.cutout.parameters.values['progress'], 0.5);
          expect(rig.key.mesh!.primitives.single.geometry, same(geometry));
        }
      });
      expect(draws, 2);
      expect(rig.material, same(rig.original));
      expect(rig.grainRoot.visible, isFalse);
    },
  );

  test(
    'a warm-up failure restores the metal and retires every grain',
    () async {
      final rig = _Rig();
      var draws = 0;
      await expectLater(
        rig.effect.warmUp(() async {
          if (++draws == 2) throw StateError('public warm-up failure');
        }),
        throwsStateError,
      );
      expect(rig.material, same(rig.original));
      expect(rig.grainRoot.visible, isFalse);
    },
  );

  test('repeated exits restore the original finish for each next unlock', () {
    final rig = _Rig();
    for (var attempt = 0; attempt < 3; attempt++) {
      rig.effect.update(0.5);
      expect(rig.material, same(rig.cutout));
      expect(rig.grainRoot.visible, isTrue);
      expect(rig.grains.any((grain) => grain.visible), isTrue);
      expect((rig.cutout.parameters.values['base_color'] as vm.Vector4).a, 1);
      expect(rig.cutout.parameters.values['metallic'], 1);
      expect(rig.cutout.parameters.values['roughness'], 0.15);
      rig.effect.update(1);
      expect(rig.material, same(rig.original));
      expect(rig.grainRoot.visible, isFalse);
      rig.effect.update(0);
      expect(rig.material, same(rig.original));
      expect(rig.grainRoot.visible, isFalse);
    }
  });

  test(
    'new input mid-effect clears old origins and the next key is intact',
    () {
      final rig = _Rig();
      rig.effect.update(0.5);
      final index = rig.grains.indexWhere((grain) => grain.visible);
      expect(index, greaterThanOrEqualTo(0));
      final old = rig.grains[index].position;
      rig.effect.reset();
      expect(rig.grainRoot.visible, isFalse);
      expect(rig.material, same(rig.original));
      rig.key.position = vm.Vector3(2, 0, 0);
      rig.effect.update(0.5);
      expect(rig.grains[index].position.x - old.x, closeTo(2, 1e-6));
      rig.effect.reset();
      expect(rig.grainRoot.visible, isFalse);
      expect(rig.material, same(rig.original));
      expect(rig.key.scale, vm.Vector3.all(1));
    },
  );
}
