enum AppStage {
  loading,
  storageBlocked,
  welcome,
  checklist,
  protection,
  shell,
  accountReveal,
  unifiedScan,
  requestReview,
  addressCheck,
  phraseView,
  recoveryGuide,
  retirement,
  walletRemoved,
  walletFull,
  offlineUpdate,
}

enum AppEvent {
  networkEmpty,
  inventoryEmpty,
  inventoryReady,
  storageFault,
  beginSetup,
  inspectProtection,
  restoreEntry,
  cancelRestore,
  setupCancelled,
  openAccount,
  closeAccount,
  openOfflineUpdate,
  closeOfflineUpdate,
  openUnifiedScan,
  selectUnifiedRequest,
  selectUnifiedAddress,
  closeUnifiedScan,
  openRequest,
  closeRequest,
  openAddress,
  closeAddress,
  openPhrase,
  closePhrase,
  openRecoveryGuide,
  closeRecoveryGuide,
  closeRemovalGuide,
  closeBlockedGuide,
  openRetirement,
  closeRetirement,
  closeBlockedRetirement,
  closeGuideRetirement,
  retirementVerified,
  walletEntryClosed,
  walletSetup,
  walletSetupReturned,
  walletCapacityReached,
  backToWelcome,
  backToChecklist,
  backToProtection,
}

typedef AppRouteStamp = ({AppStage stage, int revision});

/// Presentation transitions only. Native owners remain the authority for
/// admission, protected reads and cleanup. A callback must carry its original
/// source stamp; it cannot navigate away from a newer route or fault.
final class AppState {
  AppState(AppStage initial) : _stage = initial;

  AppStage _stage;
  int _revision = 0;
  AppStage get stage => _stage;
  AppRouteStamp get stamp => (stage: _stage, revision: _revision);

  bool dispatch(AppEvent event, {required AppRouteStamp from}) {
    if (from != stamp) return false;
    final target = switch (event) {
      AppEvent.networkEmpty
          when const {
            AppStage.welcome,
            AppStage.shell,
            AppStage.storageBlocked,
          }.contains(_stage) =>
        AppStage.welcome,
      AppEvent.inventoryEmpty
          when const {
            AppStage.loading,
            AppStage.storageBlocked,
          }.contains(_stage) =>
        AppStage.welcome,
      AppEvent.inventoryReady
          when _stage != AppStage.retirement &&
              _stage != AppStage.recoveryGuide =>
        _stage == AppStage.loading ||
                _stage == AppStage.storageBlocked ||
                _stage == AppStage.protection ||
                _stage == AppStage.welcome
            ? AppStage.shell
            : _stage,
      AppEvent.storageFault when _stage != AppStage.walletRemoved =>
        AppStage.storageBlocked,
      AppEvent.walletEntryClosed => AppStage.loading,
      AppEvent.walletSetup
          when const {
            AppStage.loading,
            AppStage.storageBlocked,
            AppStage.shell,
          }.contains(_stage) =>
        AppStage.welcome,
      AppEvent.walletSetupReturned
          when _stage == AppStage.welcome || _stage == AppStage.walletFull =>
        AppStage.shell,
      AppEvent.walletCapacityReached
          when _stage == AppStage.welcome ||
              _stage == AppStage.protection ||
              _stage == AppStage.shell =>
        AppStage.walletFull,
      AppEvent.beginSetup when _stage == AppStage.welcome => AppStage.checklist,
      AppEvent.inspectProtection when _stage == AppStage.checklist =>
        AppStage.protection,
      AppEvent.restoreEntry when _stage == AppStage.welcome =>
        AppStage.checklist,
      AppEvent.cancelRestore || AppEvent.setupCancelled
          when _stage == AppStage.protection =>
        AppStage.welcome,
      AppEvent.openOfflineUpdate when _stage == AppStage.shell =>
        AppStage.offlineUpdate,
      AppEvent.closeOfflineUpdate when _stage == AppStage.offlineUpdate =>
        AppStage.shell,
      AppEvent.openAccount when _stage == AppStage.shell =>
        AppStage.accountReveal,
      AppEvent.closeAccount when _stage == AppStage.accountReveal =>
        AppStage.shell,
      AppEvent.openUnifiedScan when _stage == AppStage.shell =>
        AppStage.unifiedScan,
      AppEvent.selectUnifiedRequest when _stage == AppStage.unifiedScan =>
        AppStage.requestReview,
      AppEvent.selectUnifiedAddress when _stage == AppStage.unifiedScan =>
        AppStage.addressCheck,
      AppEvent.closeUnifiedScan when _stage == AppStage.unifiedScan =>
        AppStage.shell,
      AppEvent.openRequest when _stage == AppStage.shell =>
        AppStage.requestReview,
      AppEvent.closeRequest when _stage == AppStage.requestReview =>
        AppStage.shell,
      AppEvent.openAddress when _stage == AppStage.shell =>
        AppStage.addressCheck,
      AppEvent.closeAddress when _stage == AppStage.addressCheck =>
        AppStage.shell,
      AppEvent.openPhrase
          when const {
            AppStage.shell,
            AppStage.storageBlocked,
          }.contains(_stage) =>
        AppStage.phraseView,
      AppEvent.closePhrase when _stage == AppStage.phraseView => AppStage.shell,
      AppEvent.openRecoveryGuide
          when const {
            AppStage.retirement,
            AppStage.shell,
            AppStage.storageBlocked,
            AppStage.welcome,
            AppStage.protection,
          }.contains(_stage) =>
        AppStage.recoveryGuide,
      AppEvent.closeRecoveryGuide when _stage == AppStage.recoveryGuide =>
        AppStage.shell,
      AppEvent.closeRemovalGuide when _stage == AppStage.recoveryGuide =>
        AppStage.retirement,
      AppEvent.closeBlockedGuide when _stage == AppStage.recoveryGuide =>
        AppStage.storageBlocked,
      AppEvent.openRetirement
          when const {
            AppStage.shell,
            AppStage.storageBlocked,
            AppStage.recoveryGuide,
          }.contains(_stage) =>
        AppStage.retirement,
      AppEvent.closeRetirement when _stage == AppStage.retirement =>
        AppStage.shell,
      AppEvent.closeBlockedRetirement when _stage == AppStage.retirement =>
        AppStage.storageBlocked,
      AppEvent.closeGuideRetirement when _stage == AppStage.retirement =>
        AppStage.recoveryGuide,
      AppEvent.retirementVerified when _stage == AppStage.retirement =>
        AppStage.walletRemoved,
      AppEvent.backToWelcome
          when _stage == AppStage.checklist ||
              _stage == AppStage.recoveryGuide =>
        AppStage.welcome,
      AppEvent.backToChecklist when _stage == AppStage.protection =>
        AppStage.checklist,
      AppEvent.backToProtection
          when _stage == AppStage.shell || _stage == AppStage.recoveryGuide =>
        AppStage.protection,
      _ => null,
    };
    if (target == null) return false;
    _stage = target;
    ++_revision;
    return true;
  }
}
