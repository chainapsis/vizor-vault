import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/address_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';
import 'support/passphrase_fakes.dart';

const _externalTitle = 'Receive address verified';

Finder _chunkedAddress(String address) => find.byWidgetPredicate(
  (widget) => widget is VaultChunkedValue && widget.value == address,
);

AddressVerification _verification(
  String id,
  String handle, {
  String verdict = 'ownedReceive',
  String addressKind = 'UA',
  int receiverMask = 1,
  String orchardState = 'ownedReceive',
  String transparentState = 'absent',
  int unsupportedMask = 0,
  int searchLimit = 0,
  String? detectedNetwork,
}) => AddressVerification.fromReply(
  {
    'version': 2,
    'id': id,
    'verification': {
      'handle': handle,
      'accountIndex': 0,
      'verdict': verdict,
      'addressKind': addressKind,
      'activeNetwork': kSignerNetwork,
      'detectedNetwork': detectedNetwork ?? kSignerNetwork,
      'receiverMask': receiverMask,
      'orchardState': orchardState,
      'transparentState': transparentState,
      'unsupportedMask': unsupportedMask,
      'searchLimit': searchLimit,
      'address': addressFields()['address'],
    },
  },
  id: id,
  handle: handle,
);

Future<AddressController> _showVerification(
  WidgetTester tester, {
  required AddressVerification Function(String id, String handle) result,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
  Brightness brightness = Brightness.light,
}) async {
  final service = RecordingAddressService()
    ..onVerify = (id, handle) async => result(id, handle);
  final controller = AddressController(
    service,
    camera: RequestCamera(),
    waitForHiddenFrame: Future<void>.value,
  );
  addTearDown(() async {
    await controller.close();
    controller.dispose();
    await service.privacy.close();
  });
  await controller.start();
  final handle = controller.scanHandle!;
  controller.acceptCameraResult(controller.operationId!, handle, {
    'ok': true,
    'handle': handle,
    'status': 'addressAccepted',
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: AddressScreen(
        controller: controller,
        accountName: accountName,
        onExit: controller.close,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<AddressController> _externalResult(
  WidgetTester tester, {
  required Size size,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final service = RecordingAddressService()
    ..onVerify = ((id, handle) async =>
        addressResult(id, handle, name: 'rotated_external'));
  final controller = AddressController(
    service,
    camera: RequestCamera(),
    waitForHiddenFrame: Future<void>.value,
  );
  addTearDown(() async {
    await controller.close();
    controller.dispose();
    await service.privacy.close();
  });
  await controller.start();
  final handle = controller.scanHandle!;
  controller.acceptCameraResult(controller.operationId!, handle, {
    'ok': true,
    'handle': handle,
    'status': 'addressAccepted',
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: AddressScreen(
        controller: controller,
        accountName: accountName,
        onExit: controller.close,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loaders = [
      FontLoader('Geist')
        ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf')),
      FontLoader('Geist Mono')
        ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf')),
      FontLoader('Young Serif')
        ..addFont(rootBundle.load('assets/fonts/YoungSerif-Regular.ttf')),
      FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')),
    ];
    await Future.wait(loaders.map((loader) => loader.load()));
  });

  for (final hasReason in [false, true]) {
    testWidgets(
      'unavailable address centers its reason and retains scope reason=$hasReason',
      (tester) async {
        final service = RecordingAddressService();
        final controller = AddressController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await service.privacy.close();
        });
        if (hasReason) {
          await controller.start();
          controller.acceptCameraResult(
            controller.operationId!,
            controller.scanHandle!,
            {
              'ok': true,
              'handle': controller.scanHandle!,
              'status': 'addressInvalid',
            },
          );
        }
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: AddressScreen(
                controller: controller,
                accountName: AccountDisplayName.defaultAccount0,
                onExit: controller.close,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final block = tester.widget<VaultStatusBlock>(
            find.byType(VaultStatusBlock),
          );
          final body = hasReason
              ? controllerMessageText(controller.message!)
              : ScreenCopy.scanAddressAgain;
          expect(block.body, body);
          expect(block.liveRegion, hasReason);
          expect(find.text(body), findsOneWidget);
          expect(
            tester.widget<Text>(find.text(body)).textAlign,
            TextAlign.center,
          );
          if (hasReason) {
            expect(find.text(ScreenCopy.scanAddressAgain), findsNothing);
          }
          final scope = find.byKey(const ValueKey('address-account-network'));
          expect(scope, findsOneWidget);
          expect(
            tester.getRect(scope).top,
            tester.getRect(find.byType(AppBar)).bottom + 20,
          );
          expect(
            vaultControl(VaultSemanticIds.actionPageClose),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          await controller.close();
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'checking keeps scope and cancels from the header without a late result',
    (tester) async {
      final pending = Completer<AddressVerification>();
      final service = RecordingAddressService()
        ..onVerify = ((id, handle) => pending.future);
      final controller = AddressController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: Future<void>.value,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await service.privacy.close();
      });
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
      });
      var exits = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AddressScreen(
            controller: controller,
            accountName: AccountDisplayName.fromLocalInput('Travel vault'),
            onExit: () async {
              exits++;
              await controller.close();
            },
          ),
        ),
      );
      await tester.pump();
      expect(controller.phase, AddressPhase.verifying);
      final scope = tester.widget<Text>(
        find.byKey(const ValueKey('address-account-network')),
      );
      expect(
        scope.textSpan!.toPlainText(),
        'Travel vault · ${signerNetworkState.signerNetworkLabel}',
      );
      expect(scope.textAlign, TextAlign.center);
      expect(scope.style!.fontSize, 14);
      final scopeSpans = (scope.textSpan! as TextSpan).children!;
      expect((scopeSpans.first as TextSpan).style!.fontWeight, FontWeight.w500);
      expect(
        (scopeSpans.last as TextSpan).style!.color,
        AppColors.lightSecondary,
      );
      expect(find.text(ScreenCopy.checkingAddress), findsOneWidget);
      final cancel = vaultControl(VaultSemanticIds.actionCancel);
      expect(cancel.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(of: cancel, matching: find.byType(AppBar)),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.cancel), findsNothing);
      await tester.tap(cancel);
      await tester.pump();
      expect(exits, 1);
      expect(find.text(ScreenCopy.checkingAddress), findsNothing);
      pending.complete(addressResult(id, handle, name: 'rotated_external'));
      await tester.pumpAndSettle();
      expect(controller.verification, isNull);
      expect(find.text(_externalTitle), findsNothing);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('receive result uses the shared local account display name', (
    tester,
  ) async {
    final controller = await _externalResult(
      tester,
      size: const Size(390, 844),
      accountName: AccountDisplayName.fromLocalInput('Travel vault'),
    );

    final scope = tester.widget<Text>(
      find.byKey(const ValueKey('address-account-network')),
    );
    expect(
      scope.textSpan!.toPlainText(),
      'Travel vault · ${signerNetworkState.signerNetworkLabel}',
    );
    expect(find.text('Receive address verified'), findsOneWidget);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.actionClose),
      findsOneWidget,
    );
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.responseHideHome),
      findsOneWidget,
    );
    expect(find.text('This address belongs to Account 0.'), findsNothing);
    await controller.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final theme in Brightness.values) {
    for (final (name, title) in [
      ('rotated_external', _externalTitle),
      ('internal_change', 'This is a change address'),
      ('other_account', ScreenCopy.addressNotConfirmed),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('$name result in ${theme.name} at text scale $scale', (
          tester,
        ) async {
          final viewportHeight = scale == 1 ? 844.0 : 568.0;
          tester.view.physicalSize = Size(
            scale == 1 ? 390 : 320,
            viewportHeight,
          );
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final service = RecordingAddressService()
            ..onVerify = ((id, handle) async =>
                addressResult(id, handle, name: name));
          final controller = AddressController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: Future<void>.value,
          );
          addTearDown(() async {
            await controller.close();
            controller.dispose();
            await service.privacy.close();
          });
          await controller.start();
          final handle = controller.scanHandle!;
          controller.acceptCameraResult(controller.operationId!, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(theme),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  padding: const EdgeInsets.only(top: 47, bottom: 34),
                  viewPadding: const EdgeInsets.only(top: 47, bottom: 34),
                ),
                child: child!,
              ),
              home: RepaintBoundary(
                key: boundary,
                child: AddressScreen(
                  controller: controller,
                  accountName: AccountDisplayName.defaultAccount0,
                  onExit: controller.close,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(title), findsOneWidget);
          expect(
            tester
                    .getRect(
                      find.byKey(const ValueKey('address-account-network')),
                    )
                    .top -
                tester.getRect(find.byType(AppBar)).bottom,
            20,
          );
          if (name != 'rotated_external') {
            expect(find.text(_externalTitle), findsNothing);
          }
          if (name == 'other_account') {
            expect(
              find.text(
                ScreenCopy.addressShieldedOwnershipUnconfirmedBody(
                  ModelCopy.account0,
                ),
              ),
              findsOneWidget,
            );
            expect(
              find.text(ScreenCopy.addressNotFrom(ModelCopy.account0)),
              findsNothing,
            );
          }
          expect(tester.takeException(), isNull);
          final dock = find.byKey(
            const ValueKey('address-result-decision-dock'),
          );
          {
            expect(dock, findsOneWidget);
            final decision = find.text('Hide and return home').hitTestable();
            expect(decision, findsOneWidget);
            final buttonRect = tester.getRect(
              find.ancestor(of: decision, matching: find.byType(FilledButton)),
            );
            expect(buttonRect.bottom, lessThanOrEqualTo(viewportHeight - 34));
            final fade = find.byKey(const ValueKey('scroll-bottom-fade'));
            if (fade.evaluate().isNotEmpty) {
              expect(tester.getRect(fade).overlaps(buttonRect), isFalse);
            }
          }
          if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final destination = File(
                '../artifacts/address-app-ui/$name-${theme.name}-${scale == 1 ? '390' : '320-200'}.png',
              );
              await destination.parent.create(recursive: true);
              await destination.writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          final fullAddress = _chunkedAddress(
            addressFields(name)['address'] as String,
          );
          await tester.scrollUntilVisible(
            fullAddress,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(fullAddress, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Hide and return home').hitTestable(),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          final clearDecision = tester.getRect(
            find.ancestor(
              of: find.text('Hide and return home'),
              matching: find.byType(FilledButton),
            ),
          );
          expect(clearDecision.top, greaterThanOrEqualTo(47));
          expect(clearDecision.bottom, lessThanOrEqualTo(viewportHeight - 34));
          await tester.tap(vaultControl(VaultSemanticIds.responseHideHome));
          await tester.pumpAndSettle();
          expect(controller.verification, isNull);
          expect(service.acknowledgements, hasLength(1));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'address verdict keeps whole words and body scale at $scale ${brightness.name}',
        (tester) async {
          tester.view
            ..physicalSize = Size(scale == 2 ? 320 : 390, 740)
            ..devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final controller = await _showVerification(
            tester,
            brightness: brightness,
            result: (id, handle) => _verification(
              id,
              handle,
              verdict: 'foreign',
              orchardState: 'foreign',
            ),
          );

          final title = find.text(ScreenCopy.addressNotConfirmed);
          final titleParagraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: title, matching: find.byType(RichText)),
          );
          for (final word in ['Address', 'not', 'confirmed']) {
            final start = ScreenCopy.addressNotConfirmed.indexOf(word);
            final boxes = titleParagraph.getBoxesForSelection(
              TextSelection(
                baseOffset: start,
                extentOffset: start + word.length,
              ),
            );
            expect(boxes, hasLength(1), reason: '$word must stay on one line');
          }
          final body = find.text(
            ScreenCopy.addressShieldedOwnershipUnconfirmedBody('Account 0'),
          );
          final bodyParagraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: body, matching: find.byType(RichText)),
          );
          final theme = Theme.of(tester.element(body));
          expect(
            bodyParagraph.text.style!.fontSize,
            theme.textTheme.bodyMedium!.fontSize,
          );
          expect(bodyParagraph.textScaler.scale(1), scale);
          expect(titleParagraph.textScaler.scale(1), scale);
          expect(titleParagraph.text.style!.fontSize, greaterThanOrEqualTo(16));
          if (scale == 1) {
            expect(
              titleParagraph.text.style!.fontSize,
              theme.textTheme.headlineMedium!.fontSize,
            );
          }
          expect(tester.takeException(), isNull);
          await controller.close();
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('Orchard-only no-match stays truthfully unconfirmed', (
    tester,
  ) async {
    final controller = await _showVerification(
      tester,
      result: (id, handle) => _verification(
        id,
        handle,
        verdict: 'foreign',
        receiverMask: 1,
        orchardState: 'foreign',
        transparentState: 'absent',
      ),
      accountName: AccountDisplayName.fromLocalInput('Travel vault'),
    );

    expect(find.text(ScreenCopy.addressNotConfirmed), findsOneWidget);
    expect(
      find.text(
        ScreenCopy.addressShieldedOwnershipUnconfirmedBody('Travel vault'),
      ),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.addressNotFrom('Travel vault')), findsNothing);
    await controller.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'mixed mismatch keeps the strong warning when transparent ownership matches',
    (tester) async {
      final controller = await _showVerification(
        tester,
        result: (id, handle) => _verification(
          id,
          handle,
          verdict: 'mixedMismatch',
          receiverMask: 3,
          orchardState: 'foreign',
          transparentState: 'ownedReceive',
          searchLimit: 256,
        ),
        accountName: AccountDisplayName.fromLocalInput('Travel vault'),
      );

      expect(find.text(ScreenCopy.addressDoesNotFullyMatch), findsOneWidget);
      expect(
        find.text(ScreenCopy.addressMixedMismatchBody('Travel vault')),
        findsOneWidget,
      );
      expect(
        find.text(ScreenCopy.shieldedOption(ScreenCopy.notConfirmed)),
        findsOneWidget,
      );
      expect(
        find.text(ScreenCopy.publicOption(ScreenCopy.matchesThisAccount)),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.addressNotConfirmed), findsNothing);
      expect(
        find.text(
          ScreenCopy.addressShieldedOwnershipUnconfirmedBody('Travel vault'),
        ),
        findsNothing,
      );
      await controller.close();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final kind in ['P2PKH', 'P2SH']) {
    testWidgets('$kind is labelled as a transparent address, not TEX', (
      tester,
    ) async {
      final controller = await _showVerification(
        tester,
        result: (id, handle) => kind == 'P2PKH'
            ? _verification(
                id,
                handle,
                verdict: 'inconclusive',
                addressKind: kind,
                receiverMask: 2,
                orchardState: 'absent',
                transparentState: 'notFoundInWindow',
                searchLimit: 256,
              )
            : _verification(
                id,
                handle,
                verdict: 'unsupported',
                addressKind: kind,
                receiverMask: 8,
                orchardState: 'absent',
                transparentState: 'absent',
                unsupportedMask: 8,
              ),
      );

      expect(find.text(ScreenCopy.transparentAddress), findsOneWidget);
      expect(find.text(ScreenCopy.texAddress), findsNothing);
      await controller.close();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'verified address stays readable without exposing selection or clipboard actions',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final clipboardWrites = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboardWrites.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      const fixture = 'rotated_external';
      final address = addressFields(fixture)['address'] as String;
      final service = RecordingAddressService()
        ..onVerify = ((id, handle) async =>
            addressResult(id, handle, name: fixture));
      final controller = AddressController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: Future<void>.value,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await service.privacy.close();
      });
      await controller.start();
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(controller.operationId!, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AddressScreen(
            controller: controller,
            accountName: AccountDisplayName.defaultAccount0,
            onExit: controller.close,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      final fullAddress = _chunkedAddress(address);
      expect(fullAddress, findsOneWidget);
      await tester.scrollUntilVisible(
        fullAddress,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(fullAddress.hitTestable(), findsOneWidget);

      await tester.longPress(fullAddress);
      await tester.pumpAndSettle();

      for (final action in ['Copy', 'Select all', 'Share']) {
        expect(find.text(action), findsNothing);
      }
      expect(clipboardWrites, isEmpty);
      expect(find.byType(SelectableText), findsNothing);
      expect(fullAddress, findsOneWidget);
      final spoken = tester.getSemantics(fullAddress).label;
      expect(
        spoken,
        ScreenCopy.fullAddress(address),
        reason: 'Spoken grouping follows the complete visible address.',
      );
      expect(
        spoken,
        contains(VaultChunkedValue.groups(address).take(2).join(' ')),
      );
      final verification = controller.verification;
      await tester.scrollUntilVisible(
        find.text(ScreenCopy.addressCheckConfirms),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text(ScreenCopy.addressCheckConfirms));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.textContaining('It cannot verify your wallet app'),
        findsOneWidget,
      );
      expect(service.acknowledgements, isEmpty);
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: vaultControl(VaultSemanticIds.actionClose),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(controller.verification, same(verification));
      expect(service.acknowledgements, isEmpty);
      expect(clipboardWrites, isEmpty);
      semantics.dispose();
      expect(tester.takeException(), isNull);
      await controller.close();
      await tester.pumpAndSettle();
    },
  );

  for (final (width, inset) in [(390.0, 16.0), (320.0, 16.0)]) {
    testWidgets(
      'receive result cards share the decision dock gutter at $width wide',
      (tester) async {
        final controller = await _externalResult(
          tester,
          size: Size(width, width == 390 ? 844 : 568),
        );
        expect(find.text('Check receive address'), findsOneWidget);
        final edges = <String, double>{
          'address well': tester
              .getTopLeft(
                find
                    .ancestor(
                      of: find.text('Unified address'),
                      matching: find.byType(Container),
                    )
                    .first,
              )
              .dx,
          'decision dock': tester
              .getTopLeft(
                find.ancestor(
                  of: find.text('Hide and return home'),
                  matching: find.byType(FilledButton),
                ),
              )
              .dx,
        };
        for (final MapEntry(:key, :value) in edges.entries) {
          expect(value, closeTo(inset, 1), reason: key);
        }
        final scope = tester.widget<Text>(
          find.byKey(const ValueKey('address-account-network')),
        );
        expect(
          scope.textSpan!.toPlainText(),
          'Account 0 · ${signerNetworkState.signerNetworkLabel}',
        );
        expect(find.text('Orchard'), findsNothing);
        await controller.close();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'locked Home reuses the selected presentation ACK without a storage recheck',
    (tester) async {
      final native = CustodyObservationNative();
      final signer = VaultController(native);
      final service = RecordingAddressService();
      final unified = RecordingUnifiedScanService(selectionKind: 'address');
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      );
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: vault,
        accountService: RecordingAccountService(),
        sharedSpendService: RecordingSharedSpendService(),
        addressService: service,
        addressCameraService: RequestCamera(),
        unifiedScanService: unified,
        unifiedCameraService: RequestCamera(),
        waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await service.privacy.close();
        await unified.dispose();
      });
      await app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: app,
            cameraBuilder: (_, _) => const Text('Injected camera'),
          ),
        ),
      );
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Injected camera'), findsOneWidget);
      expect(service.verifications, isEmpty);
      unified.emitCandidate();
      await tester.pumpAndSettle();
      expect(find.text('Injected camera'), findsNothing);
      expect(find.text('Address check unavailable'), findsNothing);
      expect(find.text(_externalTitle), findsOneWidget);
      final result = app.addresses.verification!;
      expect(unified.presentationAcknowledgements, hasLength(1));
      vault.onInventory = () => Future.error(const NativeFailure('vault_busy'));
      await tester.scrollUntilVisible(
        find.text('Hide and return home'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.responseHideHome));
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);
      expect(result.isClosed, isTrue);
      expect(service.acknowledgements, [unified.session.id]);
      expect(service.retiring, isEmpty);
      expect(unified.presentationAcknowledgements, [
        (
          id: unified.session.id,
          handle: unified.selected.selectedHandle,
          selection: 'address',
        ),
      ]);
      expect(vault.inspections, 1);
    },
  );

  testWidgets(
    'address cleanup failure blocks Home and cannot refresh storage into an unlocked flow',
    (tester) async {
      final signer = VaultController(CustodyObservationNative()),
          service = RecordingAddressService();
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      );
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: vault,
        accountService: RecordingAccountService(),
        sharedSpendService: RecordingSharedSpendService(),
        addressService: service,
        addressCameraService: RequestCamera(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await service.privacy.close();
      });
      await app.refreshInventory();
      app.openAddressCheck();
      await app.addresses.start();
      service.onAcknowledge = (_) async =>
          throw const NativeFailure('vault_storage');
      await app.closeAddressCheck();
      await tester.pumpWidget(MaterialApp(home: ProductShell(controller: app)));
      await tester.pump();
      expect(app.stage, AppStage.storageBlocked);
      expect(vault.inspections, 1);
      expect(app.canAttemptRecovery, isFalse);
      expect(find.text('This step could not be closed safely'), findsOneWidget);
      expect(find.text('Check again'), findsNothing);
      expect(find.text('Review recovery steps'), findsOneWidget);
    },
  );
}
