import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_avatar_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';

import 'support/account_avatar_fakes.dart';
import 'support/visual_capture_helpers.dart';

const _capture = bool.fromEnvironment('R5_VIZOR_AVATAR_CAPTURE');
const _source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
const _directory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
final _records = <Map<String, Object?>>[];

void _validateCaptureTarget() {
  if (!_directory.startsWith('/') ||
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(_source)) {
    throw StateError(
      'Exact source and absolute capture directory are required',
    );
  }
  final head = Process.runSync('git', ['rev-parse', 'HEAD']);
  final clean = Process.runSync('git', ['diff', '--quiet', 'HEAD', '--']);
  if (head.exitCode != 0 ||
      head.stdout.toString().trim() != _source ||
      clean.exitCode != 0) {
    throw StateError('Capture source must match the clean current checkout');
  }
  final output = Directory(_directory);
  if (output.existsSync() && output.listSync().isNotEmpty) {
    throw StateError('Capture output must be empty');
  }
  output.createSync(recursive: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (_capture) {
      _validateCaptureTarget();
      await loadCaptureFonts();
    }
  });

  tearDownAll(() {
    if (_capture) {
      File('$_directory/manifest.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'schema': 'vizor-vault.r5-vizor-avatar-capture.v1',
          'source': _source,
          'syntheticOnly': true,
          'nativeRuntime': 'NOT_RUN',
          'scope': '15-choice profile picker at dense 320x568 200% light/dark',
          'ids': [
            '01',
            '02',
            '03',
            '04',
            '05',
            '06',
            '07',
            '08',
            '09',
            '10',
            '11',
            '12',
            '13',
            '14',
            '15',
          ],
          'entries': _records,
        }),
      );
    }
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      '15-choice picker is reachable at dense 200% ${brightness.name}',
      (t) async {
        configureCaptureViewport(
          t,
          (
            name: 'dense-${brightness.name}',
            size: const Size(320, 568),
            textScale: 2,
            brightness: brightness,
          ),
          safeArea: true,
          devicePixelRatio: 3,
        );
        final store = MemoryAvatarStore()..stored = AccountAvatar.profile01;
        final controller = AccountAvatarController(store, canUse: () => true);
        addTearDown(controller.dispose);
        await controller.load();
        final boundary = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(brightness),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    key: const ValueKey('avatar-host-open'),
                    onPressed: () =>
                        showAccountAvatarSheet(context, controller: controller),
                    child: const Text('Edit'),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.byKey(const ValueKey('avatar-host-open')));
        await t.pumpAndSettle();
        expect(find.byType(AccountAvatarPicker), findsOneWidget);
        for (final avatar in AccountAvatar.values) {
          expect(
            find.byKey(ValueKey('avatar-choice-${avatar.id}')),
            findsOneWidget,
          );
          expect(find.bySemanticsLabel(avatar.label), findsOneWidget);
        }
        expect(AccountAvatar.values, hasLength(15));

        final positions =
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.byType(Scrollable),
                )
                .evaluate()
                .map((element) => (element as StatefulElement).state)
                .whereType<ScrollableState>()
                .map((state) => state.position)
                .where(
                  (position) =>
                      axisDirectionToAxis(position.axisDirection) ==
                      Axis.vertical,
                )
                .toList()
              ..sort((a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent));
        final position = positions.first;
        final stride = math.max(16, position.viewportDimension * .9).toDouble();
        final offsets = <double>[0];
        for (
          var offset = stride;
          offset < position.maxScrollExtent;
          offset += stride
        ) {
          offsets.add(offset);
        }
        if (position.maxScrollExtent > .5) {
          if (position.maxScrollExtent - offsets.last <
              position.viewportDimension * .1) {
            offsets[offsets.length - 1] = position.maxScrollExtent;
          } else {
            offsets.add(position.maxScrollExtent);
          }
        }
        expect(offsets.length, lessThanOrEqualTo(6));

        final files = <String>[];
        for (var index = 0; index < offsets.length; index++) {
          position.jumpTo(offsets[index]);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          if (_capture) {
            await precacheVisibleImages(t);
            final name =
                'avatar-picker-dense-${brightness.name}-s${index + 1}.png';
            final renderer =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await t.runAsync(() async {
              final image = await renderer.toImage(pixelRatio: 3);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              image.dispose();
              File('$_directory/$name')
                  .writeAsBytesSync(bytes!.buffer.asUint8List());
            });
            files.add(name);
          }
        }
        await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
        await t.ensureVisible(find.byKey(const ValueKey('avatar-cancel')));
        expect(
          find.byKey(const ValueKey('avatar-save')).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('avatar-cancel')).hitTestable(),
          findsOneWidget,
        );
        expect(store.saves, 0);
        if (_capture) {
          _records.add({
            'profile': 'dense-${brightness.name}',
            'logicalSize': [320, 568],
            'textScale': 2,
            'dpr': 3,
            'offsets': offsets,
            'files': files,
          });
        }
      },
    );
  }
}
