// Vizor Vault 2026-11-30 prototype, lib/core/widgets/liquid_metal.dart.
// Source SHA-256: d2fc7a7ab2245b814745f4cb064102590ec6d96e857759029fd11f9470536ca9.
// Liquid metal: a Flutter port of Paper Shaders' liquid-metal (image mode).
// https://github.com/paper-design/shaders (Apache-2.0)
//
// Taken from Vizor Wallet (chainapsis/vizor-wallet, Apache-2.0,
// lib/src/core/widgets/liquid_metal.dart) and kept close to it, so a fix made
// in one app can be copied to the other. What differs here: the background is
// clear unless set; nothing is drawn or animated before there is a shape to
// show; a shape that arrives after its screen fades in; and the loaded shader
// and shapes are kept as values, so a second showing starts with its first
// frame.
//
// Needs `shaders: [shaders/liquid_metal.frag]` under `flutter:` in pubspec.yaml.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// A chrome-like animated material filling an input shape.
///
/// [image] is a pre-baked texture with the edge field in red and opacity in green.
/// The metal moves without end. With Reduce Motion on it is a still picture.
class LiquidMetal extends StatefulWidget {
  const LiquidMetal({
    super.key,
    required this.image,
    this.colorBack = const Color(0x00000000),
    this.colorTint = const Color(0xFFFFFFFF),
    this.repetition = 2,
    this.softness = .1,
    this.shiftRed = .3,
    this.shiftBlue = .3,
    this.distortion = .07,
    this.contour = .4,
    this.angle = 70,
    this.speed = 1,
    this.frame = 0,
    this.scale = .6,
    this.fit = BoxFit.contain,
    this.adaptive = true,
    this.placeholder,
    this.fadeIn = true,
  });

  static const shaderAsset = 'shaders/liquid_metal.frag';

  final ImageProvider image;

  /// Painted around the shape. Clear unless set: the page shows through.
  final Color colorBack;

  /// Blended over the metal with color burn.
  final Color colorTint;

  /// Density of the stripes, 1 to 10.
  final double repetition;

  /// Blur between stripes, 0 to 1.
  final double softness;

  /// Chromatic dispersion of the red and blue channels, -1 to 1.
  final double shiftRed;
  final double shiftBlue;

  /// Noise warping the stripes, 0 to 1.
  final double distortion;

  /// Edge hardness up to 0.4; above 0.5 the stripes bend along the edges.
  final double contour;

  /// Direction of the stripes in degrees, 0 to 360.
  final double angle;

  /// Animation speed; 0 stops the ticker.
  final double speed;

  /// Starting point of the animation in milliseconds.
  final double frame;

  /// Zoom of the graphic, 0.1 to 4.
  final double scale;

  /// [BoxFit.contain] or [BoxFit.cover].
  final BoxFit fit;

  /// Drops to half the frame rate, then to a still frame, when the device
  /// can't hold 45 fps. Release and profile builds only. With Reduce Motion
  /// on, the widget always shows the still frame at [frame].
  final bool adaptive;
  final Widget? placeholder;

  /// Disable when a parent already animates the transition from the placeholder.
  final bool fadeIn;

  /// Holds every instance still at its [frame]. Tests set it once (in
  /// `test/flutter_test_config.dart`) so screens that show the endless motion
  /// can still settle; the shape and colors paint as usual.
  @visibleForTesting
  static bool debugDisableMotion = false;

  /// Forgets the loaded shader and shapes, so a test sees a first showing.
  @visibleForTesting
  static void debugForgetLoaded() => _LiquidMetalState._forgetLoaded();

  @override
  State<LiquidMetal> createState() => _LiquidMetalState();
}

