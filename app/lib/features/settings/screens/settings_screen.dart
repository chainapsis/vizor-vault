// Layout adapted from Nikita's lib/features/settings/settings_screen.dart and
// settings_widgets.dart. Values and actions come from Vault's selected wallet.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../wallet/native/account_avatar_client.dart';
import '../../../core/native/app_version_client.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../wallet/screens/account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../connectivity/state/connection_state_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../setup/screens/setup_screens.dart';
import '../../../core/design/widgets/task_components.dart'
    show showVaultDetailsSheet;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../connectivity/widgets/connection_signal_panel.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    this.connectionState,
  });

  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

typedef _ProfileSummary = ({String name, String detail, AccountAvatar? avatar});

class _SettingsScreenState extends State<SettingsScreen> {
  static const _avatarSize = 56.0;
  _ProfileSummary? _settledProfile;
  int? _networkPaintOrigin;
  bool _successorObserved = false;
  int _avatarGeneration = 0;
  ({int epoch, AccountAvatar? avatar})? _warmingAvatar, _decodedAvatar;
  AppController get controller => widget.controller;
  ConnectionStateController? get connections =>
      widget.connectionState ?? controller.connections;
  late final Future<AppVersionMetadata?> _version = AppVersionClient().read();
  bool _pushing = false;

