import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/review.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/request_screen.dart';

import 'support/independent_batch_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final (name, path) in [
      ('Geist', 'assets/fonts/Geist-Regular.ttf'),
      ('Geist Mono', 'assets/fonts/GeistMono-Regular.ttf'),
      ('Young Serif', 'assets/fonts/YoungSerif-Regular.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
    ]) {
      await (FontLoader(name)..addFont(rootBundle.load(path))).load();
    }
  });

  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.dark),
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
  ]) {
    testWidgets(
      'renders complete independent batch at $size/$scale/$brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final review = IndependentBatchReview.fromNative(
          independentBatchReview(),
        );
        final captureKey = GlobalKey();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: RepaintBoundary(
              key: captureKey,
              child: Scaffold(
                appBar: AppBar(title: const Text('Review batch')),
                body: SafeArea(
                  child: ListView(
                    key: const ValueKey('batch-review-scroll'),
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                    children: [
                      IndependentBatchPaymentReview(
                        review: review,
                        sectionKeys: List.generate(
                          review.items.length + 2,
                          (index) => ValueKey('batch-section-$index'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Batch total'), findsOneWidget);
        expect(find.text('0.00650000 ZEC'), findsNWidgets(2));
        expect(find.text('3 independent transactions'), findsNWidgets(2));
        expect(find.text('0.00030000 ZEC'), findsOneWidget);
        expect(find.text('0.00680000 ZEC'), findsOneWidget);
        expect(find.text('Ironwood'), findsNWidgets(3));
        expect(find.text('Approve and sign'), findsNothing);
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          captureKey,
          'independent-batch-review-${size.width.toInt()}-$scale-${brightness.name}.png',
        );

        for (final item in review.items) {
          final title = find.text('Transaction ${item.index + 1}');
          await _ensureVisible(tester, title);
          expect(title, findsOneWidget);
          final address = find.text(item.external['address'] as String);
          await _ensureVisible(tester, address);
          expect(address, findsOneWidget);
          expect(
            find.text(formatZat(item.recipientZat), skipOffstage: false),
            findsWidgets,
          );
        }

        final lastTransaction = find.text('Transaction 3');
        await _ensureVisible(tester, lastTransaction);
        final inputOwnership = find.text('Input ownership').last;
        await _ensureVisible(tester, inputOwnership);
        await tester.tap(inputOwnership);
        await tester.pumpAndSettle();
        expect(
          find.text('Inputs from this account', skipOffstage: false),
          findsWidgets,
        );
        expect(find.text('0.01000000 ZEC', skipOffstage: false), findsWidgets);

        final batchDetails = find.text('Batch details');
        await _ensureVisible(tester, batchDetails);
        expect(batchDetails, findsOneWidget);
        expect(
          find.text(
            'These transactions are separate. Signing the batch does not make their broadcast or confirmation atomic. This offline signer cannot check the current chain height or whether inputs remain unspent.',
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(find.text('Approve and sign'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }
}

Future<void> _ensureVisible(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(
    tester.element(finder),
    alignment: 0.5,
    duration: Duration.zero,
  );
  await tester.pump();
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey captureKey,
  String filename,
) async {
  final boundary =
      captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final destination = File('../artifacts/flutter-captures/$filename');
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
