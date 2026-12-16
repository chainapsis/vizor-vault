import '../state/pin_shuffle_controller.dart';
import '../native/app_appearance_client.dart';
import '../state/app_appearance_controller.dart';
import '../state/password_keyboard_preference.dart';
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
  static const _avatarSize = 56.0;
  AppController get controller => widget.controller;
  bool _networkSelectionFailed = false;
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

  Future<void> _openSecurityLog() async {
    if (!controller.canReadSecurityLog) return;
    final epoch = controller.walletPresentationEpoch;
    try {
      final session = await WalletSelectionController.capture();
      if (!mounted ||
          epoch != controller.walletPresentationEpoch ||
          !controller.canReadSecurityLog) {
        return;
      }
      await _push(
        SecurityLogScreen(
          controller: controller,
          session: session,
          epoch: epoch,
          client: controller.securityLog,
        ),
      );
    } catch (_) {
      if (mounted &&
          epoch == controller.walletPresentationEpoch &&
          controller.canReadSecurityLog) {
        var retry = false;
        await _push(
          ListenableBuilder(
            listenable: controller,
            builder: (routeContext, _) =>
                epoch == controller.walletPresentationEpoch &&
                    controller.canReadSecurityLog
                ? SecurityLogFailure(
                    onClose: () => Navigator.of(routeContext).pop(),
                    onRetry: () {
                      retry = true;
                      Navigator.of(routeContext).pop();
                    },
                  )
                : const SizedBox.shrink(),
          ),
        );
        if (retry &&
            mounted &&
            epoch == controller.walletPresentationEpoch &&
            controller.canReadSecurityLog) {
          await _openSecurityLog();
        }
      }
    }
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
      _networkSelectionFailed = false;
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
    controller.removeListener(_loadUnlockSettingsWhenAvailable);
    _connectionWarning?.retire();
    super.dispose();
  }

  Future<void> _showTheme() async {
    await showVaultSheet<void>(
      context,
      builder: (sheetContext, close) => VaultSheetContents(
        title: 'Theme',
        onClose: close,
        child: _ThemeChoices(
          preference: controller.appearance,
          onSelected: () {
            if (sheetContext.mounted) close?.call();
          },
        ),
      ),
    );
    if (mounted) _themeFocus.requestFocus();
  }

  _ProfileSummary _currentProfile() {
    if (_retainingNetworkProfile) return _networkProfile!.profile;
    return controller.displayOwner.settingsProfile;
  }

  Future<T?> _showBoundSheet<T>({
    required String title,
    required WidgetBuilder content,
  }) async {
    final token = controller.walletDisplayContextToken;
    final owner = controller;
    final navigator = Navigator.of(context);
    ModalRoute<T>? route;
    bool current() =>
        mounted &&
        identical(controller, owner) &&
        owner.isActive &&
        owner.stage == AppStage.shell &&
        owner.hasViewingContext &&
        token == owner.walletDisplayContextToken;
    void retire() {
      if (current()) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final shown = route;
        if (navigator.mounted && shown?.isActive == true && !current()) {
          navigator.removeRoute(shown!);
        }
      });
    }

    owner.addListener(retire);
    try {
      return await showVaultDetailsSheet<T>(
        context,
        title: title,
        child: Builder(
          builder: (sheetContext) {
            route = ModalRoute.of<T>(sheetContext);
            if (!current()) retire();
            return content(sheetContext);
          },
        ),
      );
    } finally {
      owner.removeListener(retire);
    }
  }

  Future<void> _showUnavailable() => _showBoundSheet<void>(
    title: 'Not available in this vault',
    content: (sheetContext) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          "This option can't be used in the current vault.",
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: 16),
        VaultButton(
          label: 'Done',
          onPressed: () => Navigator.of(sheetContext).pop(),
        ),
      ],
    ),
  );

  Future<void> _confirmReturn() async {
    final token = controller.walletDisplayContextToken;
    final name = controller.returnVaultName;
    final baseName = name == null || name.isEmpty ? 'Vault' : name;
    final confirmed = await _showBoundSheet<bool>(
      title: 'Return to $baseName?',
      content: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'You can open a vault with an extra word again anytime.',
            style: sheetContext.type.callout.copyWith(
              color: sheetContext.colors.inkSecondary,
            ),
          ),
          const SizedBox(height: 16),
          VaultButton(
            label: 'Return',
            onPressed: () => Navigator.of(sheetContext).pop(true),
          ),
          const SizedBox(height: 8),
          VaultButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.of(sheetContext).pop(false),
          ),
        ],
      ),
    );
    if (mounted &&
        confirmed == true &&
        token == controller.walletDisplayContextToken) {
      await controller.closePassphraseWallet();
    }
  }

  void _loadPreferences() {
    if (!mounted) return;
    unawaited(controller.autoLock.load());
    unawaited(controller.oneTimeAddressVerification.load());
    _loadUnlockSettingsWhenAvailable();
  }

  void _loadUnlockSettingsWhenAvailable() {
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
    pageBuilder: (context, _, _) =>
        VaultPageTransition(identity: screen.runtimeType, child: screen),
  );

  Future<void> _showConnectionWarning() async {
    if (!mounted ||
        controller.busy ||
        !controller.homeConnectionBlocked ||
        _connectionWarning != null) {
      return;
    }
    final presentation = HomeConnectionWarningPresentation();
    _connectionWarning = presentation;
    try {
      await showHomeConnectionWarning(
        context,
        controller,
        presentation: presentation,
      );
    } finally {
      if (identical(_connectionWarning, presentation)) {
        _connectionWarning = null;
      }
    }
  }

  Future<void> _push(Widget screen) async {
    if (!mounted || _pushing || controller.busy) return;
    _pushing = true;
    try {
      await Navigator.of(context).push<void>(_settingsRoute(screen));
    } finally {
      _pushing = false;
    }
  }

  Future<void> _editProfile() async {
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
    unawaited(_push(WalletNamePage(controller: controller)));
  }

  Future<void> _switchNetwork(bool testnet) async {
    if (!controller.canSwitchNetwork ||
        testnet == (kSignerNetwork == 'testnet')) {
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    setState(() {
      _networkSelectionFailed = false;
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
      if (!mounted || epoch != controller.walletPresentationEpoch) return;
      await controller.switchNetwork(
        testnet,
        session: session,
        presentationEpoch: epoch,
      );
    } catch (_) {
      if (mounted && epoch == controller.walletPresentationEpoch) {
        setState(() => _networkSelectionFailed = true);
      }
    } finally {
      if (mounted) setState(() => _networkProfile = null);
    }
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
          signal?.wifi == ConnectionSetting.off &&
          signal?.bluetooth == ConnectionSetting.off &&
          signal?.locationServices == ConnectionSetting.off;
      const gap = SizedBox(height: 28);
      final page = _SettingsLayout(
        current: false,
        child: Semantics(
          identifier: VaultSemanticIds.screenSettings,
          container: true,
          child: StepScaffold(
            key: PageStorageKey((
              'settings-scroll',
              controller.walletPresentationEpoch,
            )),
            title: 'Settings',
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
                label: 'Vault',
                children: [
                  _Row(
                    icon: VaultIcons.qrCode,
                    title: 'Connect Vizor Wallet',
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
                    icon: VaultIcons.key,
                    title: 'Show secret passphrase',
                    identifier: VaultSemanticIds.phraseEntry,
                    onDisabledPressed: explainConnection,
                    disabledReason: connectionBlocked
                        ? ScreenCopy.connectedToNetwork
                        : null,
                    onPressed: connectionBlocked
                        ? null
                        : hidden
                        ? explainHidden
                        : controller.canViewRecoveryWords
                        ? controller.openPhraseView
                        : null,
                  ),
                  _Row(
                    icon: VaultIcons.layers,
                    title: 'Open with extra word',
                    identifier: VaultSemanticIds.passphraseEntry,
                    disabledReason: connectionBlocked
                        ? ScreenCopy.connectedToNetwork
                        : null,
                    onDisabledPressed: explainConnection,
                    onPressed: controller.canManageWallet && !connectionBlocked
                        ? controller.hasPassphraseWallet
                              ? () => unawaited(_confirmReturn())
                              : () =>
                                    unawaited(controller.openPassphraseWallet())
                        : null,
                  ),
                  if (controller.passphraseMessage case final message?
                      when !isVaultToastCode(message))
                    _PreferenceNotice(text: AppCopy.message(message)),
                  _Row(
                    icon: VaultIcons.add,
                    title: 'Add another vault',
                    value: count == null ? null : '$count of 5',
                    identifier: VaultSemanticIds.settingsAddWallet,
                    disabledReason: count != null && count >= 5
                        ? '5 of 5 vaults'
                        : null,
                    onPressed:
                        controller.canManageWallet &&
                            (count == null || count < 5)
                        ? () => unawaited(controller.addWallet())
                        : null,
                  ),
                  _Row(
                    icon: VaultIcons.lock,
                    title: 'Lock Vizor Vault',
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
                label: 'Security',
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
                    title: 'Unlock method',
                    identifier: VaultSemanticIds.settingsUnlockMethod,
                    keepTitleOnOneLine: true,
                    onPressed: hidden
                        ? explainHidden
                        : controller.canManageWalletSecurity
                        ? () => unawaited(_openUnlockMethod())
                        : null,
                  ),
                  ListenableBuilder(
                    listenable: controller.pinShuffle,
                    builder: (context, _) {
                      final pref = controller.pinShuffle;
                      if (pref.error == PinShuffleCopy.readError) {
                        return _Row(
                          icon: VaultIcons.shuffle,
                          title: PinShuffleCopy.readError,
                          value: 'Try again',
                          identifier: VaultSemanticIds.settingsPinShuffle,
                          onPressed: pref.busy
                              ? null
                              : () => unawaited(pref.load()),
                        );
                      }
                      return _SettingsLayout(
                        current: false,
                        child: _BoolRow(
                          icon: VaultIcons.shuffle,
                          title: PinShuffleCopy.title,
                          identifier: VaultSemanticIds.settingsPinShuffle,
                          detail: pref.error ?? PinShuffleCopy.scope,
                          value: pref.enabled,
                          available: true,
                          changing: pref.busy,
                          onChanged: pref.busy || controller.busy
                              ? null
                              : (value) => unawaited(pref.set(value)),
                        ),
                      );
                    },
                  ),
                  _SettingsLayout(
                    current: false,
                    child: _Row(
                      valueIdentity: ValueKey((
                        VaultSemanticIds.settingsSigning,
                        _metadataGeneration,
                      )),
                      icon: VaultIcons.sign,
                      title: 'Ask before signing',
                      identifier: VaultSemanticIds.settingsSigning,
                      keepTitleOnOneLine: true,
                      onPressed: hidden
                          ? explainHidden
                          : controller.canManageWalletSecurity
                          ? () => unawaited(_openSigningSettings())
                          : null,
                    ),
                  ),
                  _Row(
                    valueIdentity: ValueKey((
                      VaultSemanticIds.settingsSecurityLog,
                      _metadataGeneration,
                    )),
                    icon: VaultIcons.history,
                    title: 'Security log',
                    identifier: VaultSemanticIds.settingsSecurityLog,
                    onPressed: controller.canReadSecurityLog
                        ? () => unawaited(_openSecurityLog())
                        : null,
                  ),
                  _Row(
                    icon: VaultIcons.airplane,
                    title: 'Offline check',
                    value: activeConnections
                        ? 'Online'
                        : offlineChecked
                        ? 'Offline'
                        : 'Check manually',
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
                    title: 'Auto-lock',
                    value: switch (controller.autoLock.delay) {
                      final delay? => _autoLockLabel(delay),
                      null =>
                        controller.autoLock.busy
                            ? ShellCopy.loading
                            : 'Check setting',
                    },
                    identifier: VaultSemanticIds.settingsAutoLock,
                    onPressed: controller.busy || controller.autoLock.busy
                        ? null
                        : () => unawaited(
                            _push(_AutoLockSettings(controller: controller)),
                          ),
                  ),
                  ListenableBuilder(
                    listenable: controller.passwordKeyboard,
                    builder: (context, _) {
                      final pref = controller.passwordKeyboard;
                      final value = pref.enabled;
                      if (value == null) {
                        return _Row(
                          icon: VaultIcons.keyboard,
                          title: PasswordKeyboardPreference.title,
                          value: pref.busy
                              ? ShellCopy.loading
                              : ShellCopy.couldnTLoadTapToRetry,
                          identifier: VaultSemanticIds.settingsPasswordKeyboard,
                          onPressed: pref.busy || controller.busy
                              ? null
                              : pref.load,
                        );
                      }
                      return _BoolRow(
                        icon: VaultIcons.keyboard,
                        title: PasswordKeyboardPreference.title,
                        detail: pref.saveFailed
                            ? 'Couldn’t save the setting. Try again.'
                            : PasswordKeyboardPreference.detail,
                        identifier: VaultSemanticIds.settingsPasswordKeyboard,
                        value: value,
                        available: true,
                        changing: pref.busy,
                        onChanged: controller.busy || pref.busy
                            ? null
                            : pref.set,
                      );
                    },
                  ),
                ],
              ),
              gap,
              _Section(
                label: 'Display',
                children: [
                  _Row(
                    icon: VaultIcons.contrast,
                    title: 'Theme',
                    focusNode: _themeFocus,
                    keepFocusWhenDisabled: true,
                    value:
                        controller.appearance.confirmedSelection?.label ??
                        'Check setting',
                    identifier: VaultSemanticIds.settingsTheme,
                    onPressed: controller.appearance.busy
                        ? null
                        : () => unawaited(_showTheme()),
                  ),
                ],
              ),
              gap,
              _Section(
                label: 'Experimental',
                children: [
                  _BoolRow(
                    icon: VaultIcons.experimental,
                    iconColor: c.warnInk,
                    title: 'Testnet',
                    identifier: VaultSemanticIds.settingsTestnet,
                    value: kSignerNetwork == 'testnet',
                    available: controller.hasViewingContext,
                    changing: controller.networkBusy,
                    temporarilyBusy: controller.busy,
                    onChanged: hidden
                        ? (explainHidden == null
                              ? null
                              : (_) => explainHidden())
                        : controller.canSwitchNetwork
                        ? (on) => unawaited(_switchNetwork(on))
                        : null,
                  ),
                  if (_networkSelectionFailed || controller.networkSwitchFailed)
                    const _PreferenceNotice(
                      text: 'The network could not be changed. Try again.',
                    ),
                  ..._experimentalRows(
                    controller.oneTimeAddressVerification,
                    title: 'One-time address signing',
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
                label: 'About',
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
                        title: 'About & update guide',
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
                    title: 'Remove this vault',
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
            ]),
          ),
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

String _autoLockLabel(AutoLockDelay delay) => switch (delay) {
  AutoLockDelay.immediately => 'Immediately',
  AutoLockDelay.thirtySeconds => 'After 30 seconds',
  AutoLockDelay.oneMinute => 'After 1 minute',
};

class _ThemeChoices extends StatefulWidget {
  const _ThemeChoices({required this.preference, required this.onSelected});
  final AppAppearanceController preference;
  final VoidCallback onSelected;

  @override
  State<_ThemeChoices> createState() => _ThemeChoicesState();
}

class _ThemeChoicesState extends State<_ThemeChoices> {
  final _focus = {for (final mode in AppAppearance.values) mode: FocusNode()};

  @override
  void initState() {
    super.initState();
    if (!widget.preference.ready && !widget.preference.busy) {
      unawaited(widget.preference.load());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus[widget.preference.selection ?? AppAppearance.system]!
            .requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _key(AppAppearance mode, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (step == 0) return KeyEventResult.ignored;
    if (!widget.preference.busy && widget.preference.ready) {
      final next = AppAppearance
          .values[(mode.index + step) % AppAppearance.values.length];
      _focus[next]!.requestFocus();
      unawaited(widget.preference.set(next));
    }
    return KeyEventResult.handled;
  }

  Future<void> _select(AppAppearance mode) async {
    final confirmed = await widget.preference.set(mode);
    if (mounted && confirmed) widget.onSelected();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.preference,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Applies to this app on this device.',
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: VaultSheetTokens.titleGap),
        _Section(
          children: [
            for (final mode in AppAppearance.values)
              MergeSemantics(
                child: Semantics(
                  checked: widget.preference.selection == mode,
                  inMutuallyExclusiveGroup: true,
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) => _key(mode, event),
                    child: _Row(
                      focusNode: _focus[mode],
                      keepFocusWhenDisabled: true,
                      title: mode.label,
                      value: widget.preference.selection == mode
                          ? 'Selected'
                          : null,
                      identifier: 'vault.settings.theme.${mode.name}',
                      chevron: false,
                      onPressed:
                          widget.preference.busy || !widget.preference.ready
                          ? null
                          : () => unawaited(_select(mode)),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (widget.preference.failure != null) ...[
          const SizedBox(height: VaultSheetTokens.titleGap),
          _PreferenceNotice(
            text: widget.preference.failure == AppAppearanceFailure.read
                ? 'This setting could not be checked. Try again.'
                : 'Couldn’t confirm the change. Check the setting again.',
          ),
          VaultButton(
            label: ShellCopy.checkSettingAgain,
            onPressed: widget.preference.busy
                ? null
                : () => unawaited(widget.preference.load()),
          ),
        ],
      ],
    ),
  );
}

class _AutoLockSettings extends StatefulWidget {
  const _AutoLockSettings({required this.controller});
  final AppController controller;

  @override
  State<_AutoLockSettings> createState() => _AutoLockSettingsState();
}

class _AutoLockSettingsState extends State<_AutoLockSettings> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.autoLock.load());
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final preference = widget.controller.autoLock;
      final enabled =
          widget.controller.isActive &&
          !widget.controller.busy &&
          !preference.busy;
      final page = _SettingsLayout(
        current: false,
        child: StepScaffold(
          title: 'Auto-lock',
          backFenced: preference.changing,
          onBack: () => Navigator.of(context).pop(),
          content: [
            Text(
              'Choose when this vault locks after you leave the app.',
              style: context.type.body,
            ),
            const SizedBox(height: 20),
            _Section(
              children: [
                for (final delay in AutoLockDelay.values)
                  MergeSemantics(
                    child: Semantics(
                      checked: preference.delay == delay,
                      inMutuallyExclusiveGroup: true,
                      child: _Row(
                        title: _autoLockLabel(delay),
                        identifier: 'vault.settings.auto_lock.${delay.name}',
                        value: preference.delay == delay ? 'Selected' : null,
                        chevron: false,
                        onPressed: enabled
                            ? () => unawaited(
                                widget.controller.setAutoLock(delay),
                              )
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              'Locking this phone always locks Vizor Vault immediately. Secret input clears as soon as you leave the app.',
              style: context.type.callout.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
            if (preference.failure case final failure?) ...[
              const SizedBox(height: 20),
              _PreferenceNotice(
                text: failure == AutoLockSettingFailure.read
                    ? 'Couldn’t read Auto-lock. Check the setting again.'
                    : 'Couldn’t confirm the change. Check the setting again.',
              ),
              VaultButton(
                label: ShellCopy.checkSettingAgain,
                onPressed: enabled ? () => unawaited(preference.load()) : null,
              ),
            ],
          ],
        ),
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep the title bar and a scrollable delay option in a clear pane.
        minimum: VaultTaskMinimum.withoutDock(context, 60),
        child: page,
      );
    },
  );
}

class _Section extends StatelessWidget {
  const _Section({required this.children, this.label});
  final List<Widget> children;
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsSection(label: label, children: children);
    }
    final c = context.colors;
    final radius = BorderRadius.circular(VaultRadius.card);
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 10),
            child: Semantics(
              header: true,
              child: Text(
                label!,
                style: t.callout.copyWith(color: c.inkSecondary),
              ),
            ),
          ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(borderRadius: radius),
            shadows: VaultShadows.raised(c),
          ),
          child: ClipRSuperellipse(
            borderRadius: radius,
            child: Column(
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i != 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: SizedBox(
                        width: double.infinity,
                        height: .5,
                        child: ColoredBox(color: c.hairline),
                      ),
                    ),
                  child,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.loading,
    required this.name,
    required this.detail,
    required this.shortId,
    required this.avatar,
    required this.avatarSize,
    required this.nameIsNotice,
    required this.onPressed,
  });
  final bool loading;
  final String name, detail;
  final String? shortId;
  final AccountAvatar? avatar;
  final double avatarSize;
  final bool nameIsNotice;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    if (loading) {
      return Semantics(
        identifier: VaultSemanticIds.settingsName,
        label: ShellCopy.loading,
        enabled: false,
        container: true,
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
            shadows: VaultShadows.raised(c),
          ),
          child: Row(
            children: [
              Container(
                width: avatarSize,
                height: avatarSize,
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FractionallySizedBox(
                      widthFactor: .6,
                      child: ColoredBox(
                        color: c.surfaceSunken,
                        child: const SizedBox(height: 20),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: .4,
                      child: ColoredBox(
                        color: c.surfaceSunken,
                        child: const SizedBox(height: 14),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Pressable(
      identifier: VaultSemanticIds.settingsName,
      semanticLabel: [
        name,
        if (shortId case final id?)
          'Vault ID ${id.replaceAll(' ', '').split('').join(' ')}',
        detail,
        if (avatar case final picture?) picture.label,
      ].join('. '),
      scale: .98,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        padding: const EdgeInsets.all(18),
        decoration: ShapeDecoration(
          color: pressed ? c.surfaceSunken : c.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(VaultRadius.card),
          ),
          shadows: VaultShadows.raised(c),
        ),
        child: Row(
          children: [
            AccountAvatarImage(avatar: avatar, size: avatarSize),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: nameIsNotice ? null : 2,
                    overflow: nameIsNotice ? null : TextOverflow.ellipsis,
                    style: t.title2.copyWith(color: c.ink),
                  ),
                  const SizedBox(height: 2),
                  Swap(
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.disclosure,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      shortId ?? detail,
                      key: ValueKey(shortId ?? detail),
                      style: t.callout.copyWith(
                        color: c.inkSecondary,
                        fontFeatures: shortId == null
                            ? null
                            : const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            SizedBox.square(
              dimension: 24,
              child: Icon(
                VaultIcons.chevronRight,
                size: 24,
                color: c.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.title,
    this.identifier,
    this.icon,
    this.value,
    this.keepTitleOnOneLine = false,
    this.iconColor,
    this.titleColor,
    this.pressedTitleColor,
    this.valueColor,
    this.pressedValueColor,
    this.valueMark,
    this.valueWeight,
    this.chevron = true,
    this.onPressed,
    this.onDisabledPressed,
    this.disabledReason,
    this.valueIdentity,
    this.focusNode,
    this.keepFocusWhenDisabled = false,
  });
  final String title;
  final FocusNode? focusNode;
  final bool keepFocusWhenDisabled;
  final String? identifier;
  final IconData? icon;
  final String? value;
  static const valueMaxWidth = 132.0;
  final bool keepTitleOnOneLine;
  final Color? iconColor;
  final Color? titleColor;
  final Color? pressedTitleColor;
  final Color? valueColor;
  final Color? pressedValueColor;
  final Widget? valueMark;
  final FontWeight? valueWeight;
  final bool chevron;
  final VoidCallback? onPressed;
  final VoidCallback? onDisabledPressed;
  final String? disabledReason;
  final Object? valueIdentity;

  @override
  Widget build(BuildContext context) {
    final row = AnimatedOpacity(
      opacity: onPressed == null && disabledReason != null ? .4 : 1,
      duration: VaultMotion.reduced(context)
          ? Duration.zero
          : VaultMotion.disclosure,
      curve: VaultMotion.easeOut,
      child: KeyedSubtree(
        key: ValueKey(valueIdentity),
        child: _buildRow(context),
      ),
    );
    final explainsDisabled = onPressed == null && onDisabledPressed != null;
    return Semantics(
      identifier: explainsDisabled ? identifier : null,
      label: explainsDisabled ? title : null,
      hint: explainsDisabled ? disabledReason : null,
      button: explainsDisabled ? true : null,
      enabled: explainsDisabled ? false : null,
      onTap: explainsDisabled ? onDisabledPressed : null,
      excludeSemantics: explainsDisabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: explainsDisabled ? onDisabledPressed : null,
        child: row,
      ),
    );
  }

  Widget _buildRow(BuildContext context) {
    final controlIdentifier = onPressed == null && onDisabledPressed != null
        ? null
        : identifier;
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsRow(
        title: title,
        identifier: controlIdentifier,
        icon: icon,
        value: value,
        valueMaxWidth: valueMaxWidth,
        keepTitleOnOneLine: keepTitleOnOneLine,
        iconColor: iconColor,
        titleColor: titleColor,
        pressedTitleColor: pressedTitleColor,
        valueColor: valueColor,
        pressedValueColor: pressedValueColor,
        chevron: chevron,
        onPressed: onPressed,
        focusNode: focusNode,
        keepFocusWhenDisabled: keepFocusWhenDisabled,
      );
    }
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: controlIdentifier,
      focusNode: focusNode,
      keepFocusWhenDisabled: keepFocusWhenDisabled,
      semanticLabel: value == null ? title : '$title, $value',
      scale: 1,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: TickerMode.valuesOf(context).enabled
            ? VaultMotion.press
            : Duration.zero,
        curve: VaultMotion.easeOut,
        color: pressed ? c.surfaceSunken : c.surface,
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: LayoutBuilder(
          builder: (context, outer) {
            final leading = icon == null
                ? null
                : SizedBox(
                    width: 26,
                    child: Icon(icon, size: 24, color: iconColor ?? c.ink),
                  );
            final trailing = chevron
                ? Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary)
                : null;
            var longest = 0.0;
            for (final word in title.split(RegExp(r'\s+'))) {
              final painter = TextPainter(
                text: TextSpan(
                  text: word,
                  style: t.callout.copyWith(
                    fontWeight: MediaQuery.boldTextOf(context)
                        ? FontWeight.bold
                        : FontWeight.w500,
                  ),
                ),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
              )..layout();
              if (painter.width > longest) longest = painter.width;
              painter.dispose();
            }
            final narrow =
                longest >
                outer.maxWidth -
                    (leading == null ? 0 : 40) -
                    (trailing == null ? 0 : 30);
            final content = LayoutBuilder(
              builder: (context, box) {
                final titleStyle = t.callout.copyWith(
                  fontWeight: FontWeight.w500,
                  color:
                      (pressed ? pressedTitleColor : null) ??
                      titleColor ??
                      c.ink,
                );
                final valueStyle = t.callout.copyWith(
                  fontWeight: valueWeight,
                  color:
                      (pressed ? pressedValueColor : null) ??
                      valueColor ??
                      c.inkSecondary,
                );
                double widthOf(String text, TextStyle style) {
                  final painter = TextPainter(
                    text: TextSpan(
                      text: text,
                      style: style.copyWith(
                        fontWeight: MediaQuery.boldTextOf(context)
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                    textScaler: MediaQuery.textScalerOf(context),
                    textDirection: Directionality.of(context),
                  )..layout();
                  final width = painter.width;
                  painter.dispose();
                  return width;
                }

                final titleText = Text(
                  title,
                  key: ValueKey(title),
                  style: titleStyle,
                );
                final Widget label = titleText;
                final text = value;
                if (text == null) return label;
                final markWidth = valueMark == null ? 0.0 : 26.0;
                final naturalValue = widthOf(text, valueStyle) + markWidth;
                final preserveTitle =
                    keepTitleOnOneLine &&
                    MediaQuery.textScalerOf(context).scale(16) <= 20;
                final valueBudget = preserveTitle
                    ? (box.maxWidth - widthOf(title, titleStyle) - 12).clamp(
                        0.0,
                        valueMaxWidth,
                      )
                    : valueMaxWidth;
                final valueWidth = naturalValue.clamp(0.0, valueBudget);
                final longestValueWord = text
                    .split(RegExp(r'\s+'))
                    .map((word) => widthOf(word, valueStyle))
                    .fold(0.0, (a, b) => a > b ? a : b);
                final titleWidth = box.maxWidth - valueWidth - 12;
                final largestWord = title
                    .split(RegExp(r'\s+'))
                    .map((word) => widthOf(word, titleStyle))
                    .fold(0.0, (a, b) => a > b ? a : b);
                final stacked =
                    (preserveTitle && valueBudget < longestValueWord) ||
                    titleWidth < largestWord ||
                    (MediaQuery.textScalerOf(context).scale(16) > 20 &&
                        widthOf(title, titleStyle) + naturalValue + 12 >
                            box.maxWidth);
                Widget valueView() => Swap(
                  alignment: stacked
                      ? AlignmentDirectional.centerStart
                      : AlignmentDirectional.centerEnd,
                  child: Row(
                    key: ValueKey((text, valueColor)),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (valueMark != null) ...[
                        ExcludeSemantics(child: valueMark!),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          text,
                          textAlign: stacked ? TextAlign.start : TextAlign.end,
                          style: valueStyle,
                        ),
                      ),
                    ],
                  ),
                );
                if (stacked) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [label, const SizedBox(height: 8), valueView()],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: label),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: valueBudget),
                      child: valueView(),
                    ),
                  ],
                );
              },
            );
            if (narrow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [?leading, const Spacer(), ?trailing]),
                  const SizedBox(height: 8),
                  content,
                ],
              );
            }
            return Row(
              children: [
                if (leading != null) ...[leading, const SizedBox(width: 14)],
                Expanded(child: content),
                if (trailing != null) ...[const SizedBox(width: 6), trailing],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _PreferenceNotice extends StatelessWidget {
  const _PreferenceNotice({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
    child: Semantics(
      liveRegion: true,
      child: Text(text, style: context.type.callout),
    ),
  );
}

class _BoolRow extends StatelessWidget {
  const _BoolRow({
    required this.icon,
    required this.title,
    required this.identifier,
    required this.value,
    required this.onChanged,
    required this.available,
    this.iconColor,
    this.detail,
    this.changing = false,
    this.temporarilyBusy = false,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final bool changing, temporarilyBusy;
  final String identifier;
  final bool value, available;
  final ValueChanged<bool>? onChanged;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final unavailable =
        onChanged == null && !available && !changing && !temporarilyBusy;
    final row = Opacity(
      opacity: unavailable ? .4 : 1,
      child: _buildRow(context),
    );
    return row;
  }

  Widget _buildRow(BuildContext context) {
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsBoolRow(
        icon: icon,
        title: title,
        identifier: identifier,
        value: value,
        available: available,
        onChanged: onChanged,
        iconColor: iconColor,
        detail: detail,
        changing: changing,
      );
    }
    final c = context.colors;
    final changed = onChanged;
    final labelColor = available ? c.ink : c.inkSecondary;
    final flip = changed == null
        ? null
        : (bool next) {
            Haptics.toggle();
            changed(next);
          };
    return Semantics(
      identifier: identifier,
      label: title,
      hint: detail,
      toggled: value,
      enabled: flip != null,
      onTap: flip == null ? null : () => flip(!value),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: flip == null ? null : () => flip(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
            child: LayoutBuilder(
              builder: (context, box) {
                final style = context.type.callout;
                final scaler = MediaQuery.textScalerOf(context);
                var widestWord = 0.0;
                for (final word in [
                  title,
                  ?detail,
                ].join(' ').split(RegExp(r'\s+'))) {
                  final painter = TextPainter(
                    text: TextSpan(text: word, style: style),
                    textScaler: scaler,
                    textDirection: Directionality.of(context),
                  )..layout();
                  if (painter.width > widestWord) widestWord = painter.width;
                  painter.dispose();
                }
                // Current Material3 adaptive control: 60pt width plus 4pt padding per side.
                final stacked = widestWord > box.maxWidth - 26 - 14 - 10 - 68;
                final control = VaultSettingsToggle(
                  value: value,
                  available: available,
                  onChanged: flip,
                  changing: changing,
                );
                final label = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: style.copyWith(
                        fontWeight: FontWeight.w500,
                        color: labelColor,
                      ),
                    ),
                    if (detail case final subtitle?)
                      Text(
                        subtitle,
                        style: style.copyWith(color: c.inkSecondary),
                      ),
                    if (stacked) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: control,
                      ),
                    ],
                  ],
                );
                return Row(
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(
                        top: stacked
                            ? ((scaler.scale(22) - 24) / 2).clamp(
                                0,
                                double.infinity,
                              )
                            : 0,
                      ),
                      child: SizedBox(
                        width: 26,
                        child: Icon(
                          icon,
                          size: 24,
                          color: iconColor ?? labelColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(child: label),
                    if (!stacked) ...[const SizedBox(width: 10), control],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

enum _UnlockSettingsReadState { loading, available, failed }

class _UnlockMethodSettings extends StatefulWidget {
  const _UnlockMethodSettings({
    required this.controller,
    required this.initialReadFailed,
    this.initial,
  });

  final AppController controller;
  final VaultUnlockSettings? initial;
  final bool initialReadFailed;

  @override
  State<_UnlockMethodSettings> createState() => _UnlockMethodSettingsState();
}

class _UnlockMethodSettingsState extends State<_UnlockMethodSettings> {
  late final int _epoch = widget.controller.walletPresentationEpoch;
  late VaultUnlockSettings? _settings = widget.initial;
  late _UnlockSettingsReadState _readState = widget.initial != null
      ? _UnlockSettingsReadState.available
      : widget.initialReadFailed
      ? _UnlockSettingsReadState.failed
      : _UnlockSettingsReadState.loading;
  bool _reading = false;
  bool _readAgain = false;
  bool _applying = false;
  bool _applyingInactive = false;
  Completer<void>? _readFinished;
  Completer<void>? _readResume;
  int _readGeneration = 0;

  bool get _current =>
      mounted &&
      _epoch == widget.controller.walletPresentationEpoch &&
      widget.controller.stage == AppStage.shell &&
      widget.controller.section == AppSection.settings &&
      !widget.controller.hasPassphraseWallet;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current) unawaited(_refresh());
    });
  }

  void _controllerChanged() {
    if (_applying && !widget.controller.isActive) _applyingInactive = true;
    // Even a completed native OS prompt can precede Flutter's focus return.
    // A read interrupted by inactivity needs a fresh authoritative observation.
    if (_reading && !widget.controller.isActive) _readAgain = true;
    if (!_current || widget.controller.isActive) {
      final resume = _readResume;
      _readResume = null;
      resume?.complete();
    }
  }

  Future<bool> _waitForActiveRead() async {
    while (_current && !widget.controller.isActive) {
      await (_readResume ??= Completer<void>()).future;
    }
    return _current;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    final resume = _readResume;
    _readResume = null;
    resume?.complete();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_reading) {
      _readAgain = true;
      // A mutation may overlap an earlier metadata read. Keep its input fence
      // until that read and the queued authoritative refresh both finish.
      await _readFinished!.future;
      return;
    }
    _reading = true;
    final finished = _readFinished = Completer<void>();
    try {
      do {
        // Inactive admission is "not yet", not a failed native read. The
        // applying fence remains until this exact page can observe readback.
        if (!await _waitForActiveRead()) return;
        final generation = _readGeneration;
        _readAgain = false;
        if (_readState == _UnlockSettingsReadState.failed && mounted) {
          setState(() => _readState = _UnlockSettingsReadState.loading);
        }
        VaultUnlockSettings? settings;
        try {
          settings = await widget.controller.readVaultUnlockSettings();
        } catch (_) {
          settings = null;
        }
        if (!_readAgain && generation == _readGeneration && _current) {
          setState(() {
            _settings = settings;
            _readState = settings == null
                ? _UnlockSettingsReadState.failed
                : _UnlockSettingsReadState.available;
          });
        }
      } while (_readAgain && _current);
    } finally {
      _reading = false;
      _readFinished = null;
      finished.complete();
    }
  }

  Future<void> _apply(Future<void> Function(Future<void>) action) async {
    if (_applying || !widget.controller.canManageWalletSecurity) {
      return;
    }
    setState(() {
      // An earlier read can return a rejected old native revision while the
      // OS action is pending. Keep the known row until the fresh readback.
      ++_readGeneration;
      _applying = true;
      _applyingInactive = false;
    });
    final presentation = Completer<void>();
    try {
      await action(presentation.future);
      if (mounted) await _refresh();
    } finally {
      if (mounted) setState(() => _applying = false);
      presentation.complete();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (_applying && _applyingInactive) {
        return const WalletEntryPublicScreen(
          state: WalletEntryPublicState.waiting,
        );
      }
      final settings = _epoch == controller.walletPresentationEpoch
          ? _settings
          : null;
      final readState = _epoch == controller.walletPresentationEpoch
          ? _readState
          : _UnlockSettingsReadState.loading;
      final fenced = _applying || controller.busy;
      final active =
          settings != null && !fenced && controller.canManageWalletSecurity;
      final page = _SettingsLayout(
        current: false,
        child: StepScaffold(
          title: 'Unlock method',
          backFenced: fenced,
          onBack: () {
            if (!_applying && !controller.busy) {
              Navigator.of(context).pop();
            }
          },
          content: [
            _Section(
              children: [
                _Row(
                  icon: settings == null
                      ? VaultIcons.lock
                      : settings.usesPassword
                      ? VaultIcons.password
                      : VaultIcons.pin,
                  iconColor: settings == null
                      ? context.colors.inkSecondary
                      : null,
                  titleColor: settings == null
                      ? context.colors.inkSecondary
                      : null,
                  chevron: settings != null,
                  title: switch (settings?.usesPassword) {
                    true => 'Change password',
                    false => 'Change PIN',
                    null => ShellCopy.changePasscode,
                  },
                  value: settings?.credentialLabel,
                  identifier: VaultSemanticIds.settingsChangePasscode,
                  onPressed: active
                      ? () => unawaited(
                          _apply(
                            (presentation) => controller.changeVaultCredential(
                              resultPresentation: presentation,
                            ),
                          ),
                        )
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 26),
            _Section(
              label: 'Extra security',
              children: [
                switch (readState) {
                  _UnlockSettingsReadState.loading => _Row(
                    icon: VaultIcons.shield,
                    title: 'Biometrics',
                    value: ShellCopy.loading,
                    identifier: VaultSemanticIds.settingsBiometrics,
                    chevron: false,
                  ),
                  _UnlockSettingsReadState.failed => _Row(
                    icon: VaultIcons.shield,
                    title: 'Biometrics',
                    value: ShellCopy.couldnTLoadTapToRetry,
                    identifier: VaultSemanticIds.settingsBiometrics,
                    onPressed: controller.canManageWalletSecurity
                        ? () => unawaited(_refresh())
                        : null,
                  ),
                  _UnlockSettingsReadState.available => _BoolRow(
                    icon: VaultIcons.shield,
                    title: settings!.biometricName,
                    detail: settings.biometricAvailable == false
                        ? ShellCopy.biometricUnavailable(
                            settings.biometricName,
                            android:
                                Theme.of(context).platform ==
                                TargetPlatform.android,
                          )
                        : 'An extra check after your PIN or password.',
                    identifier: VaultSemanticIds.settingsBiometrics,
                    value: settings.biometricEnabled,
                    available:
                        settings.biometricAvailable ||
                        settings.biometricEnabled,
                    changing: _applying,
                    onChanged:
                        active &&
                            (settings.biometricAvailable ||
                                settings.biometricEnabled)
                        ? (_) => unawaited(
                            _apply(
                              (presentation) =>
                                  controller.configureVaultBiometrics(
                                    biometricName: settings.biometricName,
                                    resultPresentation: presentation,
                                  ),
                            ),
                          )
                        : null,
                  ),
                },
                if (controller.walletSecurityMessage case final message?
                    when !isVaultToastCode(message))
                  _PreferenceNotice(text: AppCopy.message(message)),
              ],
            ),
          ],
        ),
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep the title bar and one scrollable settings row in a clear pane.
        minimum: VaultTaskMinimum.withoutDock(context, 60),
        child: page,
      );
    },
  );
}

class _OfflineCheck extends StatefulWidget {
  const _OfflineCheck({required this.connections});
  final ConnectionStateController? connections;

  @override
  State<_OfflineCheck> createState() => _OfflineCheckState();
}

class _OfflineCheckState extends State<_OfflineCheck> {
  final _confirmed = <DeviceCheckId>{};

  DeviceCheckProjection get _projection => DeviceCheckProjection(
    observation: widget.connections?.observation,
    support:
        widget.connections?.service.support ?? ConnectionSupport.staticOnly,
  );

  @override
  void initState() {
    super.initState();
    widget.connections?.addListener(_observationsChanged);
  }

  @override
  void didUpdateWidget(_OfflineCheck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connections != widget.connections) {
      oldWidget.connections?.removeListener(_observationsChanged);
      widget.connections?.addListener(_observationsChanged);
      _confirmed.retainAll(_projection.manual);
    }
  }

  @override
  void dispose() {
    widget.connections?.removeListener(_observationsChanged);
    super.dispose();
  }

  void _observationsChanged() {
    if (mounted) setState(() => _confirmed.retainAll(_projection.manual));
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.connections?.observation;
    final checks = _projection;
    final blocking = data?.homeBlockingCauses.isNotEmpty ?? false;
    final noPath =
        data?.support == ConnectionSupport.iosPath &&
        data?.networkStatus == NetworkConnectionStatus.notDetected;
    final complete =
        checks.manual.isEmpty &&
        checks.observed.isNotEmpty &&
        checks.observed.every(deviceCheckIsSafe);
    final heading = blocking
        ? 'This phone is not offline'
        : noPath
        ? 'No connection detected'
        : complete
        ? 'Connection settings checked'
        : 'Check this phone';
    final sections = DeviceCheckGroups(
      checks: checks,
      groupGap: 16,
      confirmed: _confirmed.contains,
      onToggle: (id) => setState(() {
        if (!_confirmed.add(id)) _confirmed.remove(id);
      }),
    ).sections;
    void done() => Navigator.of(context).pop();
    final page = StepScaffold(
      centered: true,
      onBack: done,
      hero: Column(
        children: [
          if (!blocking && !complete)
            Container(
              key: const ValueKey('offline-check-manual-mark'),
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: context.colors.surfaceSunken,
                shape: BoxShape.circle,
              ),
              child: Icon(
                VaultIcons.airplane,
                size: 24,
                color: context.colors.inkSecondary,
              ),
            )
          else
            ConnectionSignalPanel(
              signal: blocking
                  ? ConnectionSignal.active
                  : complete
                  ? ConnectionSignal.observedOff
                  : ConnectionSignal.manual,
            ),
          const SizedBox(height: 24),
          Swap(
            duration: VaultMotion.base,
            rise: 4,
            child: BalancedText(
              heading,
              key: ValueKey(heading),
              textAlign: TextAlign.center,
              style: context.type.title2.copyWith(color: context.colors.ink),
            ),
          ),
          const SizedBox(height: 10),
          BalancedText(
            'Check the items below on this phone.',
            textAlign: TextAlign.center,
            style: context.type.body.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
        ],
      ),
      content: sections,
      actions: [VaultButton(label: 'Done', onPressed: done)],
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Reserve the navigation bar, Done dock and one visible check.
      minimum: VaultTaskMinimum.withContent(context, 54),
      child: page,
    );
  }
}

class _SettingsLayout extends InheritedWidget {
  const _SettingsLayout({required this.current, required super.child});
  final bool current;
  static bool usesCurrent(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SettingsLayout>()?.current ??
      false;
  @override
  bool updateShouldNotify(_SettingsLayout oldWidget) =>
      current != oldWidget.current;
}

class _CurrentSettingsSection extends StatelessWidget {
  const _CurrentSettingsSection({required this.children, this.label});
  final List<Widget> children;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final radius = BorderRadius.circular(VaultRadius.card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 10),
            child: Semantics(
              header: true,
              child: Text(
                label!,
                style: t.callout.copyWith(color: c.inkSecondary),
              ),
            ),
          ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(borderRadius: radius),
            shadows: VaultShadows.raised(c),
          ),
          child: ClipRSuperellipse(
            borderRadius: radius,
            child: Column(
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i != 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: SizedBox(
                        width: double.infinity,
                        height: .5,
                        child: ColoredBox(color: c.hairline),
                      ),
                    ),
                  child,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _CurrentSettingsRow extends StatelessWidget {
  const _CurrentSettingsRow({
    required this.title,
    this.identifier,
    this.icon,
    this.value,
    this.valueMaxWidth = 132,
    this.keepTitleOnOneLine = false,
    this.iconColor,
    this.titleColor,
    this.pressedTitleColor,
    this.valueColor,
    this.pressedValueColor,
    this.chevron = true,
    this.onPressed,
    this.focusNode,
    this.keepFocusWhenDisabled = false,
  });
  final String title;
  final String? identifier;
  final IconData? icon;
  final String? value;
  final double valueMaxWidth;
  final bool keepTitleOnOneLine;
  final Color? iconColor;
  final Color? titleColor;
  final Color? pressedTitleColor;
  final Color? valueColor;
  final Color? pressedValueColor;
  final bool chevron;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final bool keepFocusWhenDisabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: identifier,
      focusNode: focusNode,
      keepFocusWhenDisabled: keepFocusWhenDisabled,
      semanticLabel: value == null ? title : '$title, $value',
      scale: 1,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        color: pressed ? c.surfaceSunken : c.surface,
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final titleStyle = t.body.copyWith(
              fontWeight: FontWeight.w500,
              color:
                  (pressed ? pressedTitleColor : null) ?? titleColor ?? c.ink,
            );
            final valueStyle = t.body.copyWith(
              color:
                  (pressed ? pressedValueColor : null) ??
                  valueColor ??
                  c.inkSecondary,
            );
            double widthOf(String text, TextStyle style) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: style),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
              )..layout();
              final width = painter.width;
              painter.dispose();
              return width;
            }

            final contentWidth =
                bounds.maxWidth - (icon == null ? 0 : 40) - (chevron ? 30 : 0);
            final text = value;
            final naturalValue = text == null ? 0.0 : widthOf(text, valueStyle);
            final preserveTitle =
                keepTitleOnOneLine &&
                MediaQuery.textScalerOf(context).scale(16) <= 20;
            final valueBudget = preserveTitle
                ? (contentWidth - widthOf(title, titleStyle) - 12).clamp(
                    0.0,
                    valueMaxWidth,
                  )
                : valueMaxWidth;
            final valueWidth = naturalValue.clamp(0.0, valueBudget);
            final longestValueWord = text == null
                ? 0.0
                : text
                      .split(RegExp(r'\s+'))
                      .map((word) => widthOf(word, valueStyle))
                      .fold(0.0, (a, b) => a > b ? a : b);
            final largestWord = title
                .split(RegExp(r'\s+'))
                .map((word) => widthOf(word, titleStyle))
                .fold(0.0, (a, b) => a > b ? a : b);
            final stacked =
                text != null &&
                ((preserveTitle && valueBudget < longestValueWord) ||
                    largestWord > contentWidth - valueWidth - 12 ||
                    (MediaQuery.textScalerOf(context).scale(16) > 20 &&
                        widthOf(title, titleStyle) + naturalValue + 12 >
                            contentWidth));
            final label = Text(title, style: titleStyle);
            final fact = text == null
                ? null
                : Text(
                    text,
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                    style: valueStyle,
                  );
            final content = fact == null
                ? label
                : stacked
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [label, const SizedBox(height: 8), fact],
                  )
                : Row(
                    children: [
                      Expanded(child: label),
                      const SizedBox(width: 12),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: valueBudget),
                        child: fact,
                      ),
                    ],
                  );
            return Row(
              children: [
                if (icon case final glyph?) ...[
                  SizedBox(
                    width: 26,
                    child: Icon(glyph, size: 24, color: iconColor ?? c.ink),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(child: content),
                if (chevron) ...[
                  const SizedBox(width: 6),
                  Icon(
                    VaultIcons.chevronRight,
                    size: 24,
                    color: c.inkSecondary,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CurrentSettingsBoolRow extends StatelessWidget {
  const _CurrentSettingsBoolRow({
    required this.icon,
    required this.title,
    required this.identifier,
    required this.value,
    required this.onChanged,
    required this.available,
    this.iconColor,
    this.detail,
    this.changing = false,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final bool changing;
  final String? identifier;
  final bool value, available;
  final ValueChanged<bool>? onChanged;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final changed = onChanged;
    final flip = changed == null
        ? null
        : (bool next) {
            Haptics.toggle();
            changed(next);
          };
    return Semantics(
      identifier: identifier,
      label: title,
      hint: detail,
      toggled: value,
      enabled: flip != null,
      onTap: flip == null ? null : () => flip(!value),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: flip == null ? null : () => flip(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
            child: Row(
              children: [
                SizedBox(
                  width: 26,
                  child: Icon(icon, size: 24, color: iconColor ?? c.ink),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: context.type.body.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (detail case final subtitle?)
                        Text(
                          subtitle,
                          style: context.type.callout.copyWith(
                            color: c.inkSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                VaultSettingsToggle(
                  value: value,
                  available: available,
                  onChanged: flip,
                  changing: changing,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
