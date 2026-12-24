import '../state/pin_shuffle_controller.dart';
import '../native/app_appearance_client.dart';
import '../state/app_appearance_controller.dart';
import '../state/vault_keyboard_preference.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/task_components.dart'
    show showVaultDetailsSheet, showVaultSheet;
import '../../../core/wallet/wallet_selection_controller.dart';
import 'security_log_screen.dart';
import 'vault_signing_settings_screen.dart';
import '../native/auto_lock_client.dart';
import '../state/auto_lock_controller.dart';
import '../state/experimental_setting_controller.dart';

// Layout adapted from Nikita's lib/features/settings/settings_screen.dart and
// settings_widgets.dart. Values and actions come from Vault's selected wallet.
import 'dart:async';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import '../../wallet/native/account_avatar_client.dart';
import '../../wallet/native/vault_client.dart';
import '../../wallet/screens/wallet_entry_public_screen.dart';
import '../../../core/native/app_version_client.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../../connectivity/presentation/device_check_projection.dart';
import '../../connectivity/widgets/device_check_groups.dart';
import '../../wallet/screens/account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../connectivity/state/connection_state_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../connectivity/widgets/home_connection_warning.dart';
import '../../wallet/screens/wallet_name_screen.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultSheetTokens;
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/haptics.dart';
import '../../connectivity/widgets/connection_signal_panel.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/settings_toggle.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/copy/biometric_policy_copy.dart';
import '../../../core/l10n/layout_words.dart';
import '../../../core/design/widgets/vault_icon.dart';
import 'language_picker.dart';

part 'settings_sheets.dart';
part 'unlock_input_options.dart';
part 'theme_settings_screen.dart';
part 'auto_lock_settings_screen.dart';
part 'settings_widgets.dart';
part 'unlock_method_settings_screen.dart';
part 'offline_check_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    this.connectionState,
    this.onBack,
    this.backIdentifier = VaultSemanticIds.actionBack,
    this.revealFirstEntry = true,
    this.onFirstEntry,
  });

  final AppController controller;
  final ConnectionStateController? connectionState;
  final VoidCallback? onBack;
  final String backIdentifier;
  final bool revealFirstEntry;
  final VoidCallback? onFirstEntry;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

typedef _ProfileSummary = ({
  String name,
  String detail,
  AccountAvatar? avatar,
  bool nameIsNotice,
});

class _SettingsScreenState extends State<SettingsScreen> {
  final _themeFocus = FocusNode();
  final _languageFocus = FocusNode();
  static const _avatarSize = 56.0;
  AppController get controller => widget.controller;
  Object? _networkFailureContext;
  bool _switchingNetwork = false;
  ({int epoch, _ProfileSummary profile, String walletName})? _networkProfile;
  bool get _retainingNetworkProfile =>
      _networkProfile?.epoch == controller.walletPresentationEpoch &&
      controller.isActive &&
      controller.stage == AppStage.shell;
  ConnectionStateController? get connections =>
      widget.connectionState ?? controller.connections;
  late final Future<AppVersionMetadata?> _version = AppVersionClient().read();
  bool _pushing = false;
  bool _hasEntered = false;
  bool _onStage = false;
  bool _revealFirstEntry = false;
  HomeConnectionWarningPresentation? _connectionWarning;
  ({int epoch, int revision, Object token})? _unlockRead;
  ({int epoch, int revision, VaultUnlockSettings? value, bool failed})?
  _unlockSettings;

  ({int epoch, int revision, Object token})? _signingRead;
  ({int epoch, int revision, VaultSigningSettings? value, bool failed})?
  _signingSettings;

  SettingsPresentation? _appliedMetadata;
  int _metadataGeneration = 0;

  void _applyCachedMetadata() {
    final metadata = controller.settingsPresentation;
    if (metadata == null || metadata == _appliedMetadata) return;
    _appliedMetadata = metadata;
    ++_metadataGeneration;
    final epoch = controller.walletPresentationEpoch;
    final revision = controller.walletSecuritySettingsRevision;
    _unlockRead = (epoch: epoch, revision: revision, token: Object());
    _unlockSettings = (
      epoch: epoch,
      revision: revision,
      value: metadata.unlock,
      failed: metadata.unlock == null,
    );
    _signingRead = (epoch: epoch, revision: revision, token: Object());
    _signingSettings = (
      epoch: epoch,
      revision: revision,
      value: metadata.signing,
      failed: metadata.signing == null,
    );
  }

