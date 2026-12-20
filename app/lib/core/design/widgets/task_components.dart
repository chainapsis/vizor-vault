import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'vault_text_link.dart';

import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import '../theme/tokens.dart' show VaultColors, VaultRadius, VaultSpace;
import '../motion/vault_motion.dart';
import 'vault_components.dart';
import 'vault_sheet.dart';
import 'scroll_affordance.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../accessibility/vault_semantic_ids.dart';
import 'vault_icon.dart';
import 'vault_focus_ring.dart';

part 'task_support_details.dart';
part 'task_detail_sheet.dart';
part 'task_list_row.dart';

/// Reserves the exact same square while a native QR presentation is preparing.
/// The supplied code retains its own quiet zone and square modules.
class VaultQrPlate extends StatelessWidget {
  const VaultQrPlate({
    super.key,
    this.child,
    this.size = 280,
    this.padding = quietZonePadding,
  }) : assert(padding >= 0);
  final Widget? child;
  final double size;
  final double padding;
  static const quietZonePadding = 28.0;
  static const responseSide = 272.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final available = math.min(bounds.maxWidth, bounds.maxHeight);
      final extent = math.min(size, available);
      return Center(
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox.square(
          key: const ValueKey('qr-plate-square'),
          dimension: extent,
          child: Container(
            decoration: BoxDecoration(
              color: context.colors.qrPlate,
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
            child: Padding(
              padding: EdgeInsets.all(padding),
              child:
                  child ??
                  ColoredBox(
                    color: context.colors.surfaceSunken,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(VaultSpace.sm),
                        child: Text(
                          ScreenCopy.preparingQr,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    ),
                  ),
            ),
          ),
        ),
      );
    },
  );
}

/// Centers short public task content inside its usable body; long content scrolls.
class VaultShortStatusLayout extends StatelessWidget {
  const VaultShortStatusLayout({
    super.key,
    required this.child,
    this.centered = true,
  });
  final Widget child;
  final bool centered;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => ScrollAffordance(
      builder: (scroll) => SingleChildScrollView(
        controller: scroll,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: bounds.maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: centered
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [child],
          ),
        ),
      ),
    ),
  );
}
