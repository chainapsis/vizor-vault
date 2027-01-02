import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/address_check/state/address_controller.dart';
import 'package:vizor_vault/features/address_check/screens/address_screen.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show AddressBlock, DetailRow, FoldableAddress;
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_layout_expectations.dart';

import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/address_fakes.dart';
import 'support/receive_address_fixture.dart';

import 'support/design_capture.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';
import 'support/passphrase_fakes.dart';

const _externalTitle = 'This address belongs to Vault 1';

Finder _fullAddress(String address) => find.byWidgetPredicate(
  (widget) => widget is AddressBlock && widget.address == address,
);

AddressVerification _verification(
  String id,
  String handle, {
  String verdict = 'ownedReceive',
  String addressKind = 'UA',
  int receiverMask = 1,
  String orchardState = 'ownedReceive',
  String? orchardKeys,
  String saplingState = 'absent',
  String transparentState = 'absent',
  int unsupportedMask = 0,
  int searchLimit = 0,
  String? detectedNetwork,
  String? address,
}) => AddressVerification.fromReply(
  {
    'version': 3,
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
      // The default fixture address comes from the canonical UFVK keys, and
      // only the switched key owns a hybrid one.
      'orchardKeys':
          orchardKeys ??
          (!const {'ownedReceive', 'ownedChange'}.contains(orchardState)
              ? 'absent'
              : receiverMask == 0x40
              ? 'switched'
              : 'legacy'),
      'saplingState': saplingState,
      'transparentState': transparentState,
      'unsupportedMask': unsupportedMask,
      'searchLimit': searchLimit,
      'address': address ?? addressFields()['address'],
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
  GlobalKey? boundaryKey,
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
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(brightness),
      home: RepaintBoundary(
        key: boundaryKey,
        child: AddressScreen(
          controller: controller,
          walletName: accountName.customLabel ?? 'Vault 1',
          onExit: controller.close,
        ),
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
        walletName: accountName.customLabel ?? 'Vault 1',
        onExit: controller.close,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final (network, prefix) in [(1, 'mainnet_'), (2, '')]) {
    testWidgets(
      'hybrid address shows the complete receiver on network $network',
      (tester) async {
        final fixture = jsonDecode(
          File('../fixtures/app/nu9/${prefix}hybrid_payment.json')
              .readAsStringSync(),
        );
        final address = fixture['content']['payment']['address'] as String;
        AddressVerification result(String id, String handle) =>
            _verification(id, handle, receiverMask: 0x40, address: address);
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final initial = signerNetworkState.network;
        Future<void> select(int network) async {
          messenger.setMockMethodCallHandler(
            channel,
            (_) async => {
              'version': 1,
              'network': network,
              'epoch': signerNetworkState.epoch + 1,
            },
          );
          await verifyNativeSignerNetwork();
        }

        addTearDown(() async {
          await select(initial);
          messenger.setMockMethodCallHandler(channel, null);
        });
        await select(3 - network);
        expect(() => result('scan', 'handle'), throwsA(isA<NativeFailure>()));
        final detected = network == 1 ? 'mainnet' : 'testnet';
        expect(
          () => _verification(
            'scan',
            'handle',
            receiverMask: 0x40,
            address: address,
            detectedNetwork: detected,
          ),
          throwsA(isA<NativeFailure>()),
        );
        expect(
          _verification(
            'scan',
            'handle',
            receiverMask: 0x40,
            address: address,
            detectedNetwork: detected,
            verdict: 'wrongNetwork',
            orchardState: 'notChecked',
          ).verdict,
          AddressVerdict.wrongNetwork,
        );
        await select(network);
        expect(
          () => _verification('scan', 'handle', address: address),
          throwsA(isA<NativeFailure>()),
        );
        expect(
          () => _verification(
            'scan',
            'handle',
            receiverMask: 0x40,
            address: address.substring(1),
          ),
          throwsA(isA<NativeFailure>()),
        );
        // Only the switched key can own a hybrid receiver.
        expect(
          () => _verification(
            'scan',
            'handle',
            receiverMask: 0x40,
            address: address,
            orchardKeys: 'legacy',
          ),
          throwsA(isA<NativeFailure>()),
        );
        final viewport = captureViewports[1];
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        await _showVerification(tester, result: result, boundaryKey: boundary);
        final type = tester
            .widgetList<DetailRow>(find.byType(DetailRow))
            .singleWhere((row) => row.label == ScreenCopy.addressResultType);
        expect(type.value, 'Shielded · Hybrid');
        // A hybrid address is shielded: the shielded sign and no warning ink.
        expect((type.valueLeading! as PoolIcon).shielded, isTrue);
        expect(type.valueColor, isNull);
        // It opens as its two ends, with the Type row on the first screen.
        expect(_fullAddress(address), findsNothing);
        expect(find.text(FoldableAddress.summary(address)), findsOneWidget);
        expect(find.text('Shielded · Hybrid').hitTestable(), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'hybrid-address-$network',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
        await tester.tap(find.text(ScreenCopy.showFullAddress));
        await tester.pumpAndSettle();
        expect(_fullAddress(address), findsOneWidget);
        expect(find.text(address), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'hybrid-address-$network-full',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
        await tester.ensureVisible(find.text('Shielded · Hybrid'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'hybrid verification distinguishes the scan window and internal change',
    (tester) async {
      final window = jsonDecode(
        File('../fixtures/native-vault/hybrid-scan-window.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      AddressVerification result(
        String id,
        String handle,
        String verdict,
        String state, {
        String index = '256',
      }) => _verification(
        id,
        handle,
        receiverMask: 0x40,
        address: window[index] as String,
        verdict: verdict,
        orchardState: state,
      );
      // The addresses are checked against their indices in Rust. Only the
      // verdict and component state cross the ABI alongside the address.
      for (final index in ['0', '255']) {
        expect(
          result(
            'scan',
            'handle',
            'ownedReceive',
            'ownedReceive',
            index: index,
          ).verdict,
          AddressVerdict.ownedReceive,
        );
      }
      for (final index in ['256', '1000']) {
        expect(
          result(
            'scan',
            'handle',
            'inconclusive',
            'notFoundInWindow',
            index: index,
          ).verdict,
          AddressVerdict.inconclusive,
        );
      }
      expect(
        result(
          'scan',
          'handle',
          'ownedChange',
          'ownedChange',
          index: 'internal',
        ).verdict,
        AddressVerdict.ownedChange,
      );
      expect(
        () => result(
          'scan',
          'handle',
          'ownedReceive',
          'ownedChange',
          index: 'internal',
        ),
        throwsA(isA<NativeFailure>()),
      );
      for (final state in ['ownedReceive', 'ownedChange', 'foreign']) {
        expect(
          () => result('scan', 'handle', 'inconclusive', state),
          throwsA(isA<NativeFailure>()),
        );
      }
      expect(
        () => result('scan', 'handle', 'ownedReceive', 'notFoundInWindow'),
        throwsA(isA<NativeFailure>()),
      );
      await _showVerification(
        tester,
        result: (id, handle) =>
            result(id, handle, 'inconclusive', 'notFoundInWindow'),
      );
      expect(find.text(ScreenCopy.addressNotConfirmed), findsOneWidget);
      expect(
        find.text(ScreenCopy.addressHybridInconclusiveBody),
        findsOneWidget,
      );
      expect(find.textContaining('public option'), findsNothing);
    },
  );

  // The Type row names an owned address from the one label table. Shielded
  // funds on new keys and standard transparent ones carry no qualifier.
  for (final (name, build, label, shielded)
      in <(String, AddressVerification Function(String, String), String, bool)>[
        (
          'new shielded keys',
          (id, handle) => _verification(id, handle, orchardKeys: 'switched'),
          'Shielded',
          true,
        ),
        (
          'old shielded keys',
          (id, handle) => _verification(id, handle, orchardKeys: 'legacy'),
          'Shielded · old keys',
          true,
        ),
        (
          'standard transparent',
          (id, handle) => _verification(
            id,
            handle,
            addressKind: 'P2PKH',
            receiverMask: 2,
            orchardState: 'absent',
            transparentState: 'ownedReceive',
            searchLimit: 256,
            address: 'tmSyntheticPresentationAddressAAAAAA',
          ),
          'Transparent',
          false,
        ),
        (
          'post-quantum transparent',
          (id, handle) => _verification(
            id,
            handle,
            receiverMask: 0x20,
            orchardState: 'absent',
            transparentState: 'ownedReceive',
            address: postQuantumAddressFixture(),
          ),
          'Transparent · Post-quantum',
          false,
        ),
      ]) {
    testWidgets('owned address with $name is typed "$label"', (tester) async {
      await _showVerification(tester, result: build);
      expect(find.text(_externalTitle), findsOneWidget);
      final type = tester
          .widgetList<DetailRow>(find.byType(DetailRow))
          .singleWhere((row) => row.label == ScreenCopy.addressResultType);
      expect(type.value, label);
      // Every transparent kind shares the transparent sign and warning ink.
      expect((type.valueLeading! as PoolIcon).shielded, shielded);
      final colors = tester.element(find.byType(AddressScreen)).colors;
      expect(type.valueColor, shielded ? isNull : colors.warnInk);
      // An owned address has nothing to add under its title.
      final heading = find.ancestor(
        of: find.text(_externalTitle),
        matching: find.byType(Column),
      );
      expect(
        find.descendant(of: heading.first, matching: find.byType(Text)),
        findsOneWidget,
      );
      for (final disclosure in ['Public on chain', 'new shielded address']) {
        expect(find.textContaining(disclosure), findsNothing);
      }
    });
  }

  testWidgets('an unconfirmed shielded address names no key generation', (
    tester,
  ) async {
    await _showVerification(
      tester,
      result: (id, handle) => addressResult(id, handle, name: 'other_account'),
    );
    expect(find.text(ScreenCopy.addressNotConfirmed), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(find.textContaining('old keys'), findsNothing);
  });

  for (final hasReason in [false, true]) {
    testWidgets(
      'unavailable address shows its reason and one bottom exit reason=$hasReason',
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
                walletName: 'Vault 1',
                onExit: controller.close,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final body = hasReason
              ? controllerMessageText(controller.message!)
              : ScreenCopy.scanAddressAgain;
          expect(find.text(body), findsOneWidget);
          final result = tester.widget<ResultScaffold>(
            find.byType(ResultScaffold),
          );
          final action = find.byWidget(result.actions.single);
          final frame = tester.getRect(find.byType(Scaffold));
          expect(frame.width, 680);
          expect(tester.getTopLeft(action).dx, frame.left + 24);
          expect(
            tester.widget<Text>(find.text(body)).textAlign,
            TextAlign.center,
          );
          if (hasReason) {
            expect(find.text(ScreenCopy.scanAddressAgain), findsNothing);
          }
          expect(
            find.byKey(const ValueKey('address-account-network')),
            findsNothing,
          );
          expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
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

  for (final (name, title) in [
    ('rotated_external', _externalTitle),
    ('internal_change', ScreenCopy.changeAddress),
    ('other_account', ScreenCopy.addressNotConfirmed),
  ]) {
    testWidgets('$name verdict and Done move together across the hinge', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800);
      addTearDown(tester.view.reset);
      final controller = await _showVerification(
        tester,
        result: (id, handle) => addressResult(id, handle, name: name),
      );
      final result = controller.verification!;
      final address = _fullAddress(result.address);
      final done = vaultControl(VaultSemanticIds.responseHideHome);
      for (final (x, left, right) in [
        (420.0, 0.0, 420.0),
        (360.0, 384.0, 864.0),
      ]) {
        tester.view.displayFeatures = [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(x, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
        await tester.pumpAndSettle();
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        expect(controller.verification, same(result));
        for (final target in [find.text(title), address, done]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(left));
          expect(rect.right, lessThanOrEqualTo(right));
        }
        expect(done.hitTestable(), findsOneWidget);
      }
      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(controller.verification, isNull);
      expect(result.isClosed, isTrue);
    });
  }

  testWidgets('receive result uses the shared local account display name', (
    tester,
  ) async {
    final controller = await _externalResult(
      tester,
      size: const Size(390, 844),
      accountName: AccountDisplayName.fromLocalInput('Travel vault'),
    );

    expect(find.byKey(const ValueKey('address-account-network')), findsNothing);
    expect(find.text(ScreenCopy.checkReceiveAddress), findsNothing);
    expect(find.text('This address belongs to Travel vault'), findsOneWidget);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.actionClose),
      findsNothing,
      reason: 'The completed result exits only through its bottom Done action.',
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
          final viewportHeight = scale == 1 ? 852.0 : 740.0;
          final viewport = (
            name: scale == 1 ? '393-${theme.name}' : '320-200-${theme.name}',
            size: Size(scale == 1 ? 393 : 320, viewportHeight),
            textScale: scale,
            brightness: theme,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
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
              home: RepaintBoundary(
                key: boundary,
                child: AddressScreen(
                  controller: controller,
                  walletName: 'Vault 1',
                  onExit: controller.close,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final heading = find.text(title);
          expect(heading, findsOneWidget);
          final fade = find.byKey(const ValueKey('scroll-bottom-fade'));
          final actionDock = find.byKey(
            const ValueKey('address-result-decision-dock'),
          );
          final clearBottom = tester
              .getTopLeft(fade.evaluate().isEmpty ? actionDock : fade)
              .dy;
          expect(
            tester.getBottomLeft(heading).dy,
            lessThanOrEqualTo(clearBottom),
            reason: 'The complete result heading must be readable before scrolling.',
          );
          if (name == 'rotated_external') {
            // The title stops growing at 1.5x, so the address it names shows
            // at least two lines before any scrolling.
            final block = find.byType(AddressBlock);
            expect(
              tester.getTopLeft(block).dy + 2 * 24 * scale,
              lessThan(clearBottom),
            );
            expect(
              tester.widget<Text>(heading).textScaler!.scale(10),
              scale == 1 ? 10 : 15,
            );
          }
          expect(
            find.byKey(const ValueKey('address-account-network')),
            findsNothing,
          );
          expect(find.text(ScreenCopy.checkReceiveAddress), findsNothing);
          if (name != 'rotated_external') {
            expect(find.text(_externalTitle), findsNothing);
          }
          if (name == 'other_account') {
            expect(
              find.text(
                ScreenCopy.addressShieldedOwnershipUnconfirmedBody('Vault 1'),
              ),
              findsOneWidget,
            );
            expect(find.text(ScreenCopy.addressNotFromVault), findsNothing);
          }
          expect(tester.takeException(), isNull);
          final dock = find.byKey(
            const ValueKey('address-result-decision-dock'),
          );
          {
            expect(dock, findsOneWidget);
            final decision = find.text(ScreenCopy.done).hitTestable();
            expect(decision, findsOneWidget);
            final buttonRect = tester.getRect(
              vaultControl(VaultSemanticIds.responseHideHome),
            );
            expect(buttonRect.bottom, lessThanOrEqualTo(viewportHeight - 34));
            final fade = find.byKey(const ValueKey('scroll-bottom-fade'));
            if (fade.evaluate().isNotEmpty) {
              expect(tester.getRect(fade).overlaps(buttonRect), isFalse);
            }
          }
          if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'address-$name',
              viewport: viewport,
              primaryControls: const [ScreenCopy.done],
            );
          }
          final fullAddress = _fullAddress(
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
            find.text(ScreenCopy.done).hitTestable(),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          final clearDecision = tester.getRect(
            vaultControl(VaultSemanticIds.responseHideHome),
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
        'address outcome retains capped headings, full body scale and complete values at $scale ${brightness.name}',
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
          final result = tester.widget<ResultScaffold>(
            find.byType(ResultScaffold),
          );
          expect(
            tester.getTopLeft(find.byWidget(result.actions.single)).dx,
            24,
          );
          final address = find.byType(AddressBlock);
          expect(address, findsOneWidget);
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
            ScreenCopy.addressShieldedOwnershipUnconfirmedBody('Vault 1'),
          );
          final bodyParagraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: body, matching: find.byType(RichText)),
          );
          final roles = tester.element(body).type;
          expect(bodyParagraph.text.style!.fontSize, roles.lead.fontSize);
          expect(
            tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
            ResultTone.warn,
          );
          expect(tester.widget<ResultBadge>(find.byType(ResultBadge)).size, 72);
          expect(find.byType(AddressBlock), findsOneWidget);
          expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
          expect(bodyParagraph.textScaler.scale(1), scale);
          expect(titleParagraph.textScaler.scale(1), scale > 1.5 ? 1.5 : scale);
          expect(titleParagraph.text.style!.fontSize, greaterThanOrEqualTo(16));
          if (scale == 1) {
            expect(titleParagraph.text.style!.fontSize, roles.title.fontSize);
          }
          expect(tester.takeException(), isNull);
          await controller.close();
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  for (final viewport in remainingScreenViewports.where(
    (item) => !item.name.startsWith('375'),
  )) {
    testWidgets('verified Sapling receiving address ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final fixture = independentNativeReview('sapling-consolidation.json')
          .review;
      final address =
          (fixture['content']['members'][0]['review']['outputs'] as List)
                  .singleWhere(
                    (output) => output['role'] == 'owned_external_payment',
                  )['address']
              as String;
      final boundary = GlobalKey();
      final controller = await _showVerification(
        tester,
        result: (id, handle) => _verification(
          id,
          handle,
          addressKind: 'Sapling',
          receiverMask: 4,
          orchardState: 'absent',
          saplingState: 'ownedReceive',
          address: address,
        ),
        brightness: viewport.brightness,
        boundaryKey: boundary,
      );
      expect(find.text(_externalTitle), findsOneWidget);
      // Sapling keys are never the upgraded ones.
      expect(find.text(ScreenCopy.shieldedOldKeysKind), findsOneWidget);
      expect(_fullAddress(address), findsOneWidget);
      expect(find.text(ScreenCopy.addressNotConfirmed), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'sapling-address-confirmed',
        viewport: viewport,
        primaryControls: const [ScreenCopy.done],
        evidence: const {
          'fixture': 'independent-native-reviews/sapling-consolidation.json',
        },
      );
      await tester.tap(vaultControl(VaultSemanticIds.responseHideHome));
      await tester.pumpAndSettle();
      expect(controller.verification, isNull);
    });
  }

  testWidgets(
    'proven foreign Sapling result uses the purple exclusion verdict',
    (tester) async {
      final controller = await _showVerification(
        tester,
        result: (id, handle) => _verification(
          id,
          handle,
          verdict: 'foreign',
          addressKind: 'Sapling',
          receiverMask: 4,
          orchardState: 'absent',
          saplingState: 'foreign',
        ),
      );
      expect(find.text(ScreenCopy.addressNotFromVault), findsOneWidget);
      expect(
        find.text(ScreenCopy.doNotReceiveAtForeignAddress),
        findsOneWidget,
      );
      final badge = tester.widget<ResultBadge>(find.byType(ResultBadge));
      expect(badge.tone, ResultTone.danger);
      expect(badge.size, 72);
      final badgeFinder = find.byType(ResultBadge);
      final title = find.text(ScreenCopy.addressNotFromVault);
      final guidance = find.text(ScreenCopy.doNotReceiveAtForeignAddress);
      expect(
        tester.getTopLeft(title).dy - tester.getBottomLeft(badgeFinder).dy,
        24,
      );
      expect(
        tester.getTopLeft(guidance).dy - tester.getBottomLeft(title).dy,
        20,
      );
      final style = tester.widget<Text>(guidance).style!;
      expect(style.fontSize, 20);
      expect(style.height, 26 / 20);
      expect(style.color, tester.element(guidance).colors.ink);
      expect(find.byType(AddressBlock), findsOneWidget);
      expect(find.text(ScreenCopy.addressNotConfirmed), findsNothing);
      await controller.close();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    expect(find.text(ScreenCopy.addressNotFromVault), findsNothing);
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
        find.widgetWithText(VaultFactRow, ScreenCopy.unifiedAddress),
        findsOneWidget,
      );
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

      expect(find.text('Transparent'), findsOneWidget);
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
            walletName: 'Vault 1',
            onExit: controller.close,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      final fullAddress = _fullAddress(address);
      expect(fullAddress, findsOneWidget);
      await tester.scrollUntilVisible(
        fullAddress,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(fullAddress.hitTestable(), findsOneWidget);
      expectAddressLayout(tester, fullAddress);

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
        reason: 'The spoken address is the complete visible address.',
      );
      expect(spoken, endsWith(address));
      final verification = controller.verification;
      expect(find.text('What this check confirms'), findsNothing);
      expect(find.textContaining('Checked the first 256'), findsNothing);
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

  for (final width in [390.0, 320.0, 1024.0]) {
    // The 24-point gutter starts inside the centered 680-point task frame.
    final inset = (width - 680).clamp(0.0, double.infinity) / 2 + 24;
    testWidgets(
      'receive result cards share the decision dock gutter at $width wide',
      (tester) async {
        final controller = await _externalResult(
          tester,
          size: Size(
            width,
            width == 1024
                ? 1366
                : width == 390
                ? 844
                : 568,
          ),
        );
        expect(find.text(ScreenCopy.checkReceiveAddress), findsNothing);
        expect(
          tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
          ResultTone.ok,
        );
        final edges = <String, double>{
          'address well': tester
              .getTopLeft(find.byKey(const ValueKey('address-verified-facts')))
              .dx,
          'decision dock': tester
              .getTopLeft(vaultControl(VaultSemanticIds.responseHideHome))
              .dx,
        };
        for (final MapEntry(:key, :value) in edges.entries) {
          expect(value, closeTo(inset, 1), reason: key);
        }
        expect(
          find.byKey(const ValueKey('address-account-network')),
          findsNothing,
        );
        // The public vector comes from the canonical UFVK keys.
        expect(find.text(ScreenCopy.shieldedOldKeysKind), findsOneWidget);
        expect(find.text('Vault 1'), findsOneWidget);
        expect(find.text('Orchard'), findsNothing);
        final badge = find.byType(ResultBadge);
        final title = find.text(_externalTitle);
        final card = find.byKey(const ValueKey('address-verified-facts'));
        expect(
          tester.getTopLeft(badge).dy -
              tester.getBottomLeft(find.byType(AppBar)).dy,
          32,
        );
        expect(
          tester.getTopLeft(title).dy - tester.getBottomLeft(badge).dy,
          24,
        );
        expect(tester.getTopLeft(card).dy - tester.getBottomLeft(title).dy, 28);
        expect(
          tester
              .widget<Text>(find.text(ScreenCopy.shieldedOldKeysKind))
              .style!
              .fontSize,
          16,
        );
        await controller.close();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final scenario in [
    'owned',
    'foreign',
    'unconfirmed',
    'failure',
    'cancel',
    'back',
    'inactive',
  ]) {
    testWidgets(
      'locked Home checks inline then handles $scenario without a storage recheck',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final native = CustodyObservationNative();
        final signer = VaultController(native);
        final gate = Completer<AddressVerification>();
        final service = RecordingAddressService()
          ..onVerify = (_, _) => gate.future;
        final unified = RecordingUnifiedScanService(selectionKind: 'address');
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(sessions: vault.sessions),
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
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 801));
        await tester.pump();
        expect(find.text('Injected camera'), findsOneWidget);
        expect(service.verifications, isEmpty);
        final visibleWalletName = app.homeWalletName;
        final scanner = tester.element(find.byType(UnifiedScanScreen));
        unified.emitCandidate();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 850));
        expect(tester.element(find.byType(UnifiedScanScreen)), same(scanner));
        expect(find.byType(AddressScreen), findsNothing);
        expect(find.text('Injected camera'), findsNothing);
        expect(find.text(ScreenCopy.checkingAddress), findsOneWidget);
        expect(
          find.text(
            '$visibleWalletName · ${signerNetworkState.signerNetworkLabel}',
          ),
          findsOneWidget,
        );
        expect(find.text(ScreenCopy.addressQrOnly), findsNothing);
        expect(
          tester
              .widget<SharedScanViewport>(find.byType(SharedScanViewport))
              .torchEnabled,
          isFalse,
        );
        expect(unified.presentationAcknowledgements, isEmpty);
        final id = unified.session.id;
        final handle = unified.selected.selectedHandle;
        expect(service.verifications, [id]);
        if (scenario == 'inactive') {
          app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          expect(find.text(ScreenCopy.addressHidden), findsOneWidget);
          expect(find.text(ScreenCopy.checkingAddress), findsNothing);
          expect(find.text('Injected camera'), findsNothing);
          final lateResult = addressResult(id, handle);
          gate.complete(lateResult);
          await tester.pumpAndSettle();
          app.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(lateResult.isClosed, isTrue);
          expect(app.addresses.verification, isNull);
          expect(find.text('Injected camera'), findsNothing);
          expect(service.acknowledgements, [id]);
          return;
        }
        if (scenario == 'cancel' || scenario == 'back') {
          if (scenario == 'cancel') {
            await tester.tap(vaultControl(VaultSemanticIds.actionCancel));
          } else {
            await tester.binding.handlePopRoute();
            await tester.pump();
            expect(app.stage, AppStage.addressCheck);
            expect(service.cancellations, isEmpty);
            await tester.tap(vaultControl(VaultSemanticIds.actionCancel));
          }
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.shell);
          final lateResult = addressResult(id, handle);
          gate.complete(lateResult);
          await tester.pumpAndSettle();
          expect(lateResult.isClosed, isTrue);
          expect(app.addresses.verification, isNull);
          expect(find.byType(AddressScreen), findsNothing);
          expect(service.cancellations, [id]);
          expect(service.acknowledgements, [id]);
          expect(unified.presentationAcknowledgements, hasLength(1));
          return;
        }
        if (scenario == 'failure') {
          gate.completeError(const NativeFailure('vault_denied'));
          await tester.pumpAndSettle();
          expect(find.byType(UnifiedScanScreen), findsNothing);
          expect(find.text(ScreenCopy.addressCheckUnavailable), findsOneWidget);
          await tester.tap(vaultControl(VaultSemanticIds.actionPageClose));
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.shell);
          expect(unified.presentationAcknowledgements, hasLength(1));
          return;
        }
        gate.complete(switch (scenario) {
          'foreign' => _verification(
            id,
            handle,
            verdict: 'foreign',
            addressKind: 'Sapling',
            receiverMask: 4,
            orchardState: 'absent',
            saplingState: 'foreign',
          ),
          'unconfirmed' => addressResult(id, handle, name: 'other_account'),
          _ => addressResult(id, handle),
        });
        await tester.pumpAndSettle();
        expect(find.byType(UnifiedScanScreen), findsNothing);
        expect(find.byType(AddressScreen), findsOneWidget);
        expect(find.text(ScreenCopy.addressCheckUnavailable), findsNothing);
        expect(
          find.text(switch (scenario) {
            'foreign' => ScreenCopy.addressNotFromVault,
            'unconfirmed' => ScreenCopy.addressNotConfirmed,
            _ => ScreenCopy.addressBelongsTo(visibleWalletName),
          }),
          findsOneWidget,
        );
        final result = app.addresses.verification!;
        expect(unified.presentationAcknowledgements, hasLength(1));
        vault.onInventory = () =>
            Future.error(const NativeFailure('vault_busy'));
        await tester.scrollUntilVisible(
          find.text(ScreenCopy.done),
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
  }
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
        passphraseService: PassphraseFake(sessions: vault.sessions),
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
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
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
