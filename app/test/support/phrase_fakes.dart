import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

class RecordingPhraseService implements PhraseViewClient {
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
