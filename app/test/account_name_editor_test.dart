import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/ui/account_name_editor.dart';
import 'package:seal/ui/app_theme.dart';

final class EditorStore implements AccountDisplayNameStore {
  AccountDisplayName? stored;
  int saves = 0;
  int clears = 0;
  Future<void> Function(AccountDisplayName value)? onSave;
  Future<void> Function()? onClear;

  @override
  Future<AccountDisplayName?> load() async => stored;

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

final class EditorHarness extends StatefulWidget {
  const EditorHarness({super.key, required this.controller, this.mediaBuilder});

  final AccountDisplayNameController controller;
  final MediaQueryData Function(MediaQueryData current)? mediaBuilder;

  @override
  State<EditorHarness> createState() => _EditorHarnessState();
}

class _EditorHarnessState extends State<EditorHarness> {
  bool? result;

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: buildAppTheme(Brightness.light),
    builder: (context, child) {
      final transform = widget.mediaBuilder;
      return transform == null
          ? child!
          : MediaQuery(data: transform(MediaQuery.of(context)), child: child!);
    },
    home: Scaffold(
      body: Builder(
        builder:
            (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  result = await showAccountNameEditor(
                    context,
                    controller: widget.controller,
                  );
                  if (mounted) setState(() {});
                },
                child: const Text('Edit account name'),
              ),
            ),
      ),
    ),
  );
}

Future<void> openEditor(WidgetTester tester) async {
  await tester.tap(find.text('Edit account name'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> startAsyncAction(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

Future<void> finishSuccessfulAction(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  late EditorStore store;
  late AccountDisplayNameController controller;
  late GlobalKey<_EditorHarnessState> harnessKey;

  setUp(() {
    store = EditorStore();
    controller = AccountDisplayNameController(store);
    harnessKey = GlobalKey<_EditorHarnessState>();
  });

  tearDown(() {
    controller.dispose();
  });

  Future<void> pumpHarness(
    WidgetTester tester, {
    MediaQueryData Function(MediaQueryData current)? mediaBuilder,
  }) => tester.pumpWidget(
    EditorHarness(
      key: harnessKey,
      controller: controller,
      mediaBuilder: mediaBuilder,
    ),
  );

  testWidgets('shows the committed alias and default-account guidance', (
    tester,
  ) async {
    await tester.runAsync(() => controller.saveLocalInput('로완 금고'));
    await pumpHarness(tester);
    await openEditor(tester);

    expect(find.text('Current: 로완 금고 (Account 0)'), findsOneWidget);
    expect(find.text('Leave blank to use Account 0.'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('account-name-input')))
          .controller!
          .text,
      '로완 금고',
    );
    expect(find.text('Use Account 0'), findsOneWidget);
  });

  testWidgets('closes only after one successful save', (tester) async {
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    await pumpHarness(tester);
    await openEditor(tester);
    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      '여행용 금고',
    );

    final save = find.byKey(const ValueKey('account-name-save'));
    await tester.tap(save);
    await tester.tap(save);
    await startAsyncAction(tester);

    expect(store.saves, 1);
    expect(find.byType(AccountNameEditor), findsOneWidget);
    expect(find.text('Saving'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('account-name-close')))
          .onPressed,
      isNull,
    );
    expect(controller.homeLabel, 'Account 0');

    pending.complete();
    await finishSuccessfulAction(tester);

    expect(find.byType(AccountNameEditor), findsNothing);
    expect(controller.homeLabel, '여행용 금고 (Account 0)');
    expect(harnessKey.currentState!.result, isTrue);
  });

  testWidgets('failed save keeps input and reports a non-sensitive error', (
    tester,
  ) async {
    store.onSave = (_) async => throw StateError('private storage detail');
    await pumpHarness(tester);
    await openEditor(tester);
    const input = 'Keep this input';
    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      input,
    );
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await startAsyncAction(tester);

    expect(find.byType(AccountNameEditor), findsOneWidget);
    expect(
      find.text('Account name could not be saved. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('private storage detail'), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('account-name-input')))
          .controller!
          .text,
      input,
    );
    expect(controller.homeLabel, 'Account 0');
    expect(store.saves, 1);
  });

  testWidgets('rejects overlong and control-containing input locally', (
    tester,
  ) async {
    await pumpHarness(tester);
    await openEditor(tester);
    final field = find.byKey(const ValueKey('account-name-input'));
    final overlongName = List.filled(43, '한').join();

    await tester.enterText(field, overlongName);
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await tester.pump();
    expect(
      find.text('This name is too long. Try a shorter name.'),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(field).controller!.text, overlongName);
    expect(store.saves, 0);

    await tester.enterText(field, 'unsafe\u202ename');
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await tester.pump();
    expect(store.saves, 0);
    expect(store.clears, 0);
    expect(
      find.text('Use a single line without control characters.'),
      findsOneWidget,
    );
    expect(find.byType(AccountNameEditor), findsOneWidget);
  });

  testWidgets('back is blocked while a save is pending', (tester) async {
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    await pumpHarness(tester);
    await openEditor(tester);
    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      'Pending',
    );
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await startAsyncAction(tester);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(AccountNameEditor), findsOneWidget);
    expect(store.saves, 1);

    pending.complete();
    await finishSuccessfulAction(tester);
    expect(find.byType(AccountNameEditor), findsNothing);
  });

  testWidgets('reset clears the alias and waits for clear completion', (
    tester,
  ) async {
    await tester.runAsync(() => controller.saveLocalInput('Existing'));
    final pending = Completer<void>();
    store.onClear = () => pending.future;
    await pumpHarness(tester);
    await openEditor(tester);

    await tester.tap(find.byKey(const ValueKey('account-name-reset')));
    await startAsyncAction(tester);
    expect(store.clears, 1);
    expect(find.byType(AccountNameEditor), findsOneWidget);
    expect(controller.homeLabel, 'Existing (Account 0)');

    pending.complete();
    await finishSuccessfulAction(tester);
    expect(controller.homeLabel, 'Account 0');
    expect(store.stored, isNull);
    expect(find.byType(AccountNameEditor), findsNothing);
  });

  testWidgets('idle cancel closes without mutating storage', (tester) async {
    await pumpHarness(tester);
    await openEditor(tester);

    await tester.tap(find.byKey(const ValueKey('account-name-cancel')));
    await tester.pumpAndSettle();

    expect(store.saves, 0);
    expect(store.clears, 0);
    expect(harnessKey.currentState!.result, isFalse);
  });

  testWidgets('fits 320 width, 200 percent text, and a keyboard inset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpHarness(
      tester,
      mediaBuilder:
          (current) => current.copyWith(
            textScaler: const TextScaler.linear(2),
            viewInsets: const EdgeInsets.only(bottom: 220),
          ),
    );
    await openEditor(tester);

    final inset = tester.widget<AnimatedPadding>(
      find.byKey(const ValueKey('account-name-keyboard-inset')),
    );
    expect(inset.padding, const EdgeInsets.only(bottom: 220));
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.byKey(const ValueKey('account-name-save')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('account-name-save')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
