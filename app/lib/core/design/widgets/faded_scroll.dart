// Adapted from Nikita’s Vault UI: lib/core/widgets/faded_scroll.dart.
// Source SHA-256: f61b11a0e76c8c52202442003b23a40cc810d13a1c5297a03677d15139d6cc4f.
import 'package:flutter/widgets.dart';

import '../theme/tokens.dart';

/// A horizontal row that scrolls past the page margins and fades out at the
/// screen edges, instead of being cut off at the margin.
///
/// A hard crop at the margin reads as a layout mistake and hides the fact
/// that the row scrolls. Use this for every horizontally scrolling row
/// (chips, suggestions, carousels) placed inside padded content.
class FadedScroll extends StatelessWidget {
  const FadedScroll({
    super.key,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.spacing = 8,
    this.margin = VaultSpace.page,
  });

  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double spacing;

  /// The page margin this row sits in. The row reaches out across it to the
  /// screen edge, starts its first item at it, and fades within it.
  final double margin;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => SizedBox(
        height: height,
        child: OverflowBox(
          maxWidth: box.maxWidth + margin * 2,
          minWidth: box.maxWidth + margin * 2,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) {
              final edge = margin / rect.width;
              return LinearGradient(
                colors: const [
                  Color(0x00FFFFFF),
                  Color(0xFFFFFFFF),
                  Color(0xFFFFFFFF),
                  Color(0x00FFFFFF),
                ],
                stops: [0, edge, 1 - edge, 1],
              ).createShader(rect);
            },
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: margin),
              itemCount: itemCount,
              separatorBuilder: (_, _) => SizedBox(width: spacing),
              itemBuilder: itemBuilder,
            ),
          ),
        ),
      ),
    );
  }
}