  @override
  void initState() {
    super.initState();
    _observeProfile(controller, add: true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      _observeProfile(oldWidget.controller, add: false);
      _clearNetworkPaint();
      _settledProfile = null;
      _observeProfile(controller, add: true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
    }
  }

  @override
  void dispose() {
    _observeProfile(controller, add: false);
    super.dispose();
  }

  void _observeProfile(AppController app, {required bool add}) {
    for (final notifier in [app, app.accountNames, app.accountAvatars]) {
      if (add) {
        notifier.addListener(_onProfileChanged);
      } else {
        notifier.removeListener(_onProfileChanged);
      }
    }
  }

  void _onProfileChanged() {
    if (controller.accountPresentationBackgrounded ||
        controller.stage != AppStage.shell ||
        controller.custodyFault != null) {
      _settledProfile = null;
      _clearNetworkPaint();
      return;
    }
    if (controller.networkBusy) {
      _networkPaintOrigin ??= signerNetworkState.epoch;
    }
    if (_networkPaintOrigin != null && _profileLoading) {
      _successorObserved = true;
    }
  }

  bool get _profileLoading =>
      controller.accountPresentationRefreshing ||
      controller.accountNames.busy ||
      controller.accountAvatars.loading;

  // A network transition must publish the successor public name and decoded
  // image on the same frame. This snapshot never admits an edit.
  bool _networkPaintPending(BuildContext context) {
    if (_networkPaintOrigin == null) return false;
    if (controller.networkBusy || _profileLoading) return true;
    if (_successorObserved) {
      final successor = (
        epoch: signerNetworkState.epoch,
        avatar: controller.accountAvatar,
      );
      if (_decodedAvatar == successor) {
        _clearNetworkPaint();
        return false;
      }
      if (_warmingAvatar != successor) _warmAvatar(context, successor);
    }
    return true;
  }

  void _warmAvatar(
    BuildContext context,
    ({int epoch, AccountAvatar? avatar}) successor,
  ) {
    _warmingAvatar = successor;
    final generation = ++_avatarGeneration;
    final pixels = (_avatarSize * MediaQuery.devicePixelRatioOf(context))
        .ceil()
        .clamp(1, 512);
    unawaited(
      precacheImage(
        ResizeImage.resizeIfNeeded(
          pixels,
          pixels,
          AssetImage((successor.avatar ?? AccountAvatar.profile01).assetPath),
        ),
        context,
        onError: (error, stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              context: ErrorDescription('preparing the Settings profile image'),
            ),
          );
        },
      ).then((_) {
        if (!mounted ||
            generation != _avatarGeneration ||
            successor.epoch != signerNetworkState.epoch) {
          return;
        }
        setState(() {
          _warmingAvatar = null;
          _decodedAvatar = successor;
        });
      }),
    );
  }

  void _clearNetworkPaint() {
    _networkPaintOrigin = null;
    _successorObserved = false;
    _warmingAvatar = null;
    _decodedAvatar = null;
    ++_avatarGeneration;
  }

  _ProfileSummary _currentProfile() {
    final unavailable =
        controller.hasViewingContext && !controller.hasPassphraseWallet;
    return (
      name: controller.hasPassphraseWallet
          ? 'Hidden vault'
          : controller.accountNames.busy
          ? ShellCopy.loading
          : controller.accountNameAvailable
          ? controller.homeWalletName
          : controller.settingsAccountNamePresentation?.customLabel ??
                (unavailable
                    ? ShellCopy.couldnTLoadTapToRetry
                    : controller.homeWalletName),
      detail:
          unavailable &&
              controller.accountAvatars.allowed &&
              !controller.accountAvatars.available &&
              !controller.accountAvatars.loading
          ? ShellCopy.imageUnavailableTapToRetry
          : 'Name and picture',
      avatar: controller.hasPassphraseWallet ? null : controller.accountAvatar,
    );
  }

  void _loadPreferences() {
    if (!mounted) return;
    unawaited(controller.qrAutoClose.load());
    unawaited(controller.oneTimeAddressVerification.load());
  }

  Future<void> _switchNetwork(bool testnet) async {
    if (!controller.canSwitchNetwork ||
        testnet == (kSignerNetwork == 'testnet')) {
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    try {
      final session = await controller.captureNetworkEdit();
      if (!mounted || epoch != controller.walletPresentationEpoch) return;
      await controller.switchNetwork(
        testnet,
        session: session,
        presentationEpoch: epoch,
      );
    } catch (_) {
      // A rejected selection cannot be replayed against a different wallet.
    }
  }

  Future<void> _push(Widget screen) async {
    if (!mounted || _pushing || controller.busy) return;
    _pushing = true;
    try {
      await Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, _, _) =>
              VaultPageTransition(identity: screen.runtimeType, child: screen),
        ),
      );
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
        _networkPaintOrigin != null ||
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
      final profilePending = _networkPaintPending(context);
      final profile = profilePending
          ? _settledProfile ?? _currentProfile()
          : (_settledProfile = _currentProfile());
      final walletName = controller.hasPassphraseWallet
          ? 'Hidden vault'
          : controller.homeWalletName;
      final count = controller.savedWalletCount;
      final signal = connections?.observation;
      final activeConnections = signal?.homeBlockingCauses.isNotEmpty ?? false;
      final ios = Theme.of(context).platform == TargetPlatform.iOS;
      final offlineChecked =
          !ios &&
          signal?.wifi == ConnectionSetting.off &&
          signal?.bluetooth == ConnectionSetting.off &&
          signal?.locationServices == ConnectionSetting.off;
      const gap = SizedBox(height: 28);
      return Semantics(
        identifier: VaultSemanticIds.screenSettings,
        container: true,
        child: StepScaffold(
          key: PageStorageKey((
            'settings-scroll',
            controller.walletPresentationEpoch,
          )),
          grouped: true,
          title: 'Settings',
          handlesSystemBack: false,
          onBack: controller.busy || controller.accountNames.busy
              ? null
              : () => controller.selectSection(AppSection.home),
          content: [
            _ProfileCard(
              name: profile.name,
              detail: profile.detail,
              avatar: profile.avatar,
              avatarSize: _avatarSize,
              onPressed:
                  !profilePending &&
                      controller.canManageWallet &&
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
                  onPressed: controller.canOpenAccountReveal
                      ? controller.openAccountReveal
                      : null,
                ),
                _Row(
                  icon: VaultIcons.key,
                  title: 'Show secret passphrase',
                  identifier: VaultSemanticIds.phraseEntry,
                  onPressed: controller.canViewRecoveryWords
                      ? controller.openPhraseView
                      : null,
                ),
                _Row(
                  icon: VaultIcons.layers,
                  title: 'Open hidden vault',
                  value: controller.hasPassphraseWallet ? 'Open' : null,
                  identifier: VaultSemanticIds.passphraseEntry,
                  onPressed: controller.canManageWallet
                      ? controller.hasPassphraseWallet
                            ? () => unawaited(
                                _push(_OpenPassphrase(controller: controller)),
                              )
                            : () => unawaited(controller.openPassphraseWallet())
                      : null,
                ),
                _Row(
                  icon: VaultIcons.add,
                  title: 'Add more vaults',
                  value: count == null ? null : '$count of 5',
                  identifier: VaultSemanticIds.settingsAddWallet,
                  onPressed: controller.canManageWallet && count != 5
                      ? () => unawaited(controller.addWallet(startCreate: true))
                      : null,
                ),
                _Row(
                  icon: VaultIcons.lock,
                  title: 'Lock Vault',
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
                  icon: VaultIcons.airplane,
                  title: 'Offline check',
                  value: activeConnections
                      ? 'Online'
                      : offlineChecked
                      ? 'Offline'
                      : 'Check manually',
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
                _BoolRow(
                  icon: VaultIcons.timer,
                  title: 'Auto-close QR screens',
                  detail: ShellCopy.appliesToNewQRExchanges,
                  changing: controller.qrAutoClose.changing,
                  identifier: VaultSemanticIds.settingsQrAutoClose,
                  value: controller.qrAutoClose.enabled,
                  onChanged:
                      !controller.busy &&
                          !controller.qrAutoClose.busy &&
                          controller.qrAutoClose.available
                      ? (on) => unawaited(controller.setQrAutoClose(on))
                      : null,
                ),
                if (controller.qrAutoClose.message case final message?)
                  _PreferenceNotice(text: controllerMessageText(message)),
                if (controller.qrAutoClose.retryRequired)
                  _Row(
                    icon: VaultIcons.rotate,
                    title: ShellCopy.checkSettingAgain,
                    identifier: VaultSemanticIds.settingsRecheck,
                    onPressed: controller.busy
                        ? null
                        : () => unawaited(controller.qrAutoClose.load()),
                  ),
              ],
            ),
            gap,
            _Section(
              label: 'Experimental',
              footer: 'For small amounts only.',
              children: [
                _BoolRow(
                  icon: VaultIcons.experimental,
                  title: 'One-time address signing',
                  identifier:
                      VaultSemanticIds.settingsOneTimeAddressVerification,
                  value: controller.oneTimeAddressVerification.enabled,
                  iconColor: c.warnInk,
                  onChanged:
                      !controller.busy &&
                          !controller.oneTimeAddressVerification.busy &&
                          controller.oneTimeAddressVerification.available
                      ? (on) => unawaited(
                          controller.setOneTimeAddressVerification(on),
                        )
                      : null,
                ),
                if (controller.oneTimeAddressVerification.message
                    case final message?)
                  _PreferenceNotice(text: controllerMessageText(message)),
                if (!controller.oneTimeAddressVerification.available &&
                    !controller.oneTimeAddressVerification.busy &&
                    controller.oneTimeAddressVerification.message != null)
                  KeyedSubtree(
                    key: const ValueKey(
                      'one-time-address-verification-recheck',
                    ),
                    child: _Row(
                      icon: VaultIcons.rotate,
                      title: ShellCopy.checkSettingAgain,
                      onPressed: controller.busy
                          ? null
                          : () => unawaited(
                              controller.oneTimeAddressVerification.load(),
                            ),
                    ),
                  ),
              ],
            ),
            gap,
            Semantics(
              identifier: VaultSemanticIds.settingsNetwork,
              container: true,
              child: _Section(
                label: 'Network',
                footer: 'For every vault on this phone. Vault starts on Mainnet each time it opens.',
                children: [
                  for (final testnet in [false, true])
                    _Row(
                      title: testnet ? 'Testnet' : 'Mainnet',
                      identifier: testnet
                          ? VaultSemanticIds.settingsNetworkTestnetOption
                          : VaultSemanticIds.settingsNetworkMainnet,
                      selected: testnet == (kSignerNetwork == 'testnet'),
                      chevron: false,
                      onPressed: !profilePending && controller.canSwitchNetwork
                          ? () => unawaited(_switchNetwork(testnet))
                          : null,
                    ),
                  if (controller.networkMessage case final message?)
                    Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(AppCopy.message(message)),
                    ),
                  if (controller.networkFailure case final failure?)
                    _Row(
                      title: ShellCopy.detailsForSupport,
                      onPressed: () => unawaited(
                        showVaultDetailsSheet<void>(
                          context,
                          title: ShellCopy.networkSwitch,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                ShellCopy.targetNetwork(
                                  AppCopy.networkName(
                                    controller.networkTargetLabel,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(ShellCopy.vaultError(failure.code)),
                              if (failure.diagnostic case final diagnostic?)
                                Text(
                                  ShellCopy.diagnostic(
                                    diagnostic.phase,
                                    diagnostic.reason,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            gap,
            _Section(
              label: 'About',
              children: [
                FutureBuilder<AppVersionMetadata?>(
                  future: _version,
                  builder: (context, data) => _Row(
                    icon: VaultIcons.info,
                    title: 'About & update guide',
                    value: data.data == null ? null : 'v${data.data!.name}',
                    identifier: VaultSemanticIds.settingsOfflineUpdate,
                    onPressed: controller.canManageWallet
                        ? controller.openOfflineUpdate
                        : null,
                  ),
                ),
              ],
            ),
            gap,
            _Section(
              footer: 'Removes only $walletName. Other wallets stay.',
              children: [
                _Row(
                  icon: VaultIcons.delete,
                  title: 'Remove this vault',
                  iconColor: c.danger,
                  titleColor: c.danger,
                  identifier: VaultSemanticIds.retirementEntry,
                  onPressed: controller.canOpenRetirement
                      ? controller.openRetirement
                      : null,
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _Section extends StatelessWidget {
  const _Section({required this.children, this.label, this.footer});
  final List<Widget> children;
  final String? label;
  final String? footer;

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
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
            child: Text(
              footer!,
              style: t.callout.copyWith(color: c.inkSecondary),
            ),
          ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.name,
    required this.detail,
    required this.avatar,
    required this.avatarSize,
    required this.onPressed,
  });
  final String name, detail;
  final AccountAvatar? avatar;
  final double avatarSize;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: VaultSemanticIds.settingsName,
      semanticLabel: [
        name,
        detail,
        if (avatar case final picture?) picture.label,
      ].join('. '),
      scale: .98,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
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
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.title2.copyWith(color: c.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: t.callout.copyWith(color: c.inkSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    this.identifier,
    this.icon,
    this.value,
    this.iconColor,
    this.titleColor,
    this.valueColor,
    this.selected,
    this.chevron = true,
    this.onPressed,
  });
  final String title;
  final String? identifier;
  final IconData? icon;
  final String? value;
  final Color? iconColor;
  final Color? titleColor;
  final Color? valueColor;
  final bool? selected;
  final bool chevron;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: identifier,
      selected: selected,
      semanticLabel: value == null ? title : '$title, $value',
      scale: 1,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        color: pressed ? c.surfaceSunken : c.surface,
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Row(
          children: [
            if (icon case final glyph?) ...[
              SizedBox(
                width: 26,
                child: Icon(glyph, size: 24, color: iconColor ?? c.ink),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Text(
                title,
                style: t.body.copyWith(
                  fontWeight: FontWeight.w500,
                  color: titleColor ?? c.ink,
                ),
              ),
            ),
            if (value case final text?) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  text,
                  textAlign: TextAlign.end,
                  style: t.body.copyWith(color: valueColor ?? c.inkSecondary),
                ),
              ),
            ],
            if (selected == true)
              Icon(VaultIcons.check, size: 24, color: c.ink)
            else if (chevron) ...[
              const SizedBox(width: 6),
              Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary),
            ],
          ],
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
    this.iconColor,
    this.detail,
    this.changing = false,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final bool changing;
  final String identifier;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final flip = onChanged;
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
                Stack(
                  alignment: Alignment.center,
                  children: [
                    Switch.adaptive(
                      value: value,
                      activeTrackColor: c.ok,
                      onChanged: flip,
                    ),
                    if (changing)
                      const IgnorePointer(
                        child: SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflineCheck extends StatelessWidget {
  const _OfflineCheck({required this.connections});
  final ConnectionStateController? connections;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connections ?? const AlwaysStoppedAnimation(0.0),
    builder: (context, _) {
      final data = connections?.observation;
      final blocking = data?.homeBlockingCauses.isNotEmpty ?? false;
      final ios = Theme.of(context).platform == TargetPlatform.iOS;
      final c = context.colors;
      final clean =
          !ios &&
          data?.wifi == ConnectionSetting.off &&
          data?.bluetooth == ConnectionSetting.off &&
          data?.locationServices == ConnectionSetting.off;
      final noIosConnectionDetected =
          ios &&
          data?.networkStatus == NetworkConnectionStatus.notDetected &&
          data?.locationServices == ConnectionSetting.off;
      final heading = blocking
          ? 'This phone is not offline'
          : clean
          ? 'This phone is offline'
          : noIosConnectionDetected
          ? 'No connection detected'
          : 'Check this phone';
      StatusRow radio(
        String label,
        ConnectionSetting? state, {
        String? active,
      }) => switch (state) {
        ConnectionSetting.on => StatusRow(
          label: label,
          state: CheckState.warn,
          value: active ?? 'On',
        ),
        ConnectionSetting.off => StatusRow(
          label: label,
          state: CheckState.ok,
          value: 'Off',
        ),
        _ => StatusRow(
          label: label,
          state: CheckState.idle,
          value: 'Check manually',
        ),
      };
      final network = switch (data?.networkStatus) {
        NetworkConnectionStatus.detected => ConnectionSetting.on,
        NetworkConnectionStatus.notDetected => null,
        _ => data?.wifi,
      };
      final networkRow =
          data?.networkStatus == NetworkConnectionStatus.notDetected
          ? const StatusRow(
              label: 'Network connection',
              state: CheckState.ok,
              value: 'Not detected',
            )
          : radio(
              'Network connection',
              network,
              active:
                  data?.interfaces.contains(ConnectionInterface.wifi) == true ||
                      (!ios && data?.wifi == ConnectionSetting.on)
                  ? 'Wi-Fi'
                  : data?.interfaces.contains(ConnectionInterface.cellular) ==
                        true
                  ? 'Cellular'
                  : data?.interfaces.contains(ConnectionInterface.wired) == true
                  ? 'Wired'
                  : 'Active',
            );
      final locationRow = radio('Location Services', data?.locationServices);
      void done() => Navigator.of(context).pop();
      return StepScaffold(
        centered: true,
        onBack: done,
        hero: Column(
          children: [
            ConnectionSignalPanel(
              signal: clean
                  ? ConnectionSignal.observedOff
                  : blocking
                  ? ConnectionSignal.active
                  : ConnectionSignal.manual,
            ),
            const SizedBox(height: 20),
            Text(
              heading,
              textAlign: TextAlign.center,
              style: ios ? context.type.title : context.type.title2,
            ),
            const SizedBox(height: 10),
            Text(
              ios
                  ? 'iPhone lets Vault see two of these. Check the other three in Control Center.'
                  : clean
                  ? 'No network, Location Services or Bluetooth found.'
                  : 'Turn on Airplane mode. Turn off Location Services and Bluetooth.',
              textAlign: TextAlign.center,
              style: context.type.body.copyWith(color: c.inkSecondary),
            ),
          ],
        ),
        content: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SectionLabel(ios ? 'Vault checked' : 'This phone now'),
          ),
          GroupCard(
            children: [
              networkRow,
              locationRow,
              if (!ios) ...[
                radio('Bluetooth', data?.bluetooth),
                radio('Airplane mode', data?.airplaneMode),
              ],
            ],
          ),
          if (ios) ...[
            const SizedBox(height: 16),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: SectionLabel('You check'),
            ),
            GroupCard(
              children: [
                radio('Airplane mode', null),
                radio('Wi-Fi', null),
                radio('Bluetooth', null),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                'Swipe down from the top-right corner to see them.',
                style: context.type.callout.copyWith(color: c.inkSecondary),
              ),
            ),
          ],
        ],
        actions: [VaultButton(label: 'Done', onPressed: done)],
      );
    },
  );
}

class _OpenPassphrase extends StatelessWidget {
  const _OpenPassphrase({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => StepScaffold(
    title: 'Open hidden vault',
    onBack: () => Navigator.of(context).pop(),
    actions: [
      VaultButton(
        label: 'Close now',
        onPressed: () async {
          await controller.closePassphraseWallet();
          if (context.mounted) Navigator.of(context).pop();
        },
      ),
    ],
  );
}
