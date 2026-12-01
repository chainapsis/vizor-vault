import '../../../core/copy/app_messages.dart';
import '../../../core/copy/controller_messages.dart';

enum HomeAttentionKind { scanFailure, recovery, unconfirmed }

/// A presentation snapshot, scoped to this process. It grants no native action.
final class HomeAttention {
  const HomeAttention({
    required this.kind,
    required this.occurrence,
    this.appMessage,
    this.controllerMessage,
    this.supportCode,
  });
  final HomeAttentionKind kind;
  final Object occurrence;
  final AppMessage? appMessage;
  final ControllerMessage? controllerMessage;
  final String? supportCode;
}
