// Adapted from Nikita’s Vault UI: lib/core/widgets/step_progress.dart.
// Source SHA-256: ec3e77211719a2ec99cf6f573ae7c00646b2e5fae7477826b4c739d412bb491a.
import 'package:flutter/widgets.dart';

import '../motion/reveal.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';

/// Where the person is in a multi-step flow: one segment per step, with the
/// current segment filling as they move through it.
@immutable
class StepPosition {
  const StepPosition({
    required this.index,
    required this.count,
    this.fraction = 1,
    this.label,
  });

  final int index;
  final int count;

  /// How far through the current step, 0–1.
  final double fraction;
  final String? label;

  double get value => index + fraction.clamp(0.0, 1.0);
}

/// The shared progress positions for vault creation and restoration.
enum SetupStage {
  prepare('Prepare'),
  lock('Lock'),
  backup('Back up');

  const SetupStage(this.label);
  final String label;

  StepPosition at(double fraction) => StepPosition(
    index: index,
    count: SetupStage.values.length,
    fraction: fraction,
    label: label,
  );
}

/// Positions within the Lock segment, synchronized to the native displays.
abstract final class SetupLockProgress {
  static const double unlockMethod = 0.25;
  static const double setPin = 0.5;
  static const double confirmPin = 0.75;
  static const double setPassword = 0.6;
  static const double biometrics = 1.0;
}

/// Carries the last rendered progress across pages within one setup.
class SetupProgressScope extends StatefulWidget {
  const SetupProgressScope({
    super.key,
    required this.listenable,
    required this.shouldReset,
    required this.builder,
  });

  final Listenable listenable;
  final bool Function() shouldReset;
  final WidgetBuilder builder;

  @override
  State<SetupProgressScope> createState() => _SetupProgressScopeState();
}

class _SetupProgressScopeState extends State<SetupProgressScope> {
  double progress = 0;

  @override
  Widget build(BuildContext context) => _SetupProgressHistory(
    owner: this,
    child: ListenableBuilder(
      listenable: widget.listenable,
      builder: (context, _) {
        if (widget.shouldReset()) progress = 0;
        return widget.builder(context);
      },
    ),
  );
}

class _SetupProgressHistory extends InheritedWidget {
  const _SetupProgressHistory({required this.owner, required super.child});

  final _SetupProgressScopeState owner;

  @override
  bool updateShouldNotify(_SetupProgressHistory oldWidget) =>
      owner != oldWidget.owner;
}

class StepProgress extends StatefulWidget {
  const StepProgress({super.key, required this.position, this.width = 148});

  final StepPosition position;
  final double width;

  @override
  State<StepProgress> createState() => _StepProgressState();
}

class _StepProgressState extends State<StepProgress> {
  double? _from;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final target = widget.position.value;
    final count = widget.position.count;
    // A frozen preview shows its own step and cannot advance the live flow.
    final history = TickerMode.valuesOf(context).enabled
        ? context.getInheritedWidgetOfExactType<_SetupProgressHistory>()?.owner
        : null;
    final from = _from ??= VaultRevealScope.enabledOf(context)
        ? history?.progress ?? 0
        : target;
    return Semantics(
      container: true,
      label:
          'Step ${widget.position.index + 1} of $count'
          '${widget.position.label == null ? '' : ': ${widget.position.label}'}',
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: from, end: target),
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.stepProgress,
        curve: VaultMotion.easeOut,
        builder: (context, value, _) {
          if (history != null) history.progress = value;
          return SizedBox(
            width: widget.width,
            height: 4,
            child: Row(
              children: [
                for (var i = 0; i < count; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: c.hairline),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: (value - i).clamp(0.0, 1.0),
                            child: ColoredBox(color: c.ink),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
