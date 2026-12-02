import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/vault_icon.dart';

class HomeAccessPanel extends StatelessWidget {
  const HomeAccessPanel({
    super.key,
    required this.title,
    required this.message,
    required this.action,
  });
  final String title, message;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(24),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ScrollAffordance(
                expand: false,
                fadeColor: colors.surface,
                builder: (scroll) => SingleChildScrollView(
                  controller: scroll,
                  child: Column(
                    children: [
                      VaultIcon(VaultGlyph.lock, size: 24, color: colors.ink),
                      const SizedBox(height: 12),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: type.headline.copyWith(color: colors.ink),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: type.body.copyWith(color: colors.inkSecondary),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
            action,
          ],
        ),
      ),
    );
  }
}
