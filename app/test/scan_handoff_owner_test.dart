import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/private_operation.dart';
import 'package:vizor_vault/features/address_check/state/address_controller.dart';
import 'package:vizor_vault/features/scanning/state/scan_handoff_owner.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/address_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RecordingSharedSpendService service;
  late RecordingAddressService addressService;
  late SharedRequestController requests;
  late AddressController addresses;
  late ScanHandoffOwner owner;
  UnifiedScanFailureNotice? terminal;
  late List<String> events;

  setUp(() {
    events = [];
    terminal = null;
    service = RecordingSharedSpendService()..installChannel();
    addressService = RecordingAddressService();
    requests = SharedRequestController(
      service,
      camera: RequestCamera(),
      waitForHiddenFrame: () async {},
    );
    addresses = AddressController(
      addressService,
      camera: RequestCamera(),
      waitForHiddenFrame: () async {},
    );
    owner = ScanHandoffOwner(
      requests: requests,
      addresses: addresses,
      acknowledgePresentation: (_) async {
        events.add('frameACK');
      },
      terminalFailure: () {
        events.add('readNotice');
        return terminal;
      },
      clearTerminalFailure: () {
        events.add('clearNotice');
        terminal = null;
      },
    );
  });
  tearDown(() async {
    await requests.close();
    await addresses.close();
    requests.dispose();
    addresses.dispose();
    await service.dispose();
    await addressService.privacy.close();
  });

  ScanCloseAttempt attempt({bool current = true, Completer<void>? drain}) =>
      ScanCloseAttempt(
        settle: (outcome) => events.add('settle:${outcome.name}'),
        isCurrent: () {
          events.add('current');
          return current;
        },
        failed: () => events.add('failed'),
        closeRoute: () => events.add('route'),
        publish: () => events.add('publish'),
        drain: () async {
          events.add('drain');
          await drain?.future;
        },
      );

  test('construction does not read an engine that is still being attached', () {
    expect(events, isEmpty);
    expect(owner.failureNotice, isNull);
  });

  for (final code in ['cancelled', 'inactive', 'unavailable', 'native']) {
    test(
      '$code settlement preserves occurrence and bounded refresh classification',
      () {
        final notice = UnifiedScanFailureNotice(
          message: UnifiedScanController.failureMessage,
          supportCode: code,
        );
        terminal = notice;
        expect(
          owner.observeSettlement(
            PrivateCloseOutcome.released,
            onScanRoute: true,
          ),
          code == 'native'
              ? ScanSettlement.released
              : ScanSettlement.contextRefused,
        );
        expect(owner.failureNotice, same(notice));
        expect(
          owner.observeSettlement(
            PrivateCloseOutcome.released,
            onScanRoute: false,
          ),
          ScanSettlement.none,
        );
        expect(owner.failureNotice, same(notice));
        expect(events, ['readNotice']);
        expect(
          owner.observeSettlement(
            PrivateCloseOutcome.failed,
            onScanRoute: false,
          ),
          ScanSettlement.cleanupFailed,
        );
        expect(owner.failureNotice, isNull);
        expect(events, ['readNotice', 'clearNotice']);
      },
    );
  }

  test(
    'unified marker spans native close through the final inventory drain',
    () async {
      final native = Completer<PrivateCloseOutcome>();
      final exit = Completer<void>();
      final drain = Completer<void>();
      const route = (stage: 'scan', revision: 4);
      final closing = owner.closeUnified(
        route: route,
        beginClose: () {
          expect(owner.suppressesAutomaticExit(route), isTrue);
          events.add('begin');
          return attempt(drain: drain);
        },
        closePresentation: () {
          events.add('native');
          return native.future;
        },
        awaitExit: (callback) async {
          events.add('boundedExit');
          await callback();
        },
        afterHidden: () {
          events.add('exit');
          return exit.future;
        },
      );
      expect(events, ['begin', 'native']);
      native.complete(PrivateCloseOutcome.released);
      await Future<void>.delayed(Duration.zero);
      expect(events, [
        'begin',
        'native',
        'settle:released',
        'current',
        'boundedExit',
        'exit',
      ]);
      expect(owner.suppressesAutomaticExit(route), isTrue);
      exit.complete();
      await Future<void>.delayed(Duration.zero);
      expect(events.sublist(6), ['current', 'route', 'publish', 'drain']);
      expect(owner.suppressesAutomaticExit(route), isTrue);
      drain.complete();
      await closing;
      expect(owner.suppressesAutomaticExit(route), isFalse);
    },
  );

  test(
    'stale publication still settles cleanup and clears its exact marker',
    () async {
      const route = (stage: 'scan', revision: 8);
      await owner.closeUnified(
        route: route,
        beginClose: () => attempt(current: false),
        closePresentation: () async => PrivateCloseOutcome.released,
        awaitExit: (_) async {
          fail('stale exit');
        },
        afterHidden: () async {
          fail('stale presentation');
        },
      );
      expect(events, ['settle:released', 'current']);
      expect(owner.suppressesAutomaticExit(route), isFalse);
    },
  );

  test('cleanup failure never runs presentation or a success route', () async {
    await owner.closeUnified(
      route: Object(),
      beginClose: () => attempt(),
      closePresentation: () async => PrivateCloseOutcome.failed,
      awaitExit: (_) async {
        fail('failed exit');
      },
      afterHidden: () async {
        fail('failed presentation');
      },
    );
    expect(events, ['settle:failed', 'current', 'failed', 'publish', 'drain']);
  });

  test(
    'close exception clears the marker without fabricated settlement',
    () async {
      final route = Object();
      await expectLater(
        owner.closeUnified(
          route: route,
          beginClose: () => attempt(),
          closePresentation: () async =>
              throw StateError('synthetic close failure'),
          awaitExit: (callback) => callback(),
          afterHidden: () async {},
        ),
        throwsStateError,
      );
      expect(events, isEmpty);
      expect(owner.suppressesAutomaticExit(route), isFalse);
    },
  );

  test('unanimated close does not suppress automatic exit', () async {
    final route = Object();
    await owner.closeUnified(
      route: route,
      beginClose: () {
        expect(owner.suppressesAutomaticExit(route), isFalse);
        return attempt();
      },
      closePresentation: () async => PrivateCloseOutcome.released,
      awaitExit: (callback) => callback(),
    );
    expect(events, ['settle:released', 'current', 'route', 'publish', 'drain']);
  });
}
