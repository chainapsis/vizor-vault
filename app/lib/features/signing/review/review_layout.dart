import 'package:material_ui/material_ui.dart';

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

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: 24), child: child);
}