class _LiquidMetalState extends State<LiquidMetal>
    with SingleTickerProviderStateMixin {
  // The compiled shader, once it has loaded.
  static ui.FragmentProgram? _program;

  // Processed textures by image, most recent last, so showing a shape again
  // is instant. Each is a few MB of GPU memory, so only a few are kept.
  static const _cacheSize = 3;
  static final _textures = <ImageProvider, ui.Image>{};

  // How much motion this device affords, shared by every instance and only
  // ever lowered: 0 = every frame, 1 = every other frame, 2 = still.
  static int _motionTier = 0;

  static void _forgetLoaded() {
    _program = null;
    for (final texture in _textures.values) {
      texture.dispose();
    }
    _textures.clear();
  }

  late final Ticker _ticker = createTicker(_tick);
  late final ValueNotifier<double> _time = ValueNotifier(widget.frame / 1000);
  late final ImageStreamListener _listener = ImageStreamListener(_onImage);
  Duration _lastTick = Duration.zero;
  double _pendingTime = 0;
  int _tickCount = 0;
  Duration _probeStart = Duration.zero;
  int _probeFrames = 0;
  ImageStream? _stream;
  ui.FragmentShader? _shader;
  ui.Image? _texture;
  int _job = 0;

  // The shape was not there for the first frame, so it fades in.
  bool _arrivedLate = false;

  @override
  void initState() {
    super.initState();
    final program = _program;
    if (program != null) {
      _shader = program.fragmentShader();
      return;
    }
    ui.FragmentProgram.fromAsset(LiquidMetal.shaderAsset).then((program) {
      _program = program;
      if (!mounted) return;
      setState(() {
        _shader = program.fragmentShader();
        _arrivedLate = true;
      });
      _syncTicker();
    }, onError: (Object _, StackTrace _) {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveImage();
    _syncTicker();
  }

  @override
  void didUpdateWidget(LiquidMetal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.image != oldWidget.image) _resolveImage();
    if (widget.frame != oldWidget.frame) _time.value = widget.frame / 1000;
    _syncTicker();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _ticker.dispose();
    _time.dispose();
    _shader?.dispose();
    _texture?.dispose();
    super.dispose();
  }

  void _syncTicker() {
    final reduceMotion = VaultMotion.reduced(context);
    if (reduceMotion) _time.value = widget.frame / 1000;
    final animate =
        widget.speed != 0 &&
        !reduceMotion &&
        _motionTier < 2 &&
        !LiquidMetal.debugDisableMotion &&
        // Nothing to move until there is something to draw.
        _shader != null &&
        _texture != null;
    if (animate && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _probeFrames = 0;
      _ticker.start();
    } else if (!animate && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    final delta = elapsed - _lastTick;
    _lastTick = elapsed;
    _pendingTime += delta.inMicroseconds / 1e6 * widget.speed;
    if (_motionTier == 0 || (++_tickCount).isEven) {
      _time.value += _pendingTime;
      _pendingTime = 0;
    }
    if (widget.adaptive && !kDebugMode && _texture != null) {
      _probe(elapsed, delta);
    }
  }

  // Counts frames over 1.5 s windows. Below 45 fps (75% of 60 Hz, so 120 Hz
  // screens that run at 60 still pass) the device drops a motion tier.
  void _probe(Duration elapsed, Duration delta) {
    if (_probeFrames == 0 || delta > const Duration(milliseconds: 250)) {
      _probeStart = elapsed; // first frame, or back from a pause
      _probeFrames = 1;
      return;
    }
    _probeFrames++;
    final seconds = (elapsed - _probeStart).inMicroseconds / 1e6;
    if (seconds < 1.5) return;
    final fps = (_probeFrames - 1) / seconds;
    _probeFrames = 0;
    if (fps >= 45) return;
    _motionTier++;
    if (_motionTier >= 2) _ticker.stop(); // keep the current frame
  }

  // Called before a build (from didChangeDependencies and didUpdateWidget),
  // so a shape that is already known is there for that build.
  void _resolveImage() {
    final known = _textures.remove(widget.image);
    if (known != null) {
      _textures[widget.image] = known; // most recent last
      _job++; // an image still on its way is no longer wanted
      _stream?.removeListener(_listener);
      _stream = null;
      _texture?.dispose();
      _texture = known.clone();
      _probeFrames = 0;
      return;
    }
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    final job = ++_job;
    final provider = widget.image;
    final processed = info.image.clone();
    info.dispose();
    // Another instance may have stored the same shape meanwhile.
    _textures.remove(provider)?.dispose();
    _textures[provider] = processed;
    if (_textures.length > _cacheSize) {
      _textures.remove(_textures.keys.first)!.dispose();
    }
    if (!mounted || job != _job) return;
    setState(() {
      _texture?.dispose();
      _texture = processed.clone();
      _arrivedLate = true;
      _probeFrames = 0; // measure from the first frame that runs the shader
    });
    _syncTicker();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader, texture = _texture;
    final pixelRatio =
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        View.of(context).devicePixelRatio;
    final paint = shader == null || texture == null
        ? widget.placeholder
        // The first time, the shape arrives a moment after the screen (the
        // shader and the image load first), so it fades in: it never pops
        // into a page that is already showing.
        : TweenAnimationBuilder<double>(
            tween: Tween(begin: _arrivedLate && widget.fadeIn ? 0 : 1, end: 1),
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : VaultMotion.base,
            curve: VaultMotion.easeOut,
            builder: (context, shown, child) =>
                Opacity(opacity: shown, child: child),
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _LiquidMetalPainter(
                  widget,
                  shader,
                  texture,
                  pixelRatio,
                  _time,
                ),
              ),
            ),
          );
    // Fills the parent; falls back to 16:9 where a side is unbounded (Column, ListView).
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox.fromSize(
        size: constraints.hasBoundedWidth && constraints.hasBoundedHeight
            ? constraints.biggest
            : constraints.constrainSizeAndAttemptToPreserveAspectRatio(
                const Size(1280, 720),
              ),
        child: paint,
      ),
    );
  }
}

