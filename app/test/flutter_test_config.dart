import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';
import 'package:vizor_vault/core/design/widgets/ascii_field.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/material_symbols_test_font.dart';
import 'support/account_display_native_fake.dart';

import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';

import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';
import 'package:vizor_vault/features/home/widgets/lock_skeleton.dart';
import 'package:vizor_vault/features/home/widgets/key_lane.dart';

/// Existing presentation fixtures describe Testnet, after a native activation.
/// This host-only precondition neither changes the app's Mainnet startup nor
/// authenticates custody. Runtime-network tests explicitly exercise both states;
/// native tests verify the real cold-process default and activation boundary.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    if (call.method != 'networkState' || call.arguments != null) {
      throw MissingPluginException();
    }
    return {'version': 1, 'network': 2, 'epoch': 2};
  });
  await verifyNativeSignerNetwork();
  binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  // Unrelated fixtures start with a successful named-base projection. A test's
  // own handler replaces this outright, including explicit refusal/hidden cases.
  setUp(installDefaultAccountDisplayNativeFake);
  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );
  // App startup now waits for this public installation preference as well as
  // native presentation readiness. Unrelated host fixtures follow the system
  // theme and model an installation that explicitly opted out of PIN
  // shuffling and the Vault password keyboard, whose fresh-install default is
  // on, so their key and text-entry helpers keep a fixed layout and a system
  // text client. pin_shuffle_test, unlock_options_test and
  // credential_retry_presentation_test replace this channel to cover the
  // default-on paths; other appearance-specific tests do the same or inject
  // their own client.
  binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('com.keplr.vizor.vault/app_appearance'),
    (call) async {
      if (call.method == 'pinShuffleRead' ||
          call.method == 'pinShuffleSetupRead') {
        return {'version': 1, 'enabled': false};
      }
      if (call.method == 'appAppearanceRead') {
        return {'version': 1, 'theme': 'system'};
      }
      if (call.method == 'appLanguageRead') {
        return {'version': 1, 'language': 'system'};
      }
      if (call.method == 'bootstrapPublicState') {
        return {
          'version': 1,
          'theme': 'system',
          'pinShuffle': false,
          'setupComplete': false,
          'vaultKeyboard': false,
          'language': 'system',
        };
      }
      if (call.method == 'vaultKeyboardRead') {
        return {'version': 1, 'enabled': false};
      }
      throw MissingPluginException(call.method);
    },
  );
  // Host widget tests have no UIKit keyboard toolbar. Focus-specific tests
  // replace this no-op bridge and assert the actual public control messages.
  binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('com.keplr.vizor.vault/keyboard_toolbar'),
    (_) async => null,
  );
  // flutter_tester has no Android system font catalog. Load the SDK's
  // Roboto faces for host geometry checks of the platform type roles.
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final fonts = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    final bytes = File('${artifacts.path}/material_fonts/Roboto-$weight.ttf');
    fonts.addFont(bytes.readAsBytes().then(ByteData.sublistView));
  }
  await fonts.load();
  await loadMaterialSymbolsTestFont();
  LiquidMetal.debugDisableMotion = true;
  AsciiField.debugDisableMotion = true;
  ConnectionSignalPanel.debugDisableMotion = true;
  SlideToApprove.debugDisableShimmer = true;
  LockSkeleton.debugDisableMotion = true;
  KeyLane.debugDisableMotion = true;
  // flutter_tester cannot render Flutter GPU. Runtime captures exercise the
  // real model; host widgets exercise the explicitly supported visual failure.
  PadlockPreload.debugLoad = () =>
      Future.error(StateError('No host Flutter GPU'));
  await testMain();
}
