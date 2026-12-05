import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';

Future<void> paintPending(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

bool pointerHitsCredential(WidgetTester tester, Offset point) {
  final form = tester
      .element(find.byType(CredentialRouteForm))
      .findRenderObject();
  return tester.hitTestOnBinding(point).path.any((entry) {
    Object? target = entry.target;
    while (target is RenderObject) {
      if (identical(target, form)) return true;
      target = target.parent;
    }
    return false;
  });
}

List<SemanticsData> pendingSemantics(WidgetTester tester) {
  final result = <SemanticsData>[];
  void visit(SemanticsNode node) {
    result.add(node.getSemanticsData());
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester
        .renderObject(find.byType(Scaffold).first)
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!,
  );
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} pending Restore excludes credential interaction then restores fresh Need',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(375, 812);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final semantics = tester.ensureSemantics();
        try {
          final native = CredentialOperationActor();
          final credentials = CredentialRouteController(native);
          final pending = Completer<CredentialStep>();
          native.onSubmit = (_, _) => pending.future;
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            credentials.dispose();
            await native.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: CredentialRoutePresenter(
                credentials: credentials,
                child: const Scaffold(body: Text('Public route')),
              ),
            ),
          );
          final operation = 'a' * 64;
          final running = credentials.run(
            operation,
            CredentialFlow.setupRestore,
            () async => native.need(operation, purpose: CredentialPurpose.set),
          );
          await paintPending(tester);
          final screen = find.bySemanticsIdentifier(
            VaultSemanticIds.screenCredential,
          );
          final key = find.bySemanticsIdentifier(
            VaultSemanticIds.credentialPinKeys[1],
          );
          expect(screen, findsOneWidget);
          expect(tester.getSemantics(key).getSemanticsData().label, '1');
          final point = tester.getCenter(find.text('1'));
          expect(pointerHitsCredential(tester, point), isTrue);
          final focus = tester
              .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
              .focusNode!;
          expect(focus.canRequestFocus, isTrue);

          final submitted = credentials.submit(
            SecretPayload.pin(
              Uint8List.fromList([0x30, 0x31, 0x32, 0x33, 0x34, 0x35]),
            ),
          );
          await paintPending(tester);
          expect(credentials.phase, CredentialRoutePhase.checking);
          expect(native.comparisons, 1);
          expect(find.byType(CredentialRouteForm), findsOneWidget);
          expect(
            pendingSemantics(tester).where(
              (node) => node.identifier == VaultSemanticIds.screenCredential,
            ),
            isEmpty,
          );
          for (final identifier in VaultSemanticIds.credentialPinKeys) {
            expect(
              pendingSemantics(tester)
                  .where((node) => node.identifier == identifier),
              isEmpty,
            );
          }
          expect(
            pendingSemantics(tester)
                .where((node) => node.label == 'Public route'),
            isEmpty,
          );
          expect(pointerHitsCredential(tester, point), isFalse);
          expect(focus.canRequestFocus, isFalse);
          focus.requestFocus();
          await tester.pump();
          expect(focus.hasFocus, isFalse);
          await tester.tapAt(point);
          await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
          await tester.pump();
          expect(native.comparisons, 1);
          expect(native.revokes, 0);

          pending.complete(
            native.need(operation, purpose: CredentialPurpose.set),
          );
          await submitted;
          await paintPending(tester);
          expect(credentials.phase, CredentialRoutePhase.active);
          expect(screen, findsOneWidget);
          expect(tester.getSemantics(key).getSemanticsData().label, '1');
          expect(
            tester
                .getSemantics(key)
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isTrue,
          );
          expect(pointerHitsCredential(tester, point), isTrue);
          final restored = tester
              .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
              .focusNode!;
          expect(restored.canRequestFocus, isTrue);
          restored.requestFocus();
          await tester.pump();
          expect(restored.hasFocus, isTrue);
          await credentials.revoke(operation);
          await running;
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
