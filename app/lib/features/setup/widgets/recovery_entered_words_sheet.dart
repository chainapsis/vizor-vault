import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/pressable.dart';
import '../state/recovery_input_draft.dart';
import '../../../core/l10n/vault_l10n.dart';

class RecoveryEnteredWordsSheet extends StatefulWidget {
  const RecoveryEnteredWordsSheet({
    super.key,
    required this.draft,
    required this.onEdit,
    required this.onClose,
  });
  final RecoveryInputDraft draft;
  final ValueChanged<int> onEdit;
  final VoidCallback? onClose;

  @override
  State<RecoveryEnteredWordsSheet> createState() =>
      _RecoveryEnteredWordsSheetState();
}

class _RecoveryEnteredWordsSheetState extends State<RecoveryEnteredWordsSheet> {
  final _sheet = DraggableScrollableController();

  @override
  void dispose() {
    _sheet.dispose();
    super.dispose();
  }

  void _drag(DragUpdateDetails details) {
    if (!_sheet.isAttached) return;
    _sheet.jumpTo(
      (_sheet.size - _sheet.pixelsToSize(details.delta.dy)).clamp(.25, .92),
    );
  }

  void _settle(DragEndDetails details) {
    if (!_sheet.isAttached) return;
    final size = _sheet.size;
    final velocity = details.primaryVelocity ?? 0;
    final double? target = velocity < -700
        ? .92
        : velocity > 700
        ? (size > .52 ? .5 : null)
        : size < .375
        ? null
        : size < .71
        ? .5
        : .92;
    if (target == null) {
      widget.onClose?.call();
    } else {
      _sheet.animateTo(
        target,
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.base,
        curve: VaultMotion.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
    controller: _sheet,
    expand: false,
    initialChildSize: .5,
    minChildSize: .25,
    maxChildSize: .92,
    snap: true,
    snapSizes: const [.5],
    builder: (context, scroll) => SafeArea(
      top: false,
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: _drag,
            onVerticalDragEnd: _settle,
            child: Column(
              children: [
                Pressable(
                  identifier: 'vault.recovery.input.closeEntered',
                  semanticLabel: l10n.closeEnteredWords,
                  onPressed: widget.onClose,
                  child: SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: context.colors.inkTertiary,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
                BalancedText(
                  l10n.enteredWords,
                  textAlign: TextAlign.center,
                  style: context.type.title2.copyWith(
                    color: context.colors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                BalancedText(
                  l10n.wordsEntered(widget.draft.count),
                  textAlign: TextAlign.center,
                  style: context.type.callout.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          Expanded(
            child: EdgeFade(
              child: SingleChildScrollView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final twoColumns =
                        bounds.maxWidth >=
                        280 * MediaQuery.textScalerOf(context).scale(1);
                    return Column(
                      children: [
                        for (var row = 0; row < (twoColumns ? 12 : 24); row++)
                          Row(
                            children: [
                              Expanded(child: _cell(context, row)),
                              if (twoColumns) ...[
                                const SizedBox(width: 20),
                                Expanded(child: _cell(context, row + 12)),
                              ],
                            ],
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _cell(BuildContext context, int position) {
    final word = widget.draft.wordAt(position);
    final current =
        position == (widget.draft.complete ? 23 : widget.draft.count);
    return Pressable(
      scale: .98,
      identifier: 'vault.recovery.input.entered.$position',
      semanticLabel: l10n.recoveryWordNumber(position + 1),
      onPressed: word != null ? () => widget.onEdit(position) : null,
      builder: (context, pressed) => SizedBox(
        height: 48,
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child: Text(
                '${position + 1}',
                style: context.type.headline.copyWith(
                  fontSize: 18,
                  height: 22 / 18,
                  fontWeight: FontWeight.w700,
                  color: current
                      ? context.colors.accentInk
                      : context.colors.inkTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Container(
                height: 48,
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: current
                          ? context.colors.accent
                          : pressed
                          ? context.colors.inkTertiary
                          : context.colors.surfacePressed,
                      width: current ? 2 : 1,
                    ),
                  ),
                ),
                child: Text(
                  word ?? '',
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: context.type.word.copyWith(
                    fontSize: 22,
                    height: 28 / 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.3,
                    color: context.colors.ink,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
