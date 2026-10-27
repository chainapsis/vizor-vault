import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';

/// A one-shot reveal of public Home after confirmed native vault persistence.
/// The caller replaces private routes directly; this widget keeps no old page.
class VaultEntryTransition extends StatefulWidget {
  const VaultEntryTransition({
    required this.completionSerial,
    required this.child,
    super.key,
  });

  final int completionSerial;
  final Widget child;

  @override
  State<VaultEntryTransition> createState() => _VaultEntryTransitionState();
}

class _VaultEntryTransitionState extends State<VaultEntryTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: HazeMotion.paperReveal,
    value: 1,
  )..addStatusListener(_onStatus);
  final _homeScope = FocusScopeNode(debugLabel: 'Haze Home');
  bool _configured = false;
  bool _revealing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_configured) {
      _configured = true;
      _start();
    } else if (HazeMotion.reduced(context) && _revealing) {
      _finish();
    }
  }

  @override
  void didUpdateWidget(covariant VaultEntryTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.completionSerial != widget.completionSerial) _start();
  }

  void _start() {
    if (widget.completionSerial == 0 || HazeMotion.reduced(context)) {
      _animation.stop();
      _animation.value = 1;
      _revealing = false;
      return;
    }
    _revealing = true;
    _animation.forward(from: 0);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _revealing) _finish();
  }

  void _finish() {
    if (!_revealing) return;
    _animation.stop();
    setState(() => _revealing = false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _finish();
  }

  @override
  void didChangeAccessibilityFeatures() {
    final features =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    if (features.reduceMotion ||
        features.disableAnimations ||
        features.accessibleNavigation) {
      _finish();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation
      ..removeStatusListener(_onStatus)
      ..dispose();
    _homeScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      FocusScope(
        node: _homeScope,
        canRequestFocus: !_revealing,
        child: ExcludeSemantics(
          excluding: _revealing,
          child: IgnorePointer(ignoring: _revealing, child: widget.child),
        ),
      ),
      if (_revealing)
        Positioned.fill(
          child: Semantics(
            key: const ValueKey('vault-entry-reveal'),
            liveRegion: true,
            label: ScreenCopy.walletReady,
            child: AnimatedBuilder(
              animation: _animation,
              builder: (context, _) => Stack(
                fit: StackFit.expand,
                children: [
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _PaperRevealPainter(
                        progress: _animation.value,
                        paper: Theme.of(context).scaffoldBackgroundColor,
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: Opacity(
                      opacity: (1 - _animation.value * 3).clamp(0, 1),
                      child: const Center(child: HazeRoninMark(size: 64)),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: SafeArea(
                      minimum: const EdgeInsets.all(16),
                      child: VaultIdentifiedSemantics(
                        identifier: VaultSemanticIds.actionContinue,
                        child: TextButton(
                          onPressed: _finish,
                          style: TextButton.styleFrom(
                            backgroundColor: Theme.of(context)
                                .scaffoldBackgroundColor
                                .withValues(alpha: .95),
                            side: BorderSide(
                              color: Theme.of(context).colorScheme.outline,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                HazeRadii.control,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          child: const Text(ScreenCopy.continueAction),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );
}

class _PaperRevealPainter extends CustomPainter {
  const _PaperRevealPainter({required this.progress, required this.paper});
  final double progress;
  final Color paper;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final lastFade = ((1 - progress) / .15).clamp(0.0, 1.0);
    canvas.saveLayer(bounds, Paint());
    canvas.drawRect(bounds, Paint()..color = paper.withValues(alpha: lastFade));
    final diagonal = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    const origins = [Offset(.28, .30), Offset(.74, .67), Offset(.15, .94)];
    for (var patch = 0; patch < origins.length; patch++) {
      final phase = ((progress - patch * .10) / (1 - patch * .10)).clamp(
        0.0,
        1.0,
      );
      if (phase == 0) continue;
      final origin = Offset(
        size.width * origins[patch].dx,
        size.height * origins[patch].dy,
      );
      final radius = diagonal * .74 * Curves.easeInOutCubic.transform(phase);
      canvas.drawCircle(
        origin,
        radius,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..shader = ui.Gradient.radial(
            origin,
            radius,
            const [Colors.white, Colors.white, Colors.transparent],
            const [0, .76, 1],
          ),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PaperRevealPainter old) =>
      old.progress != progress || old.paper != paper;
}