class _LiquidMetalPainter extends CustomPainter {
  _LiquidMetalPainter(
    this.widget,
    this.shader,
    this.texture,
    this.pixelRatio,
    this.time,
  ) : super(repaint: time);

  final LiquidMetal widget;
  final ui.FragmentShader shader;
  final ui.Image texture;
  final double pixelRatio;
  final ValueListenable<double> time;

  @override
  void paint(Canvas canvas, Size size) {
    // No room, nothing to draw (and nothing to divide by).
    if (size.isEmpty) return;
    final fit = widget.fit == BoxFit.cover ? math.max : math.min;
    final aspect = texture.width / texture.height;
    final boxWidth =
        fit(size.width / aspect, size.height) * aspect * widget.scale;
    final boxHeight = boxWidth / aspect;
    // Paper processes SVGs at 4096 px and blurs the edge by texels, so the
    // blur radius is normalized to that size whatever the texture size.
    final longSide = math.max(texture.width, texture.height) / 4096;

    var i = 0;
    void float(double value) => shader.setFloat(i++, value);
    void color(Color c) => [c.r, c.g, c.b, c.a].forEach(float);

    float(size.width);
    float(size.height);
    float(boxWidth);
    float(boxHeight);
    float(longSide / texture.width);
    float(longSide / texture.height);
    float(1 / pixelRatio / boxWidth);
    float(1 / pixelRatio / boxHeight);
    float(
      size.shortestSide * math.max(pixelRatio, 2),
    ); // Paper renders at 2x at least
    float(time.value);
    color(widget.colorBack);
    color(widget.colorTint);
    float(widget.softness);
    float(widget.repetition);
    float(widget.shiftRed);
    float(widget.shiftBlue);
    float(widget.distortion);
    float(widget.contour);
    float(widget.angle);
    shader.setImageSampler(0, texture, filterQuality: FilterQuality.medium);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_LiquidMetalPainter old) =>
      old.widget != widget ||
      old.shader != shader ||
      old.texture != texture ||
      old.pixelRatio != pixelRatio;
}
