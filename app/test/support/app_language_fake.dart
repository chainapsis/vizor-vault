import 'package:vizor_vault/core/l10n/app_language.dart';
import 'package:vizor_vault/features/settings/native/app_language_client.dart';

base class MemoryAppLanguage implements AppLanguageClient {
  MemoryAppLanguage([this.value = AppLanguageChoice.system]);

  AppLanguageChoice value;
  int writes = 0;
  bool failReads = false;
  bool failWrites = false;
  bool loseReply = false;

  @override
  Future<AppLanguageChoice> read() async {
    if (failReads) throw StateError('synthetic public read failure');
    return value;
  }

  @override
  Future<AppLanguageChoice> write(AppLanguageChoice requested) async {
    writes++;
    if (failWrites) throw StateError('synthetic public write failure');
    value = requested;
    if (loseReply) throw StateError('synthetic reply lost after commit');
    return value;
  }
}
