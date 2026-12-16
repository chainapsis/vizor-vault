import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailsLink;

/// The shared review regions. The caller owns scrolling and presentation.
class SigningReviewLayout extends StatelessWidget {
  const SigningReviewLayout({
    super.key,
    this.value,
    this.tags = const [],
    this.warnings = const [],
    required this.keyRows,
    this.details,
  });

  final Widget? value;
  final List<Widget> tags;
  final List<Widget> warnings;
  final List<Widget> keyRows;
  final Widget? details;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [?value, ...tags, ...warnings, ...keyRows, ?details],
  );
}

/// One 24-point gap around the kind's existing Details entry.
class ReviewDetailsEntry extends StatelessWidget {
  const ReviewDetailsEntry({super.key, required this.child});

  ReviewDetailsEntry.transaction({Key? key, required VoidCallback onPressed})
    : this(
        key: key,
        child: DetailsLink(
          label: ScreenCopy.transactionDetails,
          subtitle: ScreenCopy.transactionDetailsContents,
          identifier: VaultSemanticIds.reviewTransactionDetails,
          onPressed: onPressed,
        ),
      );

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: 24), child: child);
}
