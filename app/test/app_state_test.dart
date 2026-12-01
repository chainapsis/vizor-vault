import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/navigation/app_state.dart';
import 'package:vizor_vault/core/native/private_operation.dart';

void main() {
  test('removal guidance returns to its exact public source and cannot escape a fault', () {
    final state = AppState(AppStage.retirement);
    expect(
      state.dispatch(AppEvent.openRecoveryGuide, from: state.stamp),
      isTrue,
    );
    final guide = state.stamp;
    expect(state.dispatch(AppEvent.closeRemovalGuide, from: guide), isTrue);
    expect(state.stage, AppStage.retirement);
    expect(
      state.dispatch(AppEvent.openRecoveryGuide, from: state.stamp),
      isTrue,
    );
    final next = state.stamp;
    expect(state.dispatch(AppEvent.storageFault, from: next), isTrue);
    expect(state.dispatch(AppEvent.closeRemovalGuide, from: next), isFalse);
    expect(state.stage, AppStage.storageBlocked);
  });

  test('only explicit selection retirement can re-enter loading', () {
    for (final source in AppStage.values) {
      for (final event in AppEvent.values) {
        final state = AppState(source);
        final changed = state.dispatch(event, from: state.stamp);
        if (changed && event != AppEvent.walletEntryClosed) {
          expect(state.stage, isNot(AppStage.loading));
        }
      }
    }
  });

  test('late close and successful read cannot escape a newer fault', () {
    final state = AppState(AppStage.requestReview);
    final request = state.stamp;
    expect(state.dispatch(AppEvent.storageFault, from: request), isTrue);
    expect(state.dispatch(AppEvent.closeRequest, from: request), isFalse);
    expect(state.dispatch(AppEvent.inventoryReady, from: request), isFalse);
    expect(state.stage, AppStage.storageBlocked);
  });

  test('every navigation event rejects a different source or generation', () {
    final state = AppState(AppStage.shell);
    final home = state.stamp;
    expect(state.dispatch(AppEvent.closeAddress, from: home), isFalse);
    expect(state.dispatch(AppEvent.openAddress, from: home), isTrue);
    expect(state.dispatch(AppEvent.openAccount, from: home), isFalse);
    expect(state.dispatch(AppEvent.closeAddress, from: state.stamp), isTrue);
    // Returning to the same source does not revive an old callback.
    expect(state.dispatch(AppEvent.openAccount, from: home), isFalse);
    expect(state.stage, AppStage.shell);
  });

  test('unified selection transfers the same lease and route generation', () {
    final state = AppState(AppStage.shell);
    expect(state.dispatch(AppEvent.openUnifiedScan, from: state.stamp), isTrue);
    final unifiedRoute = state.stamp;
    final owner = PrivateOperationOwner();
    final lease = owner.open(PrivateOperationKind.unifiedScan)!;
    final generation = lease.generation;
    expect(owner.enterNative(lease), isTrue);

    expect(owner.transferUnified(lease, PrivateOperationKind.request), isTrue);
    expect(identical(owner.current, lease), isTrue);
    expect(lease.generation, generation);
    expect(lease.phase, PrivateOperationPhase.nativeOwned);
    expect(lease.kind, PrivateOperationKind.request);
    expect(
      state.dispatch(AppEvent.selectUnifiedRequest, from: unifiedRoute),
      isTrue,
    );
    expect(state.stage, AppStage.requestReview);
    expect(owner.isIdle, isFalse);
  });

  test('unified transfer rejects stale, closing, and non-unified leases', () {
    final owner = PrivateOperationOwner();
    final unified = owner.open(PrivateOperationKind.unifiedScan)!;
    expect(owner.enterNative(unified), isTrue);
    expect(
      owner.transferUnified(unified, PrivateOperationKind.account),
      isFalse,
    );
    expect(owner.close(unified), isTrue);
    expect(
      owner.transferUnified(unified, PrivateOperationKind.address),
      isFalse,
    );
    expect(owner.settle(unified, PrivateCloseOutcome.released), isTrue);

    final request = owner.open(PrivateOperationKind.request)!;
    expect(owner.enterNative(request), isTrue);
    expect(
      owner.transferUnified(request, PrivateOperationKind.address),
      isFalse,
    );
    expect(
      owner.transferUnified(unified, PrivateOperationKind.address),
      isFalse,
    );
  });

  test(
    'failed cleanup blocks new private operations until an explicit reset',
    () {
      final owner = PrivateOperationOwner();
      final failed = owner.open(PrivateOperationKind.account)!;
      expect(owner.enterNative(failed), isTrue);
      expect(owner.close(failed), isTrue);
      expect(owner.settle(failed, PrivateCloseOutcome.failed), isTrue);
      expect(failed.phase, PrivateOperationPhase.settled);
      expect(owner.current, isNull);
      expect(owner.isIdle, isTrue);
      expect(owner.open(PrivateOperationKind.request), isNull);
      expect(owner.settle(failed, PrivateCloseOutcome.released), isFalse);
      expect(owner.open(PrivateOperationKind.account), isNull);

      owner.resetCleanupFailure();
      final next = owner.open(PrivateOperationKind.account)!;
      expect(next.generation, greaterThan(failed.generation));
      expect(owner.owns(next), isTrue);
    },
  );

  test(
    'presentation settles a retained response without granting native release',
    () {
      final owner = PrivateOperationOwner();
      final first = owner.open(PrivateOperationKind.request)!;
      expect(owner.enterNative(first), isTrue);
      expect(owner.open(PrivateOperationKind.account), isNull);
      expect(owner.close(first), isTrue);
      expect(owner.settle(first, PrivateCloseOutcome.retainedResponse), isTrue);
      expect(owner.isIdle, isTrue);
      final next = owner.open(PrivateOperationKind.request)!;
      expect(next.generation, greaterThan(first.generation));
      expect(owner.settle(first, PrivateCloseOutcome.released), isFalse);
      expect(owner.owns(next), isTrue);
    },
  );
}
