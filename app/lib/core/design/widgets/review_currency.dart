import 'package:material_ui/material_ui.dart';

import '../../review/review_format.dart';
import '../../review/spend_review.dart';

/// Only the display unit crosses the widget boundary. Never cache review data.
class ReviewCurrency extends InheritedWidget {
  ReviewCurrency({
    super.key,
    required SpendNetwork network,
    required super.child,
  }) : unit = reviewUnit(network);

  final String unit;

  static String of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReviewCurrency>()?.unit ??
      reviewAmountUnit;

  static String amount(BuildContext context, int amount) =>
      formatZat(amount, denomination: of(context));

  @override
  bool updateShouldNotify(ReviewCurrency oldWidget) => unit != oldWidget.unit;
}

String reviewUnit(SpendNetwork network) =>
    network == SpendNetwork.testnet ? 'TAZ' : 'ZEC';

extension FrozenReviewAmount on SpendNetwork {
  String amount(int value) => formatZat(value, denomination: reviewUnit(this));
}
