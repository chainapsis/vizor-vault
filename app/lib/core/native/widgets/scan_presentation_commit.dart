import 'package:flutter/widgets.dart';

/// Reports a matching selected content frame, never camera startup or a timer.
class ScanPresentationCommit extends StatefulWidget {
  const ScanPresentationCommit({
    super.key,
    required this.binding,
    required this.onRendered,
    required this.child,
  });
  final Object? binding;
  final Future<void> Function() onRendered;
  final Widget child;

  @override
  State<ScanPresentationCommit> createState() => _ScanPresentationCommitState();
}

class _ScanPresentationCommitState extends State<ScanPresentationCommit> {
  Object? _issued;

  @override
  Widget build(BuildContext context) {
    final binding = widget.binding;
    if (binding != null && !identical(_issued, binding)) {
      _issued = binding;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(widget.binding, binding)) {
          // Joining endOfFrame from a post-frame callback needs another frame,
          // even when the selected content has no animation or other updates.
          WidgetsBinding.instance.scheduleFrame();
          widget.onRendered();
        }
      });
    }
    return widget.child;
  }
}
