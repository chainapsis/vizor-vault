import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/widgets/balanced_title.dart';
import 'package:vizor_vault/core/l10n/layout_words.dart';
import 'package:vizor_vault/core/l10n/vault_l10n.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/native/app_language_client.dart';
import 'package:vizor_vault/features/settings/state/app_language_controller.dart';

import 'support/app_language_fake.dart';

Locale localeOf(String tag) {
  final parts = tag.split('-');
  return Locale.fromSubtags(
    languageCode: parts.first,
    scriptCode: parts.skip(1).where((it) => it.length == 4).firstOrNull,
    countryCode: parts.skip(1).where((it) => it.length == 2).firstOrNull,
  );
}

void main() {
  tearDown(() => applyVaultLanguage(AppLanguage.en));

  test('device languages resolve in order and never turn Traditional into '
      'Simplified', () {
    final cases = jsonDecode(
      File('../fixtures/app/language-resolution.json').readAsStringSync(),
    ) as List;
    expect(cases, isNotEmpty);
    for (final Map<String, Object?> entry in cases.cast()) {
      final preferred = (entry['preferred']! as List).cast<String>();
      expect(
        AppLanguage.resolve(preferred.map(localeOf)).locale.toLanguageTag(),
        entry['language'],
        reason: '$preferred',
      );
    }
  });

  test('a direct choice overrides the device', () {
    final device = [const Locale('ko', 'KR')];
    expect(AppLanguageChoice.system.resolve(device), AppLanguage.ko);
    expect(AppLanguageChoice.en.resolve(device), AppLanguage.en);
    expect(AppLanguageChoice.zhHans.resolve(device), AppLanguage.zhHans);
    expect(AppLanguageChoice.parse('zh-Hant'), isNull);
    expect(AppLanguageChoice.parse(null), isNull);
  });

  group('controller', () {
    testWidgets('applies a choice at once and follows the device again', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = [const Locale('ko', 'KR')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final native = MemoryAppLanguage();
      final controller = AppLanguageController(native);
      addTearDown(controller.dispose);
      await controller.load();
      expect(vaultLanguage, AppLanguage.ko);
      final seen = <AppLanguage>[];
      controller.addListener(() => seen.add(vaultLanguage));
      expect(await controller.set(AppLanguageChoice.zhHans), isTrue);
      expect(vaultLanguage, AppLanguage.zhHans);
      // Listeners see the new messages with the new state, never a mixture.
      expect(seen, [AppLanguage.ko, AppLanguage.zhHans]);
      expect(await controller.set(AppLanguageChoice.system), isTrue);
      expect(vaultLanguage, AppLanguage.ko);
      expect(native.value, AppLanguageChoice.system);
    });

    testWidgets('a device change matters only while following it', (
      tester,
    ) async {
      final controller = AppLanguageController(MemoryAppLanguage());
      addTearDown(controller.dispose);
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await controller.load();
      expect(vaultLanguage, AppLanguage.en);
      tester.platformDispatcher.localesTestValue = [
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      ];
      controller.deviceLanguagesChanged();
      expect(vaultLanguage, AppLanguage.zhHans);
      await controller.set(AppLanguageChoice.en);
      tester.platformDispatcher.localesTestValue = [const Locale('ko')];
      controller.deviceLanguagesChanged();
      expect(vaultLanguage, AppLanguage.en);
    });

    test('a lost reply is read back and never written twice', () async {
      final native = MemoryAppLanguage()..loseReply = true;
      final controller = AppLanguageController(native);
      addTearDown(controller.dispose);
      await controller.load();
      expect(await controller.set(AppLanguageChoice.ko), isFalse);
      expect(native.writes, 1);
      expect(controller.selection, AppLanguageChoice.ko);
      expect(controller.failure, AppLanguageFailure.save);
      expect(vaultLanguage, AppLanguage.ko);
    });

    test('an unreadable choice follows the device and says so', () async {
      final native = MemoryAppLanguage()..failReads = true;
      final controller = AppLanguageController(native);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.ready, isTrue);
      expect(controller.selection, AppLanguageChoice.system);
      expect(controller.confirmedSelection, isNull);
      expect(controller.failure, AppLanguageFailure.read);
    });

    test('an unconfirmed save keeps the language on screen', () async {
      final native = MemoryAppLanguage();
      final controller = AppLanguageController(native);
      addTearDown(controller.dispose);
      await controller.load();
      native
        ..failWrites = true
        ..failReads = true;
      expect(await controller.set(AppLanguageChoice.ko), isFalse);
      expect(controller.failure, AppLanguageFailure.unconfirmedSave);
      expect(vaultLanguage, AppLanguage.en);
    });
  });

  group('native channel', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = PlatformAppAppearanceClient.channel;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    test('carries only the version and the choice', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {'version': 1, 'language': 'zh-Hans'};
      });
      final client = PlatformAppLanguageClient();
      expect(await client.read(), AppLanguageChoice.zhHans);
      expect(
        await client.write(AppLanguageChoice.zhHans),
        AppLanguageChoice.zhHans,
      );
      expect(calls.map((it) => (it.method, it.arguments.toString())), [
        ('appLanguageRead', '{version: 1}'),
        ('appLanguageWrite', '{version: 1, language: zh-Hans}'),
      ]);
    });

    test('refuses anything it does not know', () async {
      for (final reply in [
        null,
        {'version': 1},
        {'version': 2, 'language': 'ko'},
        {'version': 1, 'language': 'zh-Hant'},
        {'version': 1, 'language': 'ko', 'vault': 'x'},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformAppLanguageClient().read(),
          throwsA(isA<NativeFailure>()),
          reason: '$reply',
        );
      }
    });

    test('startup reads the choice with the other preferences', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'bootstrapPublicState');
        return {'version': 1, 'theme': 'dark', 'language': 'ko'};
      });
      final bootstrap = PublicBootstrap(const Duration(seconds: 1));
      expect(await bootstrap.language(), AppLanguageChoice.ko);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': 1, 'theme': 'dark'},
      );
      await expectLater(
        PublicBootstrap(const Duration(seconds: 1)).language(),
        throwsFormatException,
      );
    });
  });

  group('messages', () {
    test('copy read without a context follows the language', () {
      expect(ScreenCopy.slideToSign, 'Slide to sign');
      applyVaultLanguage(AppLanguage.ko);
      expect(ScreenCopy.slideToSign.replaceAll('\u200d', ''), '밀어서 서명');
      applyVaultLanguage(AppLanguage.zhHans);
      expect(ScreenCopy.slideToSign, '滑动签名');
      expect(ShellCopy.settings, '设置');
    });

    test('amounts, addresses and names pass through untouched', () {
      const address = 'u1exampleaddress';
      for (final language in AppLanguage.values) {
        applyVaultLanguage(language);
        expect(
          ScreenCopy.sendAmountVerb('1234.56780000', unit: 'ZEC'),
          contains('1234.56780000 ZEC'),
        );
        expect(ScreenCopy.fullAddress(address), contains(address));
        expect(
          ScreenCopy.removeWalletDescription('Vault 7'),
          contains('Vault 7'),
        );
      }
    });

    test('what a slide and its progress say is signing, never sending off', () {
      applyVaultLanguage(AppLanguage.ko);
      final slide = ScreenCopy.slideTo(
        ScreenCopy.sendAmountVerb('1.5', unit: 'ZEC'),
      ).replaceAll('\u200d', '');
      expect(slide, '1.5 ZEC 보내는 거래에 서명');
      applyVaultLanguage(AppLanguage.zhHans);
      expect(
        ScreenCopy.slideTo(ScreenCopy.sendAmountVerb('1.5', unit: 'ZEC')),
        '为发送 1.5 ZEC 的交易签名',
      );
      expect(ScreenCopy.signingRequest, isNot(contains('请求')));
    });

    test('labels that code compares stay distinct in every language', () {
      for (final language in AppLanguage.values) {
        applyVaultLanguage(language);
        final actions = [
          ScreenCopy.youSend,
          ScreenCopy.youShield,
          ScreenCopy.youMove,
          ScreenCopy.youDelegate,
        ];
        expect(actions.toSet(), hasLength(actions.length));
        final pools = [
          ScreenCopy.postQuantumAddressKind,
          ScreenCopy.shieldedAddressKind,
          ScreenCopy.transparent,
          ScreenCopy.sapling,
          ScreenCopy.orchard,
          ScreenCopy.ironwood,
          ScreenCopy.mixed,
        ];
        expect(pools.toSet(), hasLength(pools.length));
      }
    });

    test('Chinese lines may break between characters, names may not', () {
      expect(layoutWords('Slide to sign'), ['Slide', 'to', 'sign']);
      expect(layoutWords('Vizor\u00a0Vault is'), ['Vizor\u00a0Vault', 'is']);
      expect(layoutWords('打开 Vizor'), ['打', '开', 'Vizor']);
      expect(layoutWords('밀어서 서명'), ['밀어서', '서명']);
    });

    test('Chinese sentences meet without English punctuation', () {
      expect(ScreenCopy.scanSemantics('A', 'B'), 'A. B');
      applyVaultLanguage(AppLanguage.zhHans);
      expect(ScreenCopy.scanSemantics('甲', '乙'), '甲。乙');
    });

    testWidgets('a long Chinese title wraps at its own size', (tester) async {
      applyVaultLanguage(AppLanguage.zhHans);
      for (final scale in [1.0, 1.5, 2.0]) {
        final layout = balancedTitleLayout(
          title: ScreenCopy.otherWalletRefusal,
          style: const TextStyle(fontSize: 30),
          scaler: TextScaler.linear(scale),
          direction: TextDirection.ltr,
          maxWidth: 335,
        );
        expect(layout.style.fontSize, 30, reason: 'text scale $scale');
        expect(layout.width, lessThan(335), reason: 'text scale $scale');
      }
    });
  });
}
