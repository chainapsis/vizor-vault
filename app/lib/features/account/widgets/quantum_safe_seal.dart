import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/pressable.dart';

part 'quantum_safe_seal_painter.dart';
part 'quantum_safe_seal_scatter.dart';

/// Covers the Quantum-Safe address plate until its display is adopted.
///
/// The hexagon stays still while light leaks from behind it. When [opening]
/// turns true the hexagon turns a sixth of a revolution, then the plate
/// breaks into small squares that drift outward, uncovering the address
/// underneath. It reports [onOpened] once, when nothing of it is left.
/// The seal never draws or holds address data.
class QuantumSafeSeal extends StatefulWidget {
  const QuantumSafeSeal({
    super.key,
    required this.label,
    required this.opening,
    required this.onOpened,
    this.semanticLabel,
    this.onPressed,
    this.identifier,
  });

  final String label;
  final String? semanticLabel;
  final bool opening;
  final VoidCallback onOpened;
  final VoidCallback? onPressed;
  final String? identifier;

  static const shaderAsset = 'shaders/quantum_safe_seal.frag';
  static const openDuration = Duration(milliseconds: 1600);

  /// Holds the light still and opens at once, so tests can settle.
  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<QuantumSafeSeal> createState() => _QuantumSafeSealState();
}

class _QuantumSafeSealState extends State<QuantumSafeSeal>
    with TickerProviderStateMixin {
  static ui.FragmentProgram? _program;

  late final Ticker _clock = createTicker(_tick);
  late final ValueNotifier<double> _time = ValueNotifier(0);
  late final AnimationController _open = AnimationController(
    vsync: this,
    duration: QuantumSafeSeal.openDuration,
  )..addStatusListener(_onOpenStatus);
  ui.FragmentShader? _shader;
  bool _reported = false;
  bool _fading = false;

  bool get _still =>
      QuantumSafeSeal.debugDisableMotion || VaultMotion.reduced(context);

  @override
  void initState() {
    super.initState();
    final program = _program;
    if (program != null) {
      _shader = program.fragmentShader();
    } else {
      ui.FragmentProgram.fromAsset(QuantumSafeSeal.shaderAsset).then((loaded) {
        _program = loaded;
        if (!mounted) return;
        setState(() => _shader = loaded.fragmentShader());
        _sync();
      }, onError: (Object _, StackTrace _) {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(QuantumSafeSeal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.opening && oldWidget.opening) {
      _open.reset();
      _reported = false;
      _fading = false;
    }
    _sync();
  }

  @override
  void dispose() {
    _clock.dispose();
    _open.dispose();
    _time.dispose();
    _shader?.dispose();
    super.dispose();
  }

  void _sync() {
    final still = _still;
    final run = !still && _shader != null;
    if (run && !_clock.isActive) {
      _clock.start();
    } else if (!run && _clock.isActive) {
      _clock.stop();
    }
    if (still) _time.value = 0;
    if (widget.opening && !_open.isAnimating && !_reported && !_fading) {
      if (QuantumSafeSeal.debugDisableMotion) {
        _fading = true;
        SchedulerBinding.instance.addPostFrameCallback((_) => _report());
      } else if (still) {
        // Reduce Motion: a short fade instead of the turn and the scatter.
        _fading = true;
      } else {
        _open.forward(from: 0);
      }
    }
  }

  void _tick(Duration elapsed) =>
      _time.value = elapsed.inMicroseconds / Duration.microsecondsPerSecond;

  void _onOpenStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _report();
  }

  void _report() {
    if (_reported || !mounted || !widget.opening) return;
    _reported = true;
    widget.onOpened();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    final colors = context.colors;
    final light = !colors.isDark;
    final plate = shader == null
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: light ? colors.surface : const Color(0xFF0F0F11),
              borderRadius: const BorderRadius.all(Radius.circular(24)),
            ),
          )
        : CustomPaint(
            painter: _SealPainter(shader, _time, _open, light: light),
            child: const SizedBox.expand(),
          );
    final idle = !widget.opening;
    final seal = Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        plate,
        AnimatedOpacity(
          opacity: idle ? 1 : 0,
          duration: _still ? Duration.zero : VaultMotion.feedback,
          // The label wraps inside the hexagon rather than shrinking.
          child: LayoutBuilder(
            builder: (context, box) => Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * .6),
                child: _SealLabel(widget.label),
              ),
            ),
          ),
        ),
      ],
    );
    final faded = AnimatedOpacity(
      opacity: _fading ? 0 : 1,
      duration: const Duration(milliseconds: 100),
      onEnd: _fading ? _report : null,
      child: seal,
    );
    return ExcludeSemantics(
      excluding: !idle,
      child: Pressable(
        identifier: widget.identifier,
        semanticLabel: widget.semanticLabel ?? widget.label,
        scale: 1,
        onPressed: idle ? widget.onPressed : null,
        child: faded,
      ),
    );
  }
}

class _SealLabel extends StatelessWidget {
  const _SealLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: context.type.callout.copyWith(
        color: context.colors.isDark
            ? const Color(0xFFD6D4E0)
            : context.colors.ink,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
