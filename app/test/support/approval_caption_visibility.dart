import 'package:material_ui/material_ui.dart';

/// Reads actual rendered text children, never the accessibility replacement.
String visibleApprovalCaption(Text text) =>
    text.data ?? _spanText(text.textSpan!).replaceAll('\u200b', '');

String _spanText(InlineSpan span) {
  if (span is TextSpan) {
    return (span.text ?? '') + (span.children ?? []).map(_spanText).join();
  }
  final box = (span as WidgetSpan).child as SizedBox;
  return visibleApprovalCaption(box.child! as Text);
}
