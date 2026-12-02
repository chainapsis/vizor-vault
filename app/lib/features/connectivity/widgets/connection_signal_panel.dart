// Art and ripple geometry adapted from the designer prototype's network_signal.dart.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

enum ConnectionSignal { active, observedOff, manual }

/// Decoration follows the caller's observed facts. Unknown is never painted as offline.
class ConnectionSignalPanel extends StatefulWidget {
  const ConnectionSignalPanel({
    super.key,
    required this.signal,
    this.height = 164,
    this.currentUi = false,
    this.onClose,
    this.surface,
  });
  final ConnectionSignal signal;
  final double height;
  final bool currentUi;
  final VoidCallback? onClose;
  final Color? surface;

  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<ConnectionSignalPanel> createState() => _ConnectionSignalPanelState();
}

class _ConnectionSignalPanelState extends State<ConnectionSignalPanel>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 4800),
  );
  late final _presence = AnimationController(
    vsync: this,
    duration: VaultMotion.base * 2,
    value: widget.signal == ConnectionSignal.active ? 1 : 0,
  );
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _visible => _foreground && TickerMode.valuesOf(context).enabled;
  bool get _still =>
      ConnectionSignalPanel.debugDisableMotion || VaultMotion.reduced(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant ConnectionSignalPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
    if (mounted) setState(() {});
  }

  void _sync() {
    if (widget.currentUi || !_visible) {
      _wave.stop();
      _presence.stop();
      return;
    }
    final online = widget.signal == ConnectionSignal.active;
    if (_still) {
      _wave.stop();
      _presence.value = online ? 1 : 0;
      return;
    }
    if (online) {
      _presence.forward();
      if (!_wave.isAnimating) _wave.repeat();
    } else {
      _presence.reverse().whenCompleteOrCancel(() {
        if (mounted && widget.signal != ConnectionSignal.active) _wave.stop();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wave.dispose();
    _presence.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.currentUi) {
      return _CurrentConnectionSignalPanel(
        signal: widget.signal,
        height: widget.height,
      );
    }
    final c = context.colors;
    final online = widget.signal == ConnectionSignal.active;
    final offline = widget.signal == ConnectionSignal.observedOff;
    final base = online
        ? (widget.surface ?? c.surface)
        : offline
        ? VaultColors.light.ok
        : c.surfaceSunken;
    final ink = online
        ? c.onWarn
        : offline
        ? Colors.white
        : c.inkSecondary;
    final chrome = offline ? Colors.white : c.ink;
    final close = widget.onClose;
    final content = SizedBox(
      key: const ValueKey('connection-signal-panel'),
      width: double.infinity,
      height: widget.height,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: base),
              duration: _still || !_visible
                  ? Duration.zero
                  : VaultMotion.entrance,
              curve: VaultMotion.easeOut,
              builder: (context, color, child) =>
                  ColoredBox(color: color ?? base, child: child),
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _RipplePainter(
                    wave: _wave,
                    presence: _presence,
                    still: _still,
                    amber: c.warn,
                  ),
                ),
              ),
            ),
          ),
          if (offline)
            Positioned.fill(
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: _presence,
                  builder: (context, field) => Opacity(
                    opacity: ((.5 - _presence.value) * 2).clamp(0, 1),
                    child: field,
                  ),
                  child: TickerMode(
                    enabled: _visible,
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      minHeight: widget.height * 1.6,
                      maxHeight: widget.height * 1.6,
                      child: AsciiField(
                        color: Colors.white.withValues(alpha: .37),
                        cell: 17,
                        threshold: .33,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ExcludeSemantics(
            child: Swap(
              scale: .8,
              child: Icon(
                online
                    ? VaultIcons.wifiAlert
                    : offline
                    ? VaultIcons.wifiOff
                    : VaultIcons.info,
                key: ValueKey(widget.signal),
                color: ink,
                size: 64,
              ),
            ),
          ),
          if (close != null) ...[
            Positioned(
              top: 8,
              child: Container(
                width: 36,
                height: 5,
                decoration: ShapeDecoration(
                  color: chrome.withValues(alpha: offline ? .35 : .2),
                  shape: const StadiumBorder(),
                ),
              ),
            ),
            PositionedDirectional(
              top: 6,
              start: 6,
              child: Pressable(
                identifier: VaultSemanticIds.actionClose,
                semanticLabel: 'Close',
                scale: .92,
                onPressed: close,
                builder: (context, pressed) => SizedBox.square(
                  dimension: 48,
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: offline
                            ? Colors.white.withValues(alpha: pressed ? .5 : .32)
                            : pressed
                            ? c.surfacePressed
                            : c.surfaceSunken,
                      ),
                      child: Icon(VaultIcons.close, size: 20, color: chrome),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return close == null
        ? ClipRSuperellipse(
            borderRadius: BorderRadius.circular(VaultRadius.card),
            child: content,
          )
        : content;
  }
}

class _RipplePainter extends CustomPainter {
  _RipplePainter({
    required this.wave,
    required this.presence,
    required this.still,
    required this.amber,
  }) : super(repaint: Listenable.merge([wave, presence]));

  final Animation<double> wave;
  final Animation<double> presence;

  /// Reduced motion: the ripples are drawn, but hold their place.
  final bool still;

  /// The warning's own amber: the disc, and the ripples at their strongest.
  final Color amber;

  static const int _count = 4;

  /// The disc's radius, which is where each ripple sets out from.
  static const double _start = 42;

  /// How strong a ripple is as it leaves the disc.
  static const double _strength = 0.34;

  /// How far above the panel's lower edge the ripples start to fade, so
  /// they are never cut off by it: on a sheet the panel's edge is nothing
  /// but where the words begin.
  static const double _foot = 40;

  @override
  void paint(Canvas canvas, Size size) {
    // The ripples run past the panel's edges; nothing is drawn beyond them.
    canvas.clipRect(Offset.zero & size);
    final centre = size.center(Offset.zero);

    // Offline: a little light at the centre of the green.
    final glow = (1 - presence.value).clamp(0.0, 1.0);
    if (glow > 0) {
      final reach = size.longestSide * 0.62;
      canvas.drawCircle(
        centre,
        reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              Colors.white.withValues(alpha: 0.2 * glow),
              Colors.white.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: centre, radius: reach)),
      );
    }

    // The ripples and the disc have the upper half of the way between
    // offline and online.
    final shown = ((presence.value - 0.5) * 2).clamp(0.0, 1.0);
    if (shown <= 0) return;
    // Far enough to pass every corner, and faded out before it gets there.
    final end =
        math.sqrt(size.width * size.width + size.height * size.height) / 2;
    final time = still ? 0.12 : wave.value;
    final paint = Paint();
    final panel = Offset.zero & size;
    canvas.saveLayer(panel, Paint());
    for (var i = 0; i < _count; i++) {
      final life = (time + i / _count) % 1.0;
      // Arrives over its first moments, so a new ripple never pops in.
      final arrive = (life / 0.08).clamp(0.0, 1.0);
      final fade = math.pow(1 - life, 1.6).toDouble();
      paint.color = amber.withValues(alpha: _strength * arrive * fade * shown);
      canvas.drawCircle(centre, _start + (end - _start) * life, paint);
    }
    // The middle one, which stays: the amber at full strength.
    canvas.drawCircle(
      centre,
      _start,
      Paint()..color = amber.withValues(alpha: shown),
    );
    canvas.drawRect(
      panel,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.white, Colors.white, Colors.transparent],
          stops: [0, (1 - _foot / size.height).clamp(0.0, 1.0), 1],
        ).createShader(panel),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.wave != wave ||
      old.presence != presence ||
      old.still != still ||
      old.amber != amber;
}

class _CurrentConnectionSignalPanel extends StatelessWidget {
  const _CurrentConnectionSignalPanel({
    required this.signal,
    this.height = 164,
  });

  final ConnectionSignal signal;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (surface, ink, icon) = switch (signal) {
      ConnectionSignal.active => (
        colors.surface,
        colors.onWarn,
        VaultIcons.wifiAlert,
      ),
      ConnectionSignal.observedOff => (
        VaultColors.light.ok,
        Colors.white,
        VaultIcons.wifiOff,
      ),
      ConnectionSignal.manual => (
        colors.surfaceSunken,
        colors.inkSecondary,
        VaultIcons.info,
      ),
    };
    return ExcludeSemantics(
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(VaultRadius.card),
        child: AnimatedContainer(
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.entrance,
          height: height,
          width: double.infinity,
          color: surface,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (signal == ConnectionSignal.observedOff)
                Positioned.fill(
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: height * 1.6,
                    maxHeight: height * 1.6,
                    child: AsciiField(
                      color: Colors.white.withValues(alpha: .37),
                      cell: 17,
                      threshold: .33,
                    ),
                  ),
                ),
              if (signal == ConnectionSignal.active)
                for (final (diameter, alpha) in [
                  (height * 1.34, .08),
                  (height * 1.0, .13),
                  (height * .73, .21),
                  (height * .50, .85),
                ])
                  Container(
                    width: diameter,
                    height: diameter,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: colors.warn.withValues(alpha: alpha),
                    ),
                  ),
              Icon(icon, color: ink, size: height < 150 ? 36 : 56),
            ],
          ),
        ),
      ),
    );
  }
}
