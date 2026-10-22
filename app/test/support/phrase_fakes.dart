import 'package:vault/data/phrase_service.dart';

class RecordingPhraseService implements PhraseService {
  final launches = <String>[];
  final cancellations = <String>[];
  Future<PhraseOutcome> Function()? onLaunch;
  Future<void> Function()? onCancel;
  @override
  Future<PhraseOutcome> launch(String id) async {
    launches.add(id);
    return onLaunch == null ? PhraseOutcome.closed : await onLaunch!();
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call();
  }
}
