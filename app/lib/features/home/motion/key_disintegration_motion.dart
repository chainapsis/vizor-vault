import 'dart:math' as math;

/// The short, bounded dust trail left by the key's cutout surface.
abstract final class KeyDisintegrationMotion {
  static const duration = Duration(milliseconds: 400);
  static const maxDrift = 0.04;

  // Surface samples of the bundled public padlock.glb, in key-local units.
  // The importer mirrors glTF Z; the front samples sit just inside the bow.
  static const samples = <(double, double, double)>[
    (-0.160309, -0.258217, 0.001148),
    (-0.254879, -0.392641, 0.001148),
    (-0.171535, -0.666564, 0.001148),
    (-0.226959, -0.286139, 0.001148),
    (-0.163755, -0.437511, 0.001148),
    (-0.207562, -0.495380, 0.001148),
    (0.235473, -0.280679, 0.001148),
    (0.173761, -0.644660, 0.001148),
    (0.138780, -0.202807, 0.001148),
    (-0.121893, -0.331720, 0.001148),
    (0.148409, -0.256324, 0.001148),
    (0.117565, -0.692338, 0.001148),
    (-0.145753, -0.450840, 0.001148),
    (0.148540, -0.489585, 0.001148),
    (-0.158039, -0.596440, 0.001148),
    (-0.134491, -0.628235, 0.001148),
    (-0.115951, -0.573756, 0.001148),
    (0.274491, -0.613600, 0.001148),
    (-0.195546, -0.402590, 0.001148),
    (0.304160, -0.494044, 0.006912),
    (-0.138494, -0.702748, 0.003272),
    (0.198937, -0.569147, 0.001148),
    (-0.135635, -0.547452, 0.001148),
    (0.195484, -0.420934, 0.001148),
  ];

  static double birth(int index) {
    final height = (samples[index].$2 + 0.753197) / 0.770418;
    return height * 0.72 + 0.08 + (index % 5) * 0.018;
  }

  /// Null outside a grain's lifetime. No trail survives the 400 ms effect.
  static ({double size, double x, double y, double z})? grain(
    int index,
    double progress,
  ) {
    final age = (progress - birth(index)) / 0.22;
    if (progress <= 0 || progress >= 1 || age < 0 || age >= 1) return null;
    final angle = index * 2.399963;
    return (
      size: (0.008 + (index % 3) * 0.002) * (1 - age),
      x: math.cos(angle) * 0.03 * age,
      y: 0.024 * age,
      z: -0.006 * age,
    );
  }
}