  VaultUnlockSettings? get _currentUnlockSettings =>
      _unlockSettings?.epoch == controller.walletPresentationEpoch &&
          _unlockSettings?.revision == controller.walletSecuritySettingsRevision
      ? _unlockSettings?.value
      : null;

  bool get _unlockSettingsReadFailed =>
      _unlockSettings?.epoch == controller.walletPresentationEpoch &&
      _unlockSettings?.revision == controller.walletSecuritySettingsRevision &&
      _unlockSettings?.failed == true;

  @override
  void initState() {
    super.initState();
    _applyCachedMetadata();
    controller.addListener(_loadUnlockSettingsWhenAvailable);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onStage = TickerMode.valuesOf(context).enabled;
    if (onStage && !_onStage) {
      _revealFirstEntry = widget.revealFirstEntry && !_hasEntered;
      if (!_hasEntered) widget.onFirstEntry?.call();
      _hasEntered = true;
    } else if (!onStage) {
      _revealFirstEntry = false;
    }
    _onStage = onStage;
  }

  List<Widget> _entryContent(List<Widget> children) => [
    for (final child in children)
      Reveal(enabled: _revealFirstEntry, offset: 0, child: child),
  ];

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      _networkFailureContext = null;
      oldWidget.controller.removeListener(_loadUnlockSettingsWhenAvailable);
      _unlockRead = null;
      _unlockSettings = null;
      _signingRead = null;
      _signingSettings = null;
      _appliedMetadata = null;
      _applyCachedMetadata();
      controller.addListener(_loadUnlockSettingsWhenAvailable);
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
    }
  }

  @override
  void dispose() {
    _themeFocus.dispose();
    _languageFocus.dispose();
    controller.removeListener(_loadUnlockSettingsWhenAvailable);
    _connectionWarning?.retire();
    super.dispose();
  }

  void _loadPreferences() {
    if (!mounted) return;
    unawaited(controller.autoLock.load());
    unawaited(controller.oneTimeAddressVerification.load());
    _loadUnlockSettingsWhenAvailable();
  }

  void _loadUnlockSettingsWhenAvailable() {
    if (_networkFailureContext != controller.walletDisplayContextToken) {
      _networkFailureContext = null;
    }
    // Native owns a temporary network transition, not a new selected vault.
    // Keep confirmed row values until its target context can be read again.
    if (controller.networkBusy) return;
    _applyCachedMetadata();
    _loadSigningSettingsWhenAvailable();
    if (!controller.canReadWalletUnlockSettings) {
      _unlockRead = null;
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    final revision = controller.walletSecuritySettingsRevision;
    if (_unlockRead?.epoch == epoch && _unlockRead?.revision == revision) {
      return;
    }
    final read = (epoch: epoch, revision: revision, token: Object());
    _unlockRead = read;
    unawaited(_readUnlockSettings(controller, read));
  }

  Future<void> _readUnlockSettings(
    AppController owner,
    ({int epoch, int revision, Object token}) read,
  ) async {
    VaultUnlockSettings? value;
    try {
      value = await owner.readVaultUnlockSettings();
    } catch (_) {
      value = null;
    }
    if (mounted && _unlockRead == read) {
      setState(
        () => _unlockSettings = (
          epoch: read.epoch,
          revision: read.revision,
          value: value,
          failed: value == null,
        ),
      );
    }
  }

  VaultSigningSettings? get _currentSigningSettings =>
      _signingSettings?.epoch == controller.walletPresentationEpoch &&
          _signingSettings?.revision ==
              controller.walletSecuritySettingsRevision
      ? _signingSettings?.value
      : null;

  bool get _signingSettingsReadFailed =>
      _signingSettings?.epoch == controller.walletPresentationEpoch &&
      _signingSettings?.revision == controller.walletSecuritySettingsRevision &&
      _signingSettings?.failed == true;

  void _loadSigningSettingsWhenAvailable() {
    if (!controller.canManageWalletSecurity) {
      _signingRead = null;
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    final revision = controller.walletSecuritySettingsRevision;
    if (_signingRead?.epoch == epoch && _signingRead?.revision == revision) {
      return;
    }
    final read = (epoch: epoch, revision: revision, token: Object());
    _signingRead = read;
    final owner = controller;
    unawaited(() async {
      final settings = await owner.readVaultSigningSettings();
      if (mounted && _signingRead == read) {
        setState(
          () => _signingSettings = (
            epoch: epoch,
            revision: revision,
            value: settings,
            failed: settings == null,
          ),
        );
      }
    }());
  }

  Future<void> _openSigningSettings() async {
    final epoch = controller.walletPresentationEpoch;
    await _push(
      VaultSigningSettingsScreen(
        controller: controller,
        initial: _currentSigningSettings,
        initialReadFailed: _signingSettingsReadFailed,
        onOpenUnlockMethod: _openUnlockMethodFromSigning,
        onChanged: (settings) {
          if (!mounted || epoch != controller.walletPresentationEpoch) return;
          final revision = controller.walletSecuritySettingsRevision;
          _signingRead = (epoch: epoch, revision: revision, token: Object());
          setState(
            () => _signingSettings = (
              epoch: epoch,
              revision: revision,
              value: settings,
              failed: settings == null,
            ),
          );
        },
      ),
    );
  }

  Future<void> _openUnlockMethod() async {
    final epoch = controller.walletPresentationEpoch;
    await _push(
      _UnlockMethodSettings(
        controller: controller,
        initial: _currentUnlockSettings,
        initialReadFailed: _unlockSettingsReadFailed,
      ),
    );
    if (!mounted ||
        epoch != controller.walletPresentationEpoch ||
        !controller.canManageWalletSecurity) {
      return;
    }
    _unlockRead = null;
    _signingRead = null;
    _loadUnlockSettingsWhenAvailable();
  }

  Future<void> _openUnlockMethodFromSigning() async {
    if (!mounted || !controller.canManageWalletSecurity) return;
    final epoch = controller.walletPresentationEpoch;
    // The parent already owns its pushed signing page. This child route returns
    // there, rather than trying to start another parent Settings push.
    await Navigator.of(context).push<void>(
      _settingsRoute(
        _UnlockMethodSettings(
          controller: controller,
          initial: _currentUnlockSettings,
          initialReadFailed: _unlockSettingsReadFailed,
        ),
      ),
    );
    if (!mounted ||
        epoch != controller.walletPresentationEpoch ||
        !controller.canManageWalletSecurity) {
      return;
    }
    _unlockRead = null;
    _signingRead = null;
    _loadUnlockSettingsWhenAvailable();
  }

  PageRoute<void> _settingsRoute(Widget screen) => PageRouteBuilder<void>(
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    allowSnapshotting: false,
    pageBuilder: (context, _, _) => VaultPageTransition(
      identity: screen.runtimeType,
      animateInitial: true,
      fadePage: false,
      child: screen,
    ),
  );

  // Acquire before selection/metadata reads, and keep through route dismissal.
  Future<T?> _present<T>(Future<T?> Function() open) async {
    if (!mounted || _pushing || _switchingNetwork || controller.busy) {
      return null;
    }
    _pushing = true;
    try {
      return await open();
    } finally {
      _pushing = false;
    }
  }

  Future<void> _push(Widget screen) => _present<void>(() => _pushRoute(screen));

  Future<void> _pushRoute(Widget screen) async {
    if (!mounted || controller.busy) return;
    await Navigator.of(context).push<void>(_settingsRoute(screen));
  }

  Future<void> _editProfile() => _present<void>(() async {
    final epoch = controller.walletPresentationEpoch;
    if (!controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!mounted ||
        epoch != controller.walletPresentationEpoch ||
        controller.networkBusy ||
        controller.section != AppSection.settings ||
        !controller.canManageWallet ||
        !controller.hasViewingContext ||
        controller.hasPassphraseWallet ||
        !controller.accountNameAvailable ||
        !controller.accountNames.canBeginEdit) {
      return;
    }
    await _pushRoute(WalletNamePage(controller: controller));
  });

  Future<void> _switchNetwork(bool testnet) async {
    if (_switchingNetwork ||
        _pushing ||
        !controller.canSwitchNetwork ||
        testnet == (kSignerNetwork == 'testnet')) {
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    final token = controller.walletDisplayContextToken;
    _switchingNetwork = true;
    setState(() {
      _networkFailureContext = null;
      // The native switch keeps this exact vault selected. Retain only public
      // profile paint while inventory and target-network metadata are reread.
      // A derived base-empty persona belongs only to the live context DTO.
      // Only an actual saved base profile may enter retained network paint.
      _networkProfile = controller.accountNames.value.isDefault
          ? null
          : (
              epoch: epoch,
              profile: _currentProfile(),
              walletName: controller.homeWalletName,
            );
    });
    try {
      final session = await controller.captureNetworkEdit();
      if (!mounted || token != controller.walletDisplayContextToken) return;
      await controller.switchNetwork(
        testnet,
        session: session,
        presentationEpoch: epoch,
      );
    } catch (_) {
      if (mounted && token == controller.walletDisplayContextToken) {
        setState(() => _networkFailureContext = token);
      }
    } finally {
      _switchingNetwork = false;
      if (mounted) setState(() => _networkProfile = null);
    }
  }

  List<Widget> _vaultKeyboardRows() {
    final keyboard = controller.vaultKeyboard;
    final confirmed = keyboard.enabled;
    final value = confirmed ?? true;
    final reading = keyboard.reading;
    final failed = confirmed != null && !reading && keyboard.saveFailed;
    final unknown = confirmed == null && !reading;
    final String? status;
    if (reading) {
      status = l10n.checkingSetting;
    } else if (unknown) {
      status = l10n.couldntConfirmUsingVaultForNow;
    } else if (failed) {
      status = value
          ? l10n.couldntTurnOffTheVaultKeyboard
          : l10n.couldntTurnOnTheVaultKeyboard;
    } else {
      status = null;
    }
    return [
      _BoolRow(
        icon: VaultIcons.keyboard,
        title: VaultKeyboardPreference.title,
        detail: VaultKeyboardPreference.detail,
        identifier: VaultSemanticIds.settingsVaultKeyboard,
        value: value,
        available: true,
        changing: keyboard.busy,
        temporarilyBusy: controller.busy,
        onChanged: !controller.busy && !keyboard.busy
            ? (next) => unawaited(keyboard.set(next))
            : null,
      ),
      if (status != null) _PreferenceNotice(text: status, danger: failed),
      if (unknown)
        _Row(
          icon: VaultIcons.rotate,
          title: l10n.checkAgain,
          chevron: false,
          onPressed: controller.busy || keyboard.busy
              ? null
              : () => unawaited(keyboard.load()),
        ),
    ];
  }

  List<Widget> _experimentalRows(
    ExperimentalSettingController setting, {
    required String title,
    required IconData icon,
    required String identifier,
    required Color iconColor,
    required String recheckKey,
    required Future<void> Function(bool) onChanged,
  }) => [
    _BoolRow(
      icon: icon,
      title: title,
      identifier: identifier,
      value: setting.enabled,
      available: setting.available,
      changing: setting.changing,
      temporarilyBusy: setting.busy,
      iconColor: iconColor,
      onChanged: !controller.busy && !setting.busy && setting.available
          ? (on) => unawaited(onChanged(on))
          : null,
    ),
    if (setting.message case final message?
        when !isVaultToastCode(message.code))
      _PreferenceNotice(text: controllerMessageText(message)),
    if (!setting.available && !setting.busy && setting.message != null)
      KeyedSubtree(
        key: ValueKey(recheckKey),
        child: _Row(
          icon: VaultIcons.rotate,
          title: ShellCopy.checkSettingAgain,
          // A latched native fault requires an explicit OFF write. Enabling
          // still takes a separate toggle after native confirmation.
          onPressed: controller.busy
              ? null
              : () => unawaited(
                  setting.needsRepair ? onChanged(false) : setting.load(),
                ),
        ),
      ),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller,
      controller.accountNames,
      controller.accountAvatars,
      controller.vaultKeyboard,
      connections,
    ]),
    builder: (context, _) {
      final c = context.colors;
      final profile = _currentProfile();
      // Only a required native persona waits for this projection. A confirmed
      // saved base alias remains usable if its optional ID/avatar read fails.
      final personaFailed = controller.basePersonaNameFailed;
      final profilePending = controller.displayOwner.profilePending;
      final hiddenPresentation =
          controller.hasPassphraseWallet ||
          (controller.closingPassphrasePresentation &&
              controller.homeShowsPassphraseBadge);
      final count = controller.savedWalletCount;
      final signal = connections?.observation;
      final activeConnections = signal?.homeBlockingCauses.isNotEmpty ?? false;
      final connectionBlocked = controller.homeConnectionBlocked;
      final hidden = hiddenPresentation;
      final VoidCallback? explainHidden = hidden && !controller.busy
          ? () => unawaited(_showUnavailable())
          : null;
      final VoidCallback? explainConnection =
          connectionBlocked && !controller.busy
          ? () => unawaited(_showConnectionWarning())
          : null;
      final ios = Theme.of(context).platform == TargetPlatform.iOS;
      final offlineChecked =
          !ios &&
          signal?.support == ConnectionSupport.observed &&
          DeviceCheckProjection(
            observation: signal,
            support: ConnectionSupport.observed,
          ).allChecksSafe;
      const gap = SizedBox(height: 28);
      final page = Semantics(
        identifier: VaultSemanticIds.screenSettings,
        container: true,
        child: StepScaffold(
          key: PageStorageKey((
            'settings-scroll',
            controller.walletPresentationEpoch,
          )),
          title: l10n.settings,
          handlesSystemBack: false,
          animateContent: false,
          backFenced:
              widget.onBack == null &&
              (controller.busy || controller.accountNames.busy),
          navigationControl: widget.onBack == null
              ? null
              : BackChevron(
                  onPressed: widget.onBack,
                  identifier: widget.backIdentifier,
                ),
          onBack:
              widget.onBack ??
              () {
                if (!controller.busy && !controller.accountNames.busy) {
                  controller.selectSection(AppSection.home);
                }
              },
          content: _entryContent([
            _ProfileCard(
              loading: profilePending,
              name: personaFailed
                  ? ShellCopy.couldnTLoadTapToRetry
                  : profile.name,
              detail: personaFailed ? ShellCopy.checkWallet : profile.detail,
              shortId: personaFailed
                  ? null
                  : controller.walletDisplayIdentity?.shortId,
              avatar: personaFailed ? null : profile.avatar,
              avatarSize: _avatarSize,
              nameIsNotice: personaFailed || profile.nameIsNotice,
              onPressed: profilePending
                  ? null
                  : personaFailed
                  ? controller.busy
                        ? null
                        : () => unawaited(controller.refreshInventory())
                  : hidden
                  ? explainHidden
                  : controller.canManageWallet &&
                        controller.hasViewingContext &&
                        !controller.hasPassphraseWallet
                  ? () => unawaited(_editProfile())
                  : null,
            ),
            gap,
            _Section(
              label: l10n.walletLabel,
              children: [
                _Row(
                  icon: VaultIcons.qrCode,
                  title: l10n.connectVizorWallet,
                  identifier: VaultSemanticIds.settingsConnectWallet,
                  onDisabledPressed: explainConnection,
                  disabledReason: connectionBlocked
                      ? ScreenCopy.connectedToNetwork
                      : null,
                  onPressed: controller.canOpenAccountReveal
                      ? controller.openAccountReveal
                      : null,
                ),
                _Row(
                  icon: VaultIcons.layers,
                  title: ShellCopy.passphraseAccount,
                  identifier: VaultSemanticIds.passphraseEntry,
                  disabledReason: connectionBlocked
                      ? ScreenCopy.connectedToNetwork
                      : null,
                  onDisabledPressed: explainConnection,
                  onPressed: controller.canManageWallet && !connectionBlocked
                      ? controller.hasPassphraseWallet
                            ? () => unawaited(_confirmReturn())
                            : () => unawaited(controller.openPassphraseWallet())
                      : null,
                ),
                if (controller.passphraseMessage case final message?
                    when !isVaultToastCode(message))
                  _PreferenceNotice(text: AppCopy.message(message)),
                _Row(
                  icon: VaultIcons.add,
                  title: l10n.addAnotherVault,
                  value: count == null ? null : l10n.vaultCountOfFive(count),
                  identifier: VaultSemanticIds.settingsAddWallet,
                  disabledReason: count != null && count >= 5
                      ? l10n.fiveOfFiveVaults
                      : null,
                  onPressed:
                      controller.canManageWallet && (count == null || count < 5)
                      ? () => unawaited(controller.addWallet())
                      : null,
                ),
                _Row(
                  icon: VaultIcons.lock,
                  title: l10n.lockVault,
                  identifier: VaultSemanticIds.settingsLockWallet,
                  chevron: false,
                  onPressed: controller.canManageWallet
                      ? () => unawaited(controller.lockWallet())
                      : null,
                ),
              ],
            ),
            gap,
            _Section(
              label: l10n.security,
              children: [
                _Row(
                  valueIdentity: ValueKey((
                    VaultSemanticIds.settingsUnlockMethod,
                    _metadataGeneration,
                  )),
                  icon: switch (_currentUnlockSettings?.usesPassword) {
                    true => VaultIcons.password,
                    false => VaultIcons.pin,
                    null => VaultIcons.lock,
                  },
                  title: l10n.unlockMethod,
                  value: hidden
                      ? null
                      : _currentUnlockSettings?.credentialLabel ??
                            (_unlockSettingsReadFailed
                                ? ShellCopy.couldnTLoadTapToRetry
                                : ShellCopy.loading),
                  identifier: VaultSemanticIds.settingsUnlockMethod,
                  keepTitleOnOneLine: true,
                  onPressed: hidden
                      ? explainHidden
                      : controller.canManageWalletSecurity
                      ? () => unawaited(_openUnlockMethod())
                      : null,
                ),
                ..._vaultKeyboardRows(),
                _Row(
                  valueIdentity: ValueKey((
                    VaultSemanticIds.settingsSigning,
                    _metadataGeneration,
                  )),
                  icon: VaultIcons.sign,
                  title: l10n.askBeforeSigning,
                  identifier: VaultSemanticIds.settingsSigning,
                  keepTitleOnOneLine: true,
                  onPressed: hidden
                      ? explainHidden
                      : controller.canManageWalletSecurity
                      ? () => unawaited(_openSigningSettings())
                      : null,
                ),
                _Row(
                  valueIdentity: ValueKey((
                    VaultSemanticIds.settingsSecurityLog,
                    _metadataGeneration,
                  )),
                  icon: VaultIcons.history,
                  title: l10n.securityLog,
                  identifier: VaultSemanticIds.settingsSecurityLog,
                  onPressed: controller.canReadSecurityLog
                      ? () => unawaited(_openSecurityLog())
                      : null,
                ),
                _Row(
                  icon: VaultIcons.airplane,
                  title: l10n.offlineCheck,
                  value: activeConnections
                      ? l10n.online
                      : offlineChecked
                      ? l10n.offline
                      : l10n.checkManually,
                  pressedValueColor: c.ink,
                  valueWeight: activeConnections || offlineChecked
                      ? FontWeight.w600
                      : null,
                  valueMark: activeConnections
                      ? const WarnMark()
                      : offlineChecked
                      ? Icon(VaultIcons.shield, size: 20, color: c.ok)
                      : null,
                  valueColor: activeConnections
                      ? c.warnInk
                      : offlineChecked
                      ? c.ok
                      : null,
                  identifier: VaultSemanticIds.settingsProtection,
                  onPressed: controller.busy
                      ? null
                      : () => unawaited(
                          _push(_OfflineCheck(connections: connections)),
                        ),
                ),
                _Row(
                  icon: VaultIcons.lock,
                  title: l10n.autoLock,
                  value: switch (controller.autoLock.delay) {
                    final delay? => _autoLockLabel(delay),
                    null =>
                      controller.autoLock.busy
                          ? ShellCopy.loading
                          : l10n.checkSetting,
                  },
                  identifier: VaultSemanticIds.settingsAutoLock,
                  onPressed: controller.busy || controller.autoLock.busy
                      ? null
                      : () => unawaited(
                          _push(_AutoLockSettings(controller: controller)),
                        ),
                ),
              ],
            ),
            gap,
            _Section(
              label: l10n.display,
              children: [
                _Row(
                  icon: VaultIcons.contrast,
                  title: l10n.theme,
                  focusNode: _themeFocus,
                  keepFocusWhenDisabled: true,
                  value:
                      controller.appearance.confirmedSelection?.label ??
                      l10n.checkSetting,
                  identifier: VaultSemanticIds.settingsTheme,
                  onPressed: controller.appearance.busy
                      ? null
                      : () => unawaited(_showTheme()),
                ),
                _Row(
                  glyph: VaultGlyph.language,
                  title: l10n.language,
                  focusNode: _languageFocus,
                  keepFocusWhenDisabled: true,
                  value: switch (controller.language.confirmedSelection) {
                    final choice? => languageChoiceLabel(choice),
                    null => l10n.checkSetting,
                  },
                  identifier: VaultSemanticIds.settingsLanguage,
                  onPressed: controller.language.busy
                      ? null
                      : () => unawaited(_showLanguage()),
                ),
              ],
            ),
            gap,
            _Section(
              label: l10n.experimental,
              children: [
                _BoolRow(
                  icon: VaultIcons.experimental,
                  iconColor: c.warnInk,
                  title: l10n.testnet,
                  identifier: VaultSemanticIds.settingsTestnet,
                  value: kSignerNetwork == 'testnet',
                  available: controller.hasViewingContext,
                  changing: controller.networkBusy,
                  temporarilyBusy: controller.busy,
                  onChanged: hidden
                      ? (explainHidden == null ? null : (_) => explainHidden())
                      : controller.canSwitchNetwork
                      ? (on) => unawaited(_switchNetwork(on))
                      : null,
                ),
                if (_networkFailureContext ==
                        controller.walletDisplayContextToken ||
                    controller.networkSwitchFailed)
                  _PreferenceNotice(text: l10n.theNetworkCouldNotBeChanged),
                ..._experimentalRows(
                  controller.oneTimeAddressVerification,
                  title: l10n.verificationSetting,
                  icon: VaultIcons.oneTimeAddress,
                  identifier:
                      VaultSemanticIds.settingsOneTimeAddressVerification,
                  iconColor: c.warnInk,
                  recheckKey: 'one-time-address-verification-recheck',
                  onChanged: controller.setOneTimeAddressVerification,
                ),
              ],
            ),
            gap,
            _Section(
              label: l10n.about,
              children: [
                FutureBuilder<AppVersionMetadata?>(
                  future: _version,
                  initialData: controller.settingsPresentation?.version,
                  builder: (context, data) {
                    final version =
                        controller.settingsPresentation?.version ?? data.data;
                    return _Row(
                      key: ValueKey((
                        VaultSemanticIds.settingsOfflineUpdate,
                        _metadataGeneration,
                      )),
                      icon: VaultIcons.info,
                      title: l10n.aboutAndUpdateGuide,
                      value: version == null ? null : 'v${version.name}',
                      identifier: VaultSemanticIds.settingsOfflineUpdate,
                      onPressed: controller.canManageWallet
                          ? controller.openOfflineUpdate
                          : null,
                    );
                  },
                ),
              ],
            ),
            gap,
            _Section(
              children: [
                _Row(
                  icon: VaultIcons.delete,
                  title: l10n.removeThisVault,
                  iconColor: c.danger,
                  titleColor: c.danger,
                  pressedTitleColor: c.dangerGlint,
                  identifier: VaultSemanticIds.retirementEntry,
                  onPressed: hidden
                      ? explainHidden
                      : controller.canOpenRetirement
                      ? controller.openRetirement
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Center(
              child: Pressable(
                identifier: VaultSemanticIds.settingsPrivacyPolicy,
                semanticLabel: l10n.privacyPolicy,
                onPressed: controller.busy ? null : _showPrivacyPolicy,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        l10n.privacyPolicy,
                        textAlign: TextAlign.center,
                        style: context.type.footnote.copyWith(
                          color: c.inkSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        ),
      );
      return VaultTaskFrame(
        backgroundColor: c.canvas,
        // Reserve the title bar and a visible row of the scrolling list.
        minimum: VaultTaskMinimum.withoutDock(context, 60),
        child: page,
      );
    },
  );
}
