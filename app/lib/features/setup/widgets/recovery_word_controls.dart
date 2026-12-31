import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../model/recovery_dictionary.dart';
import '../state/recovery_input_draft.dart';

/// Reads the live owner only during paint; no word String or outgoing Text
/// widget remains when submission synchronously retires that owner.
class RecoveryCompletedWordCard extends StatelessWidget {
  const RecoveryCompletedWordCard({
    super.key,
    required this.draft,
    this.error = false,
  });
  final bool error;
  final RecoveryInputDraft draft;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      key: const ValueKey('vault.recovery.input.completedCard'),
      height: 68,
      padding: const EdgeInsets.fromLTRB(20, 8, 18, 8),
      decoration: ShapeDecoration(
        color: context.colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              '24',
              style: context.type.headline.copyWith(
                fontSize: 18,
                height: 22 / 18,
                fontWeight: FontWeight.w700,
                color: context.colors.inkTertiary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: CustomPaint(
              size: const Size(double.infinity, 28),
              painter: _CompletedWordPainter(
                draft,
                context.type.word.copyWith(
                  fontSize: 22,
                  height: 28 / 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -.3,
                  color: context.colors.ink,
                ),
                MediaQuery.textScalerOf(context),
              ),
            ),
          ),
          Icon(
            error ? VaultIcons.alert : VaultIcons.check,
            size: 26,
            color: error ? context.colors.warnInk : context.colors.ok,
          ),
        ],
      ),
    ),
  );
}

class _CompletedWordPainter extends CustomPainter {
  _CompletedWordPainter(this.draft, this.style, this.scaler)
    : super(repaint: draft);
  final RecoveryInputDraft draft;
  final TextStyle style;
  final TextScaler scaler;

  @override
  void paint(Canvas canvas, Size size) {
    if (draft.retired || !draft.complete) return;
    final painter = TextPainter(
      text: TextSpan(text: draft.wordAt(23), style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout(maxWidth: size.width);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    painter.paint(canvas, Offset(0, (size.height - painter.height) / 2));
    canvas.restore();
    painter.dispose();
  }

  @override
  bool shouldRepaint(_CompletedWordPainter oldDelegate) =>
      draft != oldDelegate.draft ||
      style != oldDelegate.style ||
      scaler != oldDelegate.scaler;
}

/// Both restore and check use the same suggestions and previous-word control.
class RecoveryWordDock extends StatelessWidget {
  const RecoveryWordDock({
    super.key,
    required this.draft,
    required this.focus,
    required this.live,
    required this.complete,
    required this.enabled,
    required this.count,
    required this.dockedSuggestions,
    required this.syncKeyboard,
    required this.onSuggestion,
    required this.action,
  });
  final RecoveryInputDraft draft;
  final FocusNode focus;
  final bool live;
  final bool complete;
  final bool enabled;
  final int count;
  final bool dockedSuggestions;
  final VoidCallback? syncKeyboard;
  final void Function(int, int) onSuggestion;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final reduced = VaultMotion.reduced(context);
    return SizedBox(
      height: 54,
      child: ListenableBuilder(
        listenable: live && !complete ? draft.prefix : draft,
        builder: (context, actions) {
          if (syncKeyboard != null) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => syncKeyboard!(),
            );
          }
          if (dockedSuggestions || !enabled || complete) return actions!;
          final suggestions = draft.suggestions;
          if (suggestions.isEmpty) return actions!;
          return ShaderMask(
            key: const ValueKey('vault.recovery.input.suggestionViewport'),
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) {
              final edge = (24 / rect.width).clamp(0.0, .5);
              return LinearGradient(
                colors: const [
                  Color(0x00ffffff),
                  Color(0xffffffff),
                  Color(0xffffffff),
                  Color(0x00ffffff),
                ],
                stops: [0, edge, 1 - edge, 1],
              ).createShader(rect);
            },
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  for (final (slot, index) in suggestions.indexed) ...[
                    if (slot > 0) const SizedBox(width: 8),
                    Semantics(
                      identifier: 'vault.recovery.input.suggestion.$slot',
                      label: 'Word suggestion ${slot + 1}',
                      button: true,
                      enabled: true,
                      onTap: () => onSuggestion(slot, index),
                      excludeSemantics: true,
                      child: Pressable(
                        onPressed: () => onSuggestion(slot, index),
                        builder: (context, pressed) => Container(
                          height: 44,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          decoration: ShapeDecoration(
                            color: suggestions.length == 1
                                ? pressed
                                      ? context.colors.primaryPressed
                                      : context.colors.primary
                                : pressed
                                ? context.colors.surfacePressed
                                : context.colors.surface,
                            shape: const StadiumBorder(),
                            shadows: VaultShadows.raised(context.colors),
                          ),
                          child: Text(
                            recoveryDictionary[index],
                            style: context.type.word.copyWith(
                              color: suggestions.length == 1
                                  ? pressed
                                        ? context.colors.onPrimaryPressed
                                        : context.colors.onPrimary
                                  : context.colors.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            children: [
              AnimatedContainer(
                duration: reduced ? Duration.zero : VaultMotion.base,
                curve: VaultMotion.easeOut,
                width: live && count > 0 ? 62 : 0,
                height: 54,
                clipBehavior: Clip.hardEdge,
                decoration: const BoxDecoration(),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 54,
                  maxWidth: 54,
                  child: AnimatedScale(
                    scale: live && count > 0 ? 1 : .9,
                    duration: reduced ? Duration.zero : VaultMotion.base,
                    child: AnimatedOpacity(
                      opacity: live && count > 0 ? 1 : 0,
                      duration: reduced ? Duration.zero : VaultMotion.quick,
                      child: Pressable(
                        identifier: 'vault.recovery.input.previous',
                        semanticLabel: 'Previous word',
                        onPressed: enabled && count > 0
                            ? () {
                                draft.previous();
                                focus.requestFocus();
                              }
                            : null,
                        builder: (context, pressed) => Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            color: pressed
                                ? context.colors.surfacePressed
                                : context.colors.surfaceSunken,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            VaultIcons.backAndroid,
                            size: 24,
                            color: context.colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(child: action),
            ],
          ),
        ),
      ),
    );
  }
}
