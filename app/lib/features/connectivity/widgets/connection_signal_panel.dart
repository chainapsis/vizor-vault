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
import '../../../core/l10n/vault_l10n.dart';

part 'connection_ripple_painter.dart';
part 'current_connection_signal_panel.dart';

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
                semanticLabel: l10n.close,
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
