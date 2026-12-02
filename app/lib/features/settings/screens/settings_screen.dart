import '../../../core/wallet/wallet_selection_controller.dart';
import '../native/security_log_client.dart';
import 'security_log_screen.dart';

// Layout adapted from Nikita's lib/features/settings/settings_screen.dart and
// settings_widgets.dart. Values and actions come from Vault's selected wallet.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../wallet/native/account_avatar_client.dart';
import '../../wallet/native/vault_client.dart';
import '../../../core/native/app_version_client.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../../wallet/screens/account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../connectivity/state/connection_state_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../setup/screens/setup_screens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/haptics.dart';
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
  AppController get controller => widget.controller;
  ConnectionStateController? get connections =>
      widget.connectionState ?? controller.connections;
  late final Future<AppVersionMetadata?> _version = AppVersionClient().read();
  bool _pushing = false;
  ({int epoch, Object token})? _unlockRead;
  ({int epoch, VaultUnlockSettings? value, bool failed})? _unlockSettings;

  List<SecurityLogEvent>? _securityEvents;
  ({int epoch, String session})? _securityBinding;
  bool _securityReading = false;

  Future<void> _loadSecurityLog() async {
    final session = controller.securityLogSession;
    if (session == null) {
      _securityBinding = null;
      _securityEvents = null;
      return;
    }
    final binding = (
      epoch: controller.walletPresentationEpoch,
      session: session,
    );
    if (_securityReading) {
      if (_securityBinding != binding) {
        _securityBinding = binding;
        _securityEvents = null;
      }
      return;
    }
    _securityBinding = binding;
    _securityReading = true;
    try {
      final events = await controller.securityLog.read(session);
      if (mounted &&
          _securityBinding == binding &&
          controller.securityLogSession == session &&
          controller.walletPresentationEpoch == binding.epoch) {
        setState(() => _securityEvents = events);
      }
    } catch (_) {
      if (mounted && _securityBinding == binding) {
        setState(() => _securityEvents = null);
      }
    } finally {
      _securityReading = false;
      if (mounted && _securityBinding != null && _securityBinding != binding) {
        unawaited(_loadSecurityLog());
      }
    }
  }

  Future<void> _openSecurityLog() async {
    if (!controller.canManageWalletSecurity) return;
    final epoch = controller.walletPresentationEpoch;
    try {
      final session = await WalletSelectionController.capture();
      if (!mounted ||
          epoch != controller.walletPresentationEpoch ||
          !controller.canManageWalletSecurity) {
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
      if (mounted) unawaited(_loadSecurityLog());
    } catch (_) {
      if (mounted && epoch == controller.walletPresentationEpoch) {
        setState(() => _securityEvents = null);
      }
    }
  }

  VaultUnlockSettings? get _currentUnlockSettings =>
      _unlockSettings?.epoch == controller.walletPresentationEpoch
      ? _unlockSettings?.value
      : null;

  bool get _unlockSettingsReadFailed =>
      _unlockSettings?.epoch == controller.walletPresentationEpoch &&
      _unlockSettings?.failed == true;

  @override
  void initState() {
    super.initState();
    controller.addListener(_loadUnlockSettingsWhenAvailable);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_loadUnlockSettingsWhenAvailable);
      _unlockRead = null;
      _unlockSettings = null;
      controller.addListener(_loadUnlockSettingsWhenAvailable);
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreferences());
    }
  }

  @override
  void dispose() {
    controller.removeListener(_loadUnlockSettingsWhenAvailable);
    super.dispose();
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
    _loadUnlockSettingsWhenAvailable();
  }

  void _loadUnlockSettingsWhenAvailable() {
    unawaited(_loadSecurityLog());
    if (!controller.canManageWalletSecurity) {
      _unlockRead = null;
      return;
    }
    final epoch = controller.walletPresentationEpoch;
    if (_unlockRead?.epoch == epoch) return;
    final read = (epoch: epoch, token: Object());
    _unlockRead = read;
    unawaited(_readUnlockSettings(controller, read));
  }

  Future<void> _readUnlockSettings(
    AppController owner,
    ({int epoch, Object token}) read,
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
          value: value,
          failed: value == null,
        ),
      );
    }
  }

  Future<void> _openUnlockMethod() => _push(
    _UnlockMethodSettings(
      controller: controller,
      initial: _currentUnlockSettings,
      initialReadFailed: _unlockSettingsReadFailed,
    ),
  );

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
      final currentLayout =
          (!activeConnections && !offlineChecked) ||
          controller.qrAutoClose.busy ||
          !controller.qrAutoClose.available ||
          controller.qrAutoClose.message != null ||
          controller.oneTimeAddressVerification.busy ||
          !controller.oneTimeAddressVerification.available ||
          controller.oneTimeAddressVerification.message != null;
      const gap = SizedBox(height: 28);
      return _SettingsLayout(
        current: currentLayout,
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
                                  _push(
                                    _OpenPassphrase(controller: controller),
                                  ),
                                )
                              : () =>
                                    unawaited(controller.openPassphraseWallet())
                        : null,
                  ),
                  _Row(
                    icon: VaultIcons.add,
                    title: currentLayout
                        ? 'Add more vaults'
                        : 'Add another vault',
                    value: count == null ? null : '$count of 5',
                    identifier: VaultSemanticIds.settingsAddWallet,
                    onPressed: controller.canManageWallet && count != 5
                        ? () =>
                              unawaited(controller.addWallet(startCreate: true))
                        : null,
                  ),
                  _Row(
                    icon: VaultIcons.lock,
                    title: currentLayout ? 'Lock Vault' : 'Lock Vizor Vault',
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
                    icon: _currentUnlockSettings?.usesPassword == true
                        ? VaultIcons.password
                        : VaultIcons.pin,
                    title: 'Unlock method',
                    value: _currentUnlockSettings?.credentialLabel,
                    identifier: VaultSemanticIds.settingsUnlockMethod,
                    onPressed: controller.canManageWalletSecurity
                        ? () => unawaited(_openUnlockMethod())
                        : null,
                  ),
                  if (!controller.hasPassphraseWallet)
                    _Row(
                      icon: VaultIcons.history,
                      title: 'Security log',
                      value:
                          _securityBinding?.session ==
                                  controller.securityLogSession &&
                              _securityBinding?.epoch ==
                                  controller.walletPresentationEpoch &&
                              _securityEvents != null
                          ? '${_securityEvents!.length} ${_securityEvents!.length == 1 ? 'event' : 'events'}'
                          : null,
                      identifier: VaultSemanticIds.settingsSecurityLog,
                      onPressed: controller.canManageWalletSecurity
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
                footer: currentLayout
                    ? 'Removes only $walletName. Other wallets stay.'
                    : 'Removes only $walletName. Other vaults stay.',
                children: [
                  _Row(
                    icon: VaultIcons.delete,
                    title: 'Remove this vault',
                    iconColor: c.danger,
                    titleColor: c.danger,
                    pressedTitleColor: c.dangerGlint,
                    identifier: VaultSemanticIds.retirementEntry,
                    onPressed: controller.canOpenRetirement
                        ? controller.openRetirement
                        : null,
                  ),
                ],
              ),
            ],
          ),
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
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsSection(
        label: label,
        footer: footer,
        children: children,
      );
    }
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
            child: BalancedText(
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
    this.pressedTitleColor,
    this.valueColor,
    this.pressedValueColor,
    this.valueMark,
    this.valueWeight,
    this.chevron = true,
    this.onPressed,
  });
  final String title;
  final String? identifier;
  final IconData? icon;
  final String? value;
  final Color? iconColor;
  final Color? titleColor;
  final Color? pressedTitleColor;
  final Color? valueColor;
  final Color? pressedValueColor;
  final Widget? valueMark;
  final FontWeight? valueWeight;
  final bool chevron;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsRow(
        title: title,
        identifier: identifier,
        icon: icon,
        value: value,
        iconColor: iconColor,
        titleColor: titleColor,
        pressedTitleColor: pressedTitleColor,
        valueColor: valueColor,
        pressedValueColor: pressedValueColor,
        chevron: chevron,
        onPressed: onPressed,
      );
    }
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: identifier,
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

                final label = Text(title, style: titleStyle);
                final text = value;
                if (text == null) return label;
                final markWidth = valueMark == null ? 0.0 : 26.0;
                final naturalValue = widthOf(text, valueStyle) + markWidth;
                final valueWidth = naturalValue.clamp(0.0, 132.0);
                final titleWidth = box.maxWidth - valueWidth - 12;
                final largestWord = title
                    .split(RegExp(r'\s+'))
                    .map((word) => widthOf(word, titleStyle))
                    .fold(0.0, (a, b) => a > b ? a : b);
                final stacked =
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
                      constraints: const BoxConstraints(maxWidth: 132),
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
    if (_SettingsLayout.usesCurrent(context)) {
      return _CurrentSettingsBoolRow(
        icon: icon,
        title: title,
        identifier: identifier,
        value: value,
        onChanged: onChanged,
        iconColor: iconColor,
        detail: detail,
        changing: changing,
      );
    }
    final c = context.colors;
    void feel(bool next) {
      if (iconColor != null && next) {
        Haptics.warning();
      } else {
        Haptics.toggle(next);
      }
    }

    final changed = onChanged;
    final flip = changed == null
        ? null
        : (bool next) {
            feel(next);
            changed(next);
          };
    final switchFlip = Theme.of(context).platform == TargetPlatform.iOS
        ? changed
        : flip;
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
                final control = Stack(
                  alignment: Alignment.center,
                  children: [
                    Switch.adaptive(
                      value: value,
                      activeTrackColor: c.ok,
                      onChanged: switchFlip,
                    ),
                    if (changing)
                      const IgnorePointer(
                        child: SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                  ],
                );
                final label = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: style.copyWith(fontWeight: FontWeight.w500),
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
                        child: Icon(icon, size: 24, color: iconColor ?? c.ink),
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    try {
      do {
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
        if (!_readAgain &&
            mounted &&
            _epoch == widget.controller.walletPresentationEpoch) {
          setState(() {
            _settings = settings;
            _readState = settings == null
                ? _UnlockSettingsReadState.failed
                : _UnlockSettingsReadState.available;
          });
        }
      } while (_readAgain &&
          mounted &&
          _epoch == widget.controller.walletPresentationEpoch);
    } finally {
      _reading = false;
    }
  }

  Future<void> _apply(Future<void> Function() action) async {
    await action();
    if (mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final settings = _epoch == controller.walletPresentationEpoch
          ? _settings
          : null;
      final readState = _epoch == controller.walletPresentationEpoch
          ? _readState
          : _UnlockSettingsReadState.loading;
      final active = settings != null && controller.canManageWalletSecurity;
      return _SettingsLayout(
        current:
            readState != _UnlockSettingsReadState.available ||
            controller.walletSecurityMessage != null ||
            settings?.biometricAvailable == false,
        child: StepScaffold(
          title: 'Unlock method',
          onBack: () => Navigator.of(context).pop(),
          content: [
            _Section(
              children: [
                _Row(
                  icon: settings?.usesPassword == true
                      ? VaultIcons.password
                      : VaultIcons.pin,
                  title: switch (settings?.usesPassword) {
                    true => 'Change password',
                    false => 'Change PIN',
                    null => ShellCopy.changePasscode,
                  },
                  value: settings?.credentialLabel,
                  identifier: VaultSemanticIds.settingsChangePasscode,
                  onPressed: active
                      ? () =>
                            unawaited(_apply(controller.changeVaultCredential))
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
                        ? 'No eligible biometric is enrolled on this device.'
                        : 'An extra check after your PIN or password.',
                    identifier: VaultSemanticIds.settingsBiometrics,
                    value: settings.biometricEnabled,
                    onChanged:
                        active &&
                            (settings.biometricAvailable ||
                                settings.biometricEnabled)
                        ? (_) => unawaited(
                            _apply(controller.configureVaultBiometrics),
                          )
                        : null,
                  ),
                },
                if (controller.walletSecurityMessage case final message?)
                  _PreferenceNotice(text: AppCopy.message(message)),
              ],
            ),
          ],
        ),
      );
    },
  );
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
      final currentLayout =
          data == null ||
          (ios
              ? data.networkStatus == NetworkConnectionStatus.unknown ||
                    data.locationServices == ConnectionSetting.unknown
              : [
                  data.airplaneMode,
                  data.wifi,
                  data.bluetooth,
                  data.locationServices,
                ].contains(ConnectionSetting.unknown));
      if (currentLayout) return _CurrentOfflineCheck(connections: connections);
      final clean =
          !ios &&
          data.wifi == ConnectionSetting.off &&
          data.bluetooth == ConnectionSetting.off &&
          data.locationServices == ConnectionSetting.off;
      final noIosConnectionDetected =
          ios &&
          data.networkStatus == NetworkConnectionStatus.notDetected &&
          data.locationServices == ConnectionSetting.off;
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
        bool safeWhenOn = false,
      }) => switch (state) {
        ConnectionSetting.on => StatusRow(
          label: label,
          state: safeWhenOn ? CheckState.ok : CheckState.warn,
          value: active ?? 'On',
        ),
        ConnectionSetting.off => StatusRow(
          label: label,
          state: safeWhenOn ? CheckState.warn : CheckState.ok,
          value: 'Off',
        ),
        _ => StatusRow(
          label: label,
          state: CheckState.idle,
          value: 'Check manually',
        ),
      };
      final network = switch (data.networkStatus) {
        NetworkConnectionStatus.detected => ConnectionSetting.on,
        NetworkConnectionStatus.notDetected => null,
        _ => data.wifi,
      };
      final networkRow =
          data.networkStatus == NetworkConnectionStatus.notDetected
          ? const StatusRow(
              label: 'Network connection',
              state: CheckState.ok,
              value: 'Not detected',
            )
          : radio(
              'Network connection',
              network,
              active:
                  data.interfaces.contains(ConnectionInterface.wifi) == true ||
                      (!ios && data.wifi == ConnectionSetting.on)
                  ? 'Wi-Fi'
                  : data.interfaces.contains(ConnectionInterface.cellular) ==
                        true
                  ? 'Cellular'
                  : data.interfaces.contains(ConnectionInterface.wired) == true
                  ? 'Wired'
                  : 'Active',
            );
      final locationRow = radio('Location Services', data.locationServices);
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
            const SizedBox(height: 24),
            Swap(
              duration: VaultMotion.base,
              rise: 4,
              child: BalancedText(
                heading,
                key: ValueKey(heading),
                textAlign: TextAlign.center,
                style: context.type.title2.copyWith(color: c.ink),
              ),
            ),
            const SizedBox(height: 10),
            Swap(
              duration: VaultMotion.base,
              child: BalancedText(
                key: ValueKey((ios, clean, blocking)),
                ios
                    ? 'iPhone lets Vault see two of these. Check the other three in Control Center.'
                    : clean
                    ? 'No network, Location Services or Bluetooth found.'
                    : 'Turn on Airplane mode. Turn off Location Services and Bluetooth.',
                textAlign: TextAlign.center,
                style: context.type.body.copyWith(color: c.inkSecondary),
              ),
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
                radio('Bluetooth', data.bluetooth),
                radio('Airplane mode', data.airplaneMode, safeWhenOn: true),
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
  const _CurrentSettingsSection({
    required this.children,
    this.label,
    this.footer,
  });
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

class _CurrentSettingsRow extends StatelessWidget {
  const _CurrentSettingsRow({
    required this.title,
    this.identifier,
    this.icon,
    this.value,
    this.iconColor,
    this.titleColor,
    this.pressedTitleColor,
    this.valueColor,
    this.pressedValueColor,
    this.chevron = true,
    this.onPressed,
  });
  final String title;
  final String? identifier;
  final IconData? icon;
  final String? value;
  final Color? iconColor;
  final Color? titleColor;
  final Color? pressedTitleColor;
  final Color? valueColor;
  final Color? pressedValueColor;
  final bool chevron;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: identifier,
      semanticLabel: value == null ? title : '$title, $value',
      scale: 1,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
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
                  color:
                      (pressed ? pressedTitleColor : null) ??
                      titleColor ??
                      c.ink,
                ),
              ),
            ),
            if (value case final text?) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  text,
                  textAlign: TextAlign.end,
                  style: t.body.copyWith(
                    color:
                        (pressed ? pressedValueColor : null) ??
                        valueColor ??
                        c.inkSecondary,
                  ),
                ),
              ),
            ],
            if (chevron) ...[
              const SizedBox(width: 6),
              Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary),
            ],
          ],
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

class _CurrentOfflineCheck extends StatelessWidget {
  const _CurrentOfflineCheck({required this.connections});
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
          currentUi: true,
          label: label,
          state: CheckState.warn,
          value: active ?? 'On',
        ),
        ConnectionSetting.off => StatusRow(
          currentUi: true,
          label: label,
          state: CheckState.ok,
          value: 'Off',
        ),
        _ => StatusRow(
          currentUi: true,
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
              currentUi: true,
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
              currentUi: true,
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
            elevated: false,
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
              elevated: false,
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
