import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/qr_frame.dart';
import 'package:haze/ui/qr_frame_player.dart';

void main() {
  testWidgets(
    'animated QR image keeps an exact frame label separate from text',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final frames = List.generate(
        3,
        (_) => QrFrame.fromNative({'size': 21, 'modules': '0' * (21 * 21)}),
      );
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 300),
                      child: QrFramePlayer(
                        frames: frames,
                        isClosed: () => false,
                        label: 'Signed response QR',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        void expectPosition(int index) {
          final label =
              'Signed response QR frame $index of 3. Scan with your wallet app.';
          expect(find.bySemanticsLabel(label), findsOneWidget);
          expect(find.bySemanticsLabel('Frame $index of 3'), findsOneWidget);
          final image = tester.getSemantics(find.bySemanticsLabel(label));
          final counter = tester.getSemantics(
            find.bySemanticsLabel('Frame $index of 3'),
          );
          expect(image.label, label);
          expect(counter.label, 'Frame $index of 3');
          expect(image.id, isNot(counter.id));
        }

        expectPosition(1);
        await tester.pump(const Duration(milliseconds: 500));
        expectPosition(2);
        await tester.tap(find.text('Pause QR'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expectPosition(2);
        await tester.tap(find.text('Next frame'));
        await tester.pump();
        expectPosition(3);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    },
  );
}
