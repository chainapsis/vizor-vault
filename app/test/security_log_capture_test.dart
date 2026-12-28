// Host-only Security log captures with synthetic rows; no device, custody or credential entry.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/settings/screens/security_log_screen.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'security_log_test.dart' show RecordingSecurityLog;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
    await loadMaterialSymbolsTestFont();
  });
  const session = '0100000000000000';
  WalletSelectionController.observe(session);
  final now = DateTime.now();
  final today =
      DateTime.utc(now.year, now.month, now.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
  final standard = [
    SecurityLogEvent(SecurityEventKind.failedUnlock, today, 255),
    SecurityLogEvent(SecurityEventKind.network, today, 254),
    SecurityLogEvent(SecurityEventKind.signed, today, 2),
    SecurityLogEvent(SecurityEventKind.phraseViewed, today - 1, 1),
    SecurityLogEvent(SecurityEventKind.settings, today - 1, 1),
    SecurityLogEvent(SecurityEventKind.ignored, today - 3, 1),
    SecurityLogEvent(SecurityEventKind.restored, today - 40, 1),
    SecurityLogEvent(SecurityEventKind.created, today - 80, 1),
  ];
  final passphraseAccount = [
    SecurityLogEvent(SecurityEventKind.signed, today, 3),
    SecurityLogEvent(SecurityEventKind.network, today, 1),
  ];

  for (final brightness in Brightness.values) {
    for (final (scenario, events, hidden) in [
      ('security-log-standard', standard, false),
      ('security-log-empty', <SecurityLogEvent>[], false),
      ('security-log-passphrase-account', passphraseAccount, true),
    ]) {
      testWidgets('capture $scenario ${brightness.name}', (tester) async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
              call,
            ) async {
              if (call.method == 'walletSelectionSession') {
                return {'version': 1, 'session': session};
              }
              throw MissingPluginException(call.method);
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(PlatformCapabilityClient.channel, null),
        );
        final log = RecordingSecurityLog()..events = events;
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: vault,
          passphraseService: PassphraseFake(sessions: vault.sessions)
            ..selected = hidden
                ? WalletContextKind.passphrase
                : WalletContextKind.base,
          securityLogService: log,
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        final viewport = (
          name: '390-${brightness.name}',
          size: const Size(390, 844),
          textScale: 1.0,
          brightness: brightness,
        );
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 2,
        );
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
              home: SecurityLogScreen(
                controller: app,
                session: app.securityLogSession!,
                epoch: app.walletPresentationEpoch,
                client: log,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SecurityLogEntry), findsNWidgets(events.length));
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: scenario,
          viewport: viewport,
          primaryControls: const [],
          devicePixelRatio: 2,
          evidence: const {
            'surface':
                'Flutter host rendering; native/GPU behavior not established',
            'rows': 'Synthetic kinds, days and counts',
          },
        );
      }, skip: const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isEmpty);
    }
  }
}
