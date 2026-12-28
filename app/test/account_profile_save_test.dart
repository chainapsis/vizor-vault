import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/motion/swap.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    show Dock, StepScaffold;
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';

// Mirrors the native metadata contract: one durable write advances selection,
// and a second write with the editor's old session must be rejected.
class _MetadataNative {
  _MetadataNative(this.generation);
  int generation;
  String name = 'Original vault';
  String avatar = '06';
  static const decomposedName = 'Cafe\u0301';
  final writes = <MethodCall>[];
  Completer<void>? hold;

  String get session => List.generate(
    8,
    (i) => ((generation >> (8 * i)) & 255).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<Object?> handle(MethodCall call) async {
    if (call.method == 'vaultPresentationRead') return _reply();
    if (call.method == 'vaultAvatarRead') {
      return {'version': 2, 'network': 0, 'avatar': avatar, 'session': session};
    }
    if (call.method != 'vaultPresentationWrite' &&
        call.method != 'vaultAvatarWrite') {
      return null;
    }
    writes.add(call);
    await hold?.future;
    final args = call.arguments! as Map<Object?, Object?>;
    if (args['session'] != session) {
      throw PlatformException(code: 'vault_cancelled');
    }
    if (call.method == 'vaultPresentationWrite' &&
        args['name'] == decomposedName) {
      throw PlatformException(code: 'vault_invalid_input');
    }
    if (call.method == 'vaultPresentationWrite') name = args['name']! as String;
    if (args.containsKey('avatar')) avatar = args['avatar']! as String;
    generation++;
    return call.method == 'vaultAvatarWrite'
        ? {'version': 2, 'network': 0, 'avatar': avatar, 'session': session}
        : _reply(includeAvatar: args.containsKey('avatar'));
  }

  Map<String, Object> _reply({bool includeAvatar = false}) => {
    'version': 2,
    'network': 0,
    'accountName': name,
    'session': session,
    if (includeAvatar) 'avatar': avatar,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var generation = 100;

  Future<void> pumpFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final mode in ['combined', 'stale', 'name only', 'picture only']) {
      testWidgets(
        'profile Save $mode preserves selection and destination on $platform',
        (tester) async {
          tester.view.physicalSize = const Size(375, 640);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final native = _MetadataNative(generation += 10);
          final haptics = <Object?>[];
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'HapticFeedback.vibrate') {
              haptics.add(call.arguments);
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          messenger.setMockMethodCallHandler(channel, native.handle);
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
            networkService: RemovalNetworkService(),
            passphraseService: PassphraseFake(),
            accountDisplayNameStore: PlatformAccountDisplayNameClient(
              expectedNetwork: PresentationNetwork.mainnet,
            ),
            accountAvatarStore: PlatformAccountAvatarClient(
              expectedNetwork: PresentationNetwork.mainnet,
            ),
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            app.dispose();
            signer.dispose();
          });
          await app.refreshInventory();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => ProductShell(controller: app),
              ),
            ),
          );
          await pumpFrames(tester);
          app.selectSection(AppSection.settings);
          await pumpFrames(tester);
          final profile = vaultControl(VaultSemanticIds.settingsName);
          await tester.ensureVisible(profile);
          await tester.tap(profile);
          await pumpFrames(tester);
          final nameInput = vaultControlDescendant<TextField>(
            VaultSemanticIds.settingsNameInput,
          );
          final field = tester.widget<TextField>(nameInput);
          final colors = tester.element(nameInput).colors;
          expect(field.decoration!.hintText, 'Vault name');
          expect(
            field.decoration!.hintStyle!.color,
            colors.onDarkCard.withValues(alpha: .6),
          );
          final heroAvatar = find.byWidgetPredicate(
            (widget) => widget is AccountAvatarImage && widget.size == 72,
          );
          expect(heroAvatar, findsOneWidget);
          final swap = tester.widget<Swap>(
            find.ancestor(of: heroAvatar, matching: find.byType(Swap)).first,
          );
          expect(swap.scale, .9);
          final darkCard = find
              .ancestor(
                of: nameInput,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is DecoratedBox &&
                      widget.decoration is ShapeDecoration &&
                      (widget.decoration as ShapeDecoration).color ==
                          colors.darkCard,
                ),
              )
              .first;
          expect(
            tester.getBottomLeft(darkCard).dy,
            lessThan(tester.getTopLeft(find.text('Picture')).dy),
          );
          final selected = vaultControl(
            VaultSemanticIds.settingsProfileImageOption('06'),
          );
          final selectedRing = tester.widget<AnimatedContainer>(
            find.descendant(
              of: selected,
              matching: find.byType(AnimatedContainer),
            ),
          );
          final ring =
              (selectedRing.decoration! as BoxDecoration).border! as Border;
          expect(ring.top.width, 3);
          expect(ring.top.color, colors.ink);
          expect(selectedRing.duration, VaultMotion.quick);
          final grid = find
              .ancestor(of: selected, matching: find.byType(DecoratedBox))
              .first;
          final gridDecoration =
              tester.widget<DecoratedBox>(grid).decoration as ShapeDecoration;
          expect(gridDecoration.color, colors.surface);
          expect(gridDecoration.shadows, isNotEmpty);
          expect(
            tester
                .getTopLeft(vaultControl(VaultSemanticIds.settingsNameSave))
                .dy,
            greaterThan(tester.getTopLeft(darkCard).dy),
          );
          final saveControl = vaultControl(VaultSemanticIds.settingsNameSave);
          expect(
            find.ancestor(of: saveControl, matching: find.byType(Dock)),
            findsOneWidget,
          );
          expect(
            find.ancestor(of: saveControl, matching: find.byType(Scrollable)),
            findsNothing,
          );
          final saveBeforeScroll = tester.getRect(saveControl);
          final scroll = find
              .ancestor(of: nameInput, matching: find.byType(Scrollable))
              .first;
          final scrollPosition = tester.state<ScrollableState>(scroll).position;
          expect(scrollPosition.maxScrollExtent, greaterThan(0));
          scrollPosition.jumpTo(scrollPosition.maxScrollExtent);
          await pumpFrames(tester);
          expect(tester.getRect(saveControl), saveBeforeScroll);
          scrollPosition.jumpTo(0);
          await pumpFrames(tester);
          if (mode != 'name only') {
            final picture = vaultControl(
              VaultSemanticIds.settingsProfileImageOption('02'),
            );
            await tester.ensureVisible(picture);
            haptics.clear();
            await tester.tap(picture);
            await pumpFrames(tester);
            expect(haptics, ['HapticFeedbackType.mediumImpact']);
            haptics.clear();
            await tester.tap(picture);
            await pumpFrames(tester);
            expect(haptics, isEmpty);
          }
          final input = vaultControlDescendant<TextField>(
            VaultSemanticIds.settingsNameInput,
          );
          if (mode == 'combined') {
            await tester.enterText(input, 'a\u200cb');
            await tester.tap(saveControl);
            await pumpFrames(tester);
            expect(native.writes, isEmpty);
            expect(find.text('Choose a different vault name.'), findsOneWidget);
          }
          if (mode == 'name only' || mode == 'combined') {
            final originalSession = native.session;
            final publishedName = app.accountNames.value;
            await tester.enterText(input, _MetadataNative.decomposedName);
            if (mode == 'name only') {
              await tester.testTextInput.receiveAction(TextInputAction.done);
            } else {
              await tester.tap(saveControl);
            }
            await pumpFrames(tester);
            expect(native.writes, hasLength(1));
            final refused = native.writes.removeLast();
            expect(refused.method, 'vaultPresentationWrite');
            expect(refused.arguments, {
              'version': 2,
              'session': originalSession,
              'name': _MetadataNative.decomposedName,
              if (mode == 'combined') 'avatar': '02',
            });
            expect(native.session, originalSession);
            expect(native.name, 'Original vault');
            expect(native.avatar, '06');
            expect(app.accountNames.value, publishedName);
            expect(
              tester.widget<TextField>(input).controller!.text,
              _MetadataNative.decomposedName,
            );
            expect(find.text('Choose a different vault name.'), findsOneWidget);
            expect(
              find.text('Name or picture could not be saved.'),
              findsNothing,
            );
          }
          if (mode != 'picture only') {
            await tester.enterText(input, 'Capture vault');
            await pumpFrames(tester);
            expect(find.text('Choose a different vault name.'), findsNothing);
          }
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await pumpFrames(tester);
          expect(saveControl.hitTestable(), findsOneWidget);
          final keyboardDock = tester.getRect(saveControl);
          expect(keyboardDock.bottom, lessThanOrEqualTo(640 - 300));
          final keyboardScroll = tester.state<ScrollableState>(scroll).position;
          keyboardScroll.jumpTo(keyboardScroll.maxScrollExtent);
          await pumpFrames(tester);
          expect(tester.getRect(saveControl), keyboardDock);
          final editedSession = native.session;
          if (mode == 'stale') {
            // Even a newer globally observed session cannot retarget this editor.
            native.generation++;
            WalletSelectionController.observe(native.session);
          }
          native.hold = Completer<void>();
          await tester.tap(vaultControl(VaultSemanticIds.settingsNameSave));
          await pumpFrames(tester);
          final page = find.descendant(
            of: find.byType(WalletNamePage),
            matching: find.byType(StepScaffold),
          );
          expect(tester.widget<StepScaffold>(page).backFenced, isTrue);
          native.hold!.complete();
          await pumpFrames(tester);

          expect(native.writes, hasLength(1));
          final args = native.writes.single.arguments! as Map;
          expect(args['session'], editedSession);
          if (mode == 'stale') {
            expect(native.name, 'Original vault');
            expect(native.avatar, '06');
            expect(find.byType(WalletNamePage), findsOneWidget);
            expect(
              find.text('Name or picture could not be saved.'),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            return;
          }
          expect(
            native.name,
            mode == 'picture only' ? 'Original vault' : 'Capture vault',
          );
          expect(native.avatar, mode == 'name only' ? '06' : '02');
          expect(
            native.writes.single.method,
            mode == 'picture only'
                ? 'vaultAvatarWrite'
                : 'vaultPresentationWrite',
          );
          expect(args.containsKey('avatar'), mode != 'name only');
          expect(
            app.accountAvatar,
            mode == 'name only'
                ? AccountAvatar.profile06
                : AccountAvatar.profile02,
          );
          expect(find.byType(WalletNamePage), findsNothing);
          expect(app.section, AppSection.settings);
          expect(find.text('Settings'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
