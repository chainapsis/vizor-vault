// Adapted from Nikita’s Vault UI: lib/core/widgets/note.dart.
// Source SHA-256: e9dff20ea4e3cf5e0c66ab657381252f1187700e0bf208a39a8e39bf111ab81c.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import 'badge_note.dart';
import 'balanced_text.dart';
import 'warn_mark.dart';
import 'vault_icon.dart';

enum NoteTone { info, ok, warn, danger }

/// One short line of guidance, a warning, or a confirmation.
///
/// A warning is drawn as a [BadgeNote]: a dashed outline with the symbol on
/// its top edge, not a filled box.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.tone = NoteTone.info, this.icon})
    : _filledWarning = false;

  /// Recovery and public-recipient warnings use the filled treatment.
  const Note.caution(this.text, {super.key})
    : tone = NoteTone.warn,
      icon = null,
      _filledWarning = true;

  final bool _filledWarning;

  final String text;
  final NoteTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (tone == NoteTone.warn && !_filledWarning) {
      return Semantics(
        liveRegion: true,
        child: BadgeNote(mark: const WarnMark(size: 24), text: text),
      );
    }
    final (Color bg, Color fg, IconData glyph) = switch (tone) {
      NoteTone.info => (c.surfaceSunken, c.inkSecondary, VaultIcons.info),
      NoteTone.ok => (c.okSoft, c.ok, VaultIcons.okLine),
      NoteTone.warn => (c.warnSoft, c.warnInk, VaultIcons.warnLine),
      NoteTone.danger => (c.dangerSoft, c.danger, VaultIcons.warnLine),
    };
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_filledWarning)
          VaultIcon(VaultGlyph.warning, size: 20, color: fg)
        else
          Icon(icon ?? glyph, size: 20, color: fg),
        SizedBox(width: _filledWarning ? 12 : 10),
        Expanded(
          child: _filledWarning
              ? Text(
                  text,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: fg,
                    fontSize: 16,
                    height: 21 / 16,
                    fontWeight: FontWeight.w500,
                  ),
                )
              : BalancedText(
                  text,
                  style: context.type.callout.copyWith(color: c.ink),
                ),
        ),
      ],
    );
    return Semantics(
      container: _filledWarning,
      liveRegion: !_filledWarning && tone != NoteTone.info,
      child: DecoratedBox(
        key: _filledWarning ? const ValueKey('vault-caution-card') : null,
        decoration: _filledWarning
            ? BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16))
            : ShapeDecoration(
                color: bg,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
        child: Padding(
          padding: _filledWarning
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
              : const EdgeInsets.fromLTRB(14, 13, 16, 13),
          child: content,
        ),
      ),
    );
  }
}
