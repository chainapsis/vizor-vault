import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

final class EditorStore implements AccountDisplayNameClient {
  AccountDisplayName? stored;
  int saves = 0;
  int clears = 0;
  Future<AccountDisplayName?> Function()? onLoad;
  Future<void> Function(AccountDisplayName value)? onSave;
  Future<void> Function()? onClear;

  @override
  Future<AccountDisplayName?> load() async =>
      onLoad == null ? stored : onLoad!();

  @override
  Future<void> save(AccountDisplayName name) async {
    saves++;
    if (onSave case final handler?) await handler(name);
    stored = name;
  }

  @override
  Future<void> clear() async {
    clears++;
    if (onClear case final handler?) await handler();
    stored = null;
  }
}

Future<void> flushEditor(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}
