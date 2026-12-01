// Adapted from Nikita’s Vault UI: lib/core/widgets/note.dart.
// Source SHA-256: e9dff20ea4e3cf5e0c66ab657381252f1187700e0bf208a39a8e39bf111ab81c.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import 'badge_note.dart';

enum NoteTone { info, ok, warn, danger }

/// One short line of guidance, a warning, or a confirmation.
///
/// A warning is drawn as a [BadgeNote]: a dashed outline with the symbol on
/// its top edge, not a filled box.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.tone = NoteTone.info, this.icon});

  final String text;
  final NoteTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (tone == NoteTone.warn) {
      return Semantics(
        liveRegion: true,
        child: BadgeNote(
          icon: icon ?? VaultIcons.warnLine,
          text: text,
          color: c.warnInk,
        ),
      );
    }
    final (Color bg, Color fg, IconData glyph) = switch (tone) {
      NoteTone.info => (c.surfaceSunken, c.inkSecondary, VaultIcons.info),
      NoteTone.ok => (c.okSoft, c.ok, VaultIcons.okLine),
      NoteTone.warn => (c.warnSoft, c.warnInk, VaultIcons.warnLine),
      NoteTone.danger => (c.dangerSoft, c.danger, VaultIcons.warnLine),
    };
    return Semantics(
      liveRegion: tone != NoteTone.info,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 13, 16, 13),
        decoration: ShapeDecoration(
          color: bg,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon ?? glyph, size: 20, color: fg),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: context.type.callout.copyWith(color: c.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
