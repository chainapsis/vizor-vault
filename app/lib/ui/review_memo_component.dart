import 'package:flutter/material.dart';

import '../data/review_memo.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

/// Shared presentation for a native-classified Zcash memo.
class ReviewMemoComponent extends StatelessWidget {
  const ReviewMemoComponent({super.key, required this.memo});

  final ReviewMemo memo;

  @override
  Widget build(BuildContext context) => Material(
    color: context.groupedSurface,
    borderRadius: BorderRadius.circular(HazeRadii.surface),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Message'),
          Text(
            memo.kind == ReviewMemoKind.empty ? 'None' : memo.displayText,
            textDirection: TextDirection.ltr,
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Inspect memo bytes'),
            children: [HazeChunkedValue(memo.hex)],
          ),
        ],
      ),
    ),
  );
}
