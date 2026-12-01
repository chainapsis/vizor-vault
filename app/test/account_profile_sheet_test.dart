import 'dart:ui' show Tristate, SemanticsAction;
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/state/account_avatar_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/features/wallet/screens/account_name_editor.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';

Future<void> settleProfile(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pumpAndSettle();
}

Future<void> hostProfile(
  WidgetTester t,
  VoidCallback Function(BuildContext) open,
) async {
  await t.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            key: const ValueKey('profile-host-open'),
            onPressed: open(c),
            child: const Text('Edit'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.byKey(const ValueKey('profile-host-open')));
  await settleProfile(t);
}

void main() {
  test('profile image identifiers admit only the shipped choices', () {
    expect(
      AccountAvatar.values
          .map(
            (avatar) => VaultSemanticIds.settingsProfileImageOption(avatar.id),
          )
          .toSet(),
      hasLength(15),
    );
    expect(
      () => VaultSemanticIds.settingsProfileImageOption('16'),
      throwsArgumentError,
    );
  });

  testWidgets('name sheet cancel barrier Back and reopen discard drafts', (
    t,
  ) async {
    final store = EditorStore();
    final ctrl = AccountDisplayNameController(store);
    addTearDown(ctrl.dispose);
    Future<void> open() => hostProfile(
      t,
      (c) =>
          () => unawaited(showAccountNameEditorSheet(c, controller: ctrl)),
    );
    await open();
    await t.enterText(find.byType(TextField), 'Discard me');
    await t.tapAt(const Offset(10, 10));
    await settleProfile(t);
    expect(find.byType(AccountNameEditor), findsNothing);
    await t.tap(find.byKey(const ValueKey('profile-host-open')));
    await settleProfile(t);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '');
    await t.enterText(find.byType(TextField), 'Another draft');
    await t.binding.handlePopRoute();
    await settleProfile(t);
    expect(find.byType(AccountNameEditor), findsNothing);
    expect(store.saves, 0);
    expect(store.clears, 0);
  });
  testWidgets('default-name draft is discarded when the sheet is cancelled', (
    t,
  ) async {
    final store = EditorStore()
      ..stored = AccountDisplayName.fromLocalInput('Travel');
    final ctrl = AccountDisplayNameController(store);
    addTearDown(ctrl.dispose);
    final loading = ctrl.load();
    await t.pump();
    await loading;
    await hostProfile(
      t,
      (c) =>
          () => unawaited(showAccountNameEditorSheet(c, controller: ctrl)),
    );
    await t.tap(vaultControl(VaultSemanticIds.settingsNameClear));
    await t.pump();
    expect(store.clears, 0);
    await t.ensureVisible(vaultControl(VaultSemanticIds.settingsNameCancel));
    await t.tap(vaultControl(VaultSemanticIds.settingsNameCancel));
    await settleProfile(t);
    expect(store.clears, 0);
    expect(ctrl.value.customLabel, 'Travel');
    await t.tap(find.byKey(const ValueKey('profile-host-open')));
    await settleProfile(t);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      'Travel',
    );
  });
  testWidgets('pending name Save blocks barrier Back Close and repeated taps', (
    t,
  ) async {
    final store = EditorStore();
    final ctrl = AccountDisplayNameController(store);
    addTearDown(ctrl.dispose);
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    await hostProfile(
      t,
      (c) =>
          () => unawaited(showAccountNameEditorSheet(c, controller: ctrl)),
    );
    await t.enterText(find.byType(TextField), 'Travel');
    await t.tap(vaultControl(VaultSemanticIds.settingsNameSave));
    await t.binding.handlePopRoute();
    expect(find.byType(AccountNameEditor), findsOneWidget);
    await t.pump();
    await t.tapAt(const Offset(10, 10));
    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.byType(AccountNameEditor), findsOneWidget);
    expect(
      t
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == 'Cancel',
            ),
          )
          .onPressed,
      isNull,
    );
    await t.tap(vaultControl(VaultSemanticIds.settingsNameSave));
    expect(store.saves, 1);
    pending.complete();
    await settleProfile(t);
    await t.pump();
    await settleProfile(t);
    expect(ctrl.value.customLabel, 'Travel');
    expect(find.byType(AccountNameEditor), findsNothing);
  });
  testWidgets(
    'large-text name counter occupies a separate line below the helper',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetViewInsets);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final store = EditorStore();
      final ctrl = AccountDisplayNameController(store);
      addTearDown(ctrl.dispose);
      await hostProfile(
        t,
        (c) =>
            () => unawaited(showAccountNameEditorSheet(c, controller: ctrl)),
      );
      await t.enterText(find.byType(TextField), 'Travel wallet');
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('13/48'));
      await t.pumpAndSettle();
      final helper = t.getRect(find.text('Leave blank to use Account 0.'));
      final counter = t.getRect(find.text('13/48'));
      expect(counter.top, greaterThanOrEqualTo(helper.bottom + 4));
      expect(store.saves, 0);
    },
  );
  testWidgets('avatar draft cancel does not save; reopen uses committed ID', (
    t,
  ) async {
    final store = MemoryAvatarStore()..stored = AccountAvatar.profile01;
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    await hostProfile(
      t,
      (c) =>
          () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
    );
    await t.tap(find.byKey(const ValueKey('avatar-choice-03')));
    expect(ctrl.value, AccountAvatar.profile01);
    await t.ensureVisible(find.byKey(const ValueKey('avatar-cancel')));
    await t.tap(find.byKey(const ValueKey('avatar-cancel')));
    await settleProfile(t);
    expect(store.saves, 0);
    await t.tap(find.byKey(const ValueKey('profile-host-open')));
    await settleProfile(t);
    final selected = t.getSemantics(find.bySemanticsLabel('Profile 01'));
    expect(
      selected.getSemanticsData().flagsCollection.isSelected,
      Tristate.isTrue,
    );
    final profile03 = t.getSemantics(find.bySemanticsLabel('Profile 03'));
    expect(profile03.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    t.semantics.performAction(
      vaultSemanticsControl(VaultSemanticIds.settingsProfileImageOption('03')),
      SemanticsAction.tap,
    );
    await t.pump();
    expect(
      t
          .getSemantics(find.bySemanticsLabel('Profile 03'))
          .getSemanticsData()
          .flagsCollection
          .isSelected,
      Tristate.isTrue,
    );
    expect(store.saves, 0);
  });
  testWidgets('avatar header Close retains the dismissed result and no save', (
    t,
  ) async {
    final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final result = Completer<bool?>();
    await hostProfile(
      t,
      (context) => () async {
        result.complete(
          await showAccountAvatarSheet(context, controller: ctrl),
        );
      },
    );
    await t.tap(find.byKey(const ValueKey('avatar-choice-03')));
    await t.tap(vaultControl(VaultSemanticIds.settingsProfileImageCancel));
    await settleProfile(t);
    expect(await result.future, isNull);
    expect(store.saves, 0);
    expect(ctrl.value, AccountAvatar.profile06);
  });
  testWidgets('avatar X rechecks Save before the disabled frame paints', (
    t,
  ) async {
    final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    await hostProfile(
      t,
      (context) =>
          () => unawaited(showAccountAvatarSheet(context, controller: ctrl)),
    );
    final oldClose = t
        .widget<IconButton>(find.byKey(const ValueKey('avatar-cancel')))
        .onPressed!;
    await t.tap(find.byKey(const ValueKey('avatar-save')));
    oldClose();
    await t.pump();
    expect(find.byType(AccountAvatarPicker), findsOneWidget);
    expect(store.saves, 1);
    pending.complete();
    await settleProfile(t);
    expect(find.byType(AccountAvatarPicker), findsNothing);
  });
  testWidgets(
    'avatar pending ACK is exactly once and native failure keeps draft',
    (t) async {
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile01;
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      final pending = Completer<void>();
      store.onSave = (_) => pending.future;
      await hostProfile(
        t,
        (c) =>
            () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
      );
      await t.tap(find.byKey(const ValueKey('avatar-choice-03')));
      await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
      await t.tap(find.byKey(const ValueKey('avatar-save')));
      // Save must fence dismissal before its disabled UI is painted.
      await t.binding.handlePopRoute();
      await t.tapAt(const Offset(10, 10));
      expect(find.byType(AccountAvatarPicker), findsOneWidget);
      await t.pump();
      await t.tap(vaultControl(VaultSemanticIds.settingsProfileImageSave));
      await t.binding.handlePopRoute();
      await t.pump();
      expect(find.byType(AccountAvatarPicker), findsOneWidget);
      expect(store.saves, 1);
      expect(ctrl.value, AccountAvatar.profile01);
      pending.completeError(StateError('synthetic ACK failure'));
      await settleProfile(t);
      expect(
        find.text('Profile image could not be saved. Try again.'),
        findsOneWidget,
      );
      expect(ctrl.value, AccountAvatar.profile01);
      store.onSave = null;
      await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
      await t.tap(find.byKey(const ValueKey('avatar-save')));
      await settleProfile(t);
      expect(ctrl.value, AccountAvatar.profile03);
      expect(find.byType(AccountAvatarPicker), findsNothing);
    },
  );
  testWidgets(
    'failed metadata read requires a fresh explicit choice before Save',
    (t) async {
      final store = MemoryAvatarStore()
        ..onLoad = () async => throw const NativeFailure('vault_storage');
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      expect(ctrl.available, isFalse);
      expect(ctrl.replacementRequired, isTrue);
      await hostProfile(
        t,
        (c) =>
            () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
      );
      expect(
        find.text(
          'Your profile image could not be loaded. Choose a new image and save, or close and try again later.',
        ),
        findsOneWidget,
      );
      expect(
        t
            .getSemantics(find.bySemanticsLabel('Profile 01'))
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        Tristate.isFalse,
      );
      expect(
        t
            .widget<VaultButton>(find.byKey(const ValueKey('avatar-save')))
            .onPressed,
        isNull,
      );
      await t.ensureVisible(find.byKey(const ValueKey('avatar-choice-15')));
      await t.tap(find.byKey(const ValueKey('avatar-choice-15')));
      await t.pump();
      expect(
        t
            .widget<VaultButton>(find.byKey(const ValueKey('avatar-save')))
            .onPressed,
        isNotNull,
      );
      await t.tap(find.byKey(const ValueKey('avatar-save')));
      await settleProfile(t);
      expect(ctrl.value, AccountAvatar.profile15);
      expect(store.saves, 1);
    },
  );
  testWidgets(
    'hidden transition removes all cached base choices from an open sheet',
    (t) async {
      var allowed = true;
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
      final ctrl = AccountAvatarController(store, canUse: () => allowed);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      await hostProfile(
        t,
        (c) =>
            () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
      );
      allowed = false;
      ctrl.invalidate();
      await t.pump();
      expect(find.byType(AccountAvatarImage), findsNothing);
      expect(find.byKey(const ValueKey('avatar-save')), findsNothing);
      expect(
        vaultControl(VaultSemanticIds.settingsProfileImageCancel),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.actionPageClose), findsOneWidget);
      expect(store.saves, 0);
      await t.tap(vaultControl(VaultSemanticIds.actionPageClose));
      await settleProfile(t);
      expect(find.byType(AccountAvatarPicker), findsNothing);
      expect(store.saves, 0);
    },
  );
  testWidgets('all choices and controls reachable at 320x568 200 percent', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final store = MemoryAvatarStore();
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    await hostProfile(
      t,
      (c) =>
          () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
    );
    for (final id in AccountAvatar.values) {
      final f = find.byKey(ValueKey('avatar-choice-${id.id}'));
      await t.ensureVisible(f);
      await t.pump();
      await t.tap(f);
      expect(t.takeException(), isNull);
    }
    await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
    expect(
      find.byKey(const ValueKey('avatar-save')).hitTestable(),
      findsOneWidget,
    );
    expect(store.saves, 0);
  });
  testWidgets(
    'the fifteen-choice profile sheet stays bounded below the full screen',
    (t) async {
      t.view.physicalSize = const Size(375, 812);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final store = MemoryAvatarStore();
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      await hostProfile(
        t,
        (c) =>
            () => unawaited(showAccountAvatarSheet(c, controller: ctrl)),
      );
      expect(t.getSize(find.byType(BottomSheet)).height, lessThan(691));
      expect(t.getSize(find.byType(BottomSheet)).height, lessThan(812));
      await t.ensureVisible(find.byKey(const ValueKey('avatar-cancel')));
      expect(
        find.byKey(const ValueKey('avatar-cancel')).hitTestable(),
        findsOneWidget,
      );
    },
  );
  testWidgets('avatar decoder uses display DPR and fixed maximum dimensions', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: const AccountAvatarImage(
            avatar: AccountAvatar.profile06,
            size: 40,
          ),
        ),
      ),
    );
    final image = t.widget<Image>(find.byType(Image)).image as ResizeImage;
    expect(t.widget<Image>(find.byType(Image)).gaplessPlayback, isTrue);
    expect(image.width, 120);
    expect(image.height, 120);
    expect(
      (image.imageProvider as AssetImage).assetName,
      AccountAvatar.profile06.assetPath,
    );
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 8),
          child: const AccountAvatarImage(size: 200),
        ),
      ),
    );
    expect(
      (t.widget<Image>(find.byType(Image)).image as ResizeImage).width,
      512,
    );
  });
}
