part of 'app_controller.dart';

/// Matches Home acknowledgements to the exact occurrence shown.
final class _WalletNotices {
  _WalletNotices(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  AppMessage? _recoveryMessage;
  Object _recoveryMessageOccurrence = Object();
  Object? _acknowledgedRecoveryAttention;
  Object? _acknowledgedResponseAttention;
  AppMessage? get recoveryMessage => _recoveryMessage;
  set recoveryMessage(AppMessage? value) {
    if (value == _recoveryMessage) return;
    _recoveryMessage = value;
    _recoveryMessageOccurrence = Object();
  }

  /// Mirrors existing notice priority without consuming a custody/result flag.
  HomeAttention? get pendingHomeAttention {
    if (_app.homeAccessUnavailable) return null;
    if (_app._unifiedScanFailureNotice case final failure?) {
      return HomeAttention(
        kind: HomeAttentionKind.scanFailure,
        occurrence: failure,
        controllerMessage: failure.message,
        supportCode: failure.supportCode,
      );
    }
    final recoveryPending =
        recoveryMessage != null &&
        recoveryMessage != AppMessage.setupCompleted &&
        !identical(_acknowledgedRecoveryAttention, _recoveryMessageOccurrence);
    HomeAttention recovery() => HomeAttention(
      kind: HomeAttentionKind.recovery,
      occurrence: _recoveryMessageOccurrence,
      appMessage: recoveryMessage,
    );
    if (recoveryPending &&
        const {
          AppMessage.accountQrPresentationFailed,
          AppMessage.remainingRequestsCancelled,
          AppMessage.phraseScreenshotExposure,
        }.contains(recoveryMessage)) {
      return recovery();
    }
    final response = _app.requests.unconfirmedAttentionOccurrence;
    if (response != null &&
        !identical(response, _acknowledgedResponseAttention)) {
      return HomeAttention(
        kind: HomeAttentionKind.unconfirmed,
        occurrence: response,
        controllerMessage: _app.requests.unconfirmedResponseMessageForCurrent,
      );
    }
    return recoveryPending ? recovery() : null;
  }

  /// An exact visible sheet was dismissed. A later occurrence remains pending.
  void acknowledgeHomeAttention(HomeAttention shown) {
    if (_app._disposed) return;
    switch (shown.kind) {
      case HomeAttentionKind.scanFailure:
        if (identical(shown.occurrence, _app._unifiedScanFailureNotice)) {
          _app.dismissUnifiedScanFailure();
        }
      case HomeAttentionKind.recovery:
        if (!identical(shown.occurrence, _recoveryMessageOccurrence)) return;
        _acknowledgedRecoveryAttention = shown.occurrence;
        if (recoveryMessageDismissible) recoveryMessage = null;
      case HomeAttentionKind.unconfirmed:
        if (!identical(
          shown.occurrence,
          _app.requests.unconfirmedAttentionOccurrence,
        )) {
          return;
        }
        _acknowledgedResponseAttention = shown.occurrence;
    }
    _notify();
  }

  bool get recoveryMessageDismissible =>
      recoveryMessage == AppMessage.setupCompleted ||
      recoveryMessage == AppMessage.appSettingsUnavailable ||
      recoveryMessage == AppMessage.accountQrPresentationFailed ||
      recoveryMessage == AppMessage.remainingRequestsCancelled ||
      recoveryMessage == AppMessage.phraseScreenshotExposure;
}
