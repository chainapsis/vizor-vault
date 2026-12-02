// Layouts adapted from Nikita's lib/features/setup/screens and
// lib/features/settings/edit_name_screen.dart.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../wallet/native/account_avatar_client.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../native/recovery_client.dart';
import '../native/screen_lock_advice_client.dart';
import '../../wallet/screens/account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../connectivity/state/connection_state_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class SetupPreparationScreen extends StatelessWidget {
  const SetupPreparationScreen({
    super.key,
    required this.controller,
    required this.connections,
    this.checking = false,
    this.screenLockAdvice = const PlatformScreenLockAdviceClient(),
  });

  final AppController controller;
  final ConnectionStateController? connections;
  final bool checking;
  final ScreenLockAdviceClient screenLockAdvice;

  @override
  Widget build(BuildContext context) => _Preparation(
    key: ValueKey(checking),
    controller: controller,
    connections: connections,
    checking: checking,
    screenLockAdvice: screenLockAdvice,
  );
}

class _Preparation extends StatefulWidget {
  const _Preparation({
    super.key,
    required this.controller,
    required this.connections,
    required this.checking,
    required this.screenLockAdvice,
  });
  final AppController controller;
  final ConnectionStateController? connections;
  final bool checking;
  final ScreenLockAdviceClient screenLockAdvice;

  @override
  State<_Preparation> createState() => _PreparationState();
}

class _PreparationState extends State<_Preparation>
    with WidgetsBindingObserver {
  ScreenLockAdvice _lock = ScreenLockAdvice.unknown;
  int _epoch = 0;
  int _resolved = 0;
  Timer? _checkTimer;
  bool _foreground = true;
  bool _onStage = true;
  bool _announced = false;
  AppController get controller => widget.controller;
  bool get ios => Theme.of(context).platform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    controller.addListener(_announceResult);
    widget.connections?.addListener(_announceResult);
    unawaited(_readLock());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onStage = TickerMode.valuesOf(context).enabled;
    _scheduleCheck();
    _announceResult();
  }

  @override
  void didUpdateWidget(_Preparation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_announceResult);
      controller.addListener(_announceResult);
    }
    if (oldWidget.connections != widget.connections) {
      oldWidget.connections?.removeListener(_announceResult);
      widget.connections?.addListener(_announceResult);
    }
  }

  @override
  void dispose() {
    ++_epoch;
    _checkTimer?.cancel();
    controller.removeListener(_announceResult);
    widget.connections?.removeListener(_announceResult);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ++_epoch;
    _foreground = state == AppLifecycleState.resumed;
    _scheduleCheck();
    if (state == AppLifecycleState.resumed) unawaited(_readLock());
  }

  bool get _done => _resolved >= 3 && !controller.signer.busy;

  void _scheduleCheck() {
    if (!widget.checking || !_foreground || !_onStage || _resolved >= 3) {
      _checkTimer?.cancel();
      _checkTimer = null;
      return;
    }
    // Timing is presentation only. A row never resolves before the real
    // capability probe has completed. Optional public lock advice remains
    // honest and live, without becoming a new recovery-admission gate.
    if (controller.signer.busy || _checkTimer != null) return;
    _checkTimer = Timer(const Duration(milliseconds: 420), () {
      _checkTimer = null;
      if (!mounted) return;
      if (!controller.signer.busy) {
        setState(() => _resolved++);
      }
      _scheduleCheck();
      _announceResult();
    });
  }

  void _announceResult() {
    _scheduleCheck();
    if (!mounted ||
        !widget.checking ||
        !_foreground ||
        !_onStage ||
        !_done ||
        controller.recoveryProfiles.isEmpty ||
        _announced) {
      return;
    }
    _announced = true;
    final attention =
        (widget.connections?.observation.homeBlockingCauses.isNotEmpty ??
            false) ||
        _lock == ScreenLockAdvice.notSet;
    if (controller.recoveryProfiles.isNotEmpty && !attention) {
      Haptics.success();
    } else {
      Haptics.warning();
    }
  }

  Future<void> _readLock() async {
    final epoch = ++_epoch;
    ScreenLockAdvice lock;
    try {
      lock = await widget.screenLockAdvice.read();
    } catch (_) {
      lock = ScreenLockAdvice.unknown;
    }
    if (mounted && epoch == _epoch) {
      setState(() {
        _lock = lock;
      });
      _announceResult();
    }
  }

  Future<void> _rerun() async {
    setState(() {
      _resolved = 0;
      _announced = false;
    });
    _scheduleCheck();
    await Future.wait([
      _readLock(),
      controller.runCapabilityProbe(),
      if (widget.connections case final connections?) connections.refresh(),
    ]);
  }

  static const _checks = [
    (
      'Turn on Airplane mode',
      'Airplane mode is on',
      VaultSemanticIds.setupConfirmAirplane,
    ),
    (
      'Update the system',
      'System is up to date',
      VaultSemanticIds.setupConfirmUpdate,
    ),
    (
      'Have pen and paper',
      'Pen and paper are ready',
      VaultSemanticIds.setupConfirmPaper,
    ),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, widget.connections]),
    builder: (context, _) {
      final data = widget.connections?.observation;
      final radioRisk = data?.homeBlockingCauses.isNotEmpty ?? false;
      final location = data?.locationServices;
      final bluetooth = data?.bluetooth;
      final path = data?.networkStatus;
      final wifi = data?.wifi;
      final phone = switch (_lock) {
        ScreenLockAdvice.set => ConnectionSetting.on,
        ScreenLockAdvice.notSet => ConnectionSetting.off,
        ScreenLockAdvice.unknown => ConnectionSetting.unknown,
      };
      final networkActive =
          path == NetworkConnectionStatus.detected ||
          wifi == ConnectionSetting.on;
      final networkSetting = networkActive
          ? ConnectionSetting.on
          : ios
          ? ConnectionSetting.unknown
          : wifi;
      final networkValue = networkActive
          ? wifi == ConnectionSetting.on ||
                    data?.interfaces.contains(ConnectionInterface.wifi) == true
                ? 'Wi-Fi'
                : 'Active'
          : ios && path == NetworkConnectionStatus.notDetected
          ? 'None detected'
          : null;
      final checking = widget.checking;
      final ready = controller.recoveryProfiles.isNotEmpty;
      final pending = controller.signer.busy;
      final attention = radioRisk || _lock == ScreenLockAdvice.notSet;
      final launch = !ready || controller.busy
          ? null
          : () => unawaited(controller.launchRecovery(controller.setupMode));
      if (!checking) {
        return StepScaffold(
          progress: SetupStage.prepare.at(.5),
          title: 'Prepare this phone',
          subtitle:
              'Vizor Vault keeps your keys on a phone that stays offline.',
          onBack: () => unawaited(controller.goBack()),
          handlesSystemBack: false,
          content: [
            const SectionLabel('Vizor Vault checks'),
            GroupCard(
              children: [
                _checkRow('Set a phone passcode', phone, warnWhenOn: false),
                if (!ios &&
                    data?.support == ConnectionSupport.observed &&
                    widget.connections != null)
                  Pressable(
                    identifier: VaultSemanticIds.actionOpenSettings,
                    semanticLabel: 'Disconnect from all networks',
                    onPressed: controller.busy
                        ? null
                        : () => unawaited(
                            controller.openPreparationSettings(() async {
                              final connections = widget.connections!;
                              await connections.openSettings(
                                target: ConnectionSettingsTarget.connections,
                              );
                              return connections.settingsFailure == null;
                            }),
                          ),
                    child: _checkRow(
                      'Disconnect from all networks',
                      networkSetting,
                      value: networkValue,
                    ),
                  )
                else
                  _checkRow(
                    'Disconnect from all networks',
                    networkSetting,
                    value: networkValue,
                  ),
                _checkRow(
                  'Turn off Location Services & Bluetooth',
                  _radios(location, bluetooth),
                ),
              ],
            ),
            const SizedBox(height: 24),
            const SectionLabel('You confirm'),
            GroupCard(
              children: [
                for (final (i, (label, _, id)) in _checks.indexed)
                  VaultIdentifiedSemantics(
                    identifier: id,
                    child: ConfirmRow(
                      label: label,
                      checked: controller.setupConfirmed(i),
                      onChanged: controller.busy
                          ? null
                          : (_) => controller.toggleSetupConfirmation(i),
                    ),
                  ),
              ],
            ),
            if (!ios) ...[
              const SizedBox(height: 24),
              const Note(
                'Screenshots are off in Vizor Vault.',
                icon: VaultIcons.screenshotOff,
              ),
            ],
          ],
          actions: [
            VaultButton(
              label: 'Check this phone',
              identifier: VaultSemanticIds.setupCheckProtection,
              onPressed:
                  controller.busy || !controller.setupConfirmationsComplete
                  ? null
                  : () => unawaited(controller.inspectProtection()),
            ),
          ],
        );
      }

      if (!ready && !pending) {
        return _unconfirmedResult(
          phone: phone,
          network: networkSetting,
          networkActive: networkActive,
          bluetooth: bluetooth,
          location: location,
        );
      }

      final done = _done;
      final result = !done
          ? 'Checking this phone…'
          : !ready
          ? 'Protection could not be confirmed'
          : attention
          ? 'Turn off active connections first'
          : 'This phone is ready for Vizor Vault';
      final (check, recheck) = (
        ready && !attention,
        done && (!ready || attention),
      );
      return StepScaffold(
        progress: SetupStage.prepare.at(1),
        centered: true,
        onBack: () => unawaited(controller.goBack()),
        handlesSystemBack: false,
        hero: Column(
          children: [
            SizedBox(
              height: 72,
              child: Swap(
                duration: VaultMotion.base,
                scale: .9,
                child: !done
                    ? Container(
                        key: const ValueKey('checking'),
                        width: 72,
                        height: 72,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: context.colors.surfaceSunken,
                          shape: BoxShape.circle,
                        ),
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: context.colors.inkSecondary,
                        ),
                      )
                    : ResultBadge(
                        key: ValueKey(check),
                        tone: check ? ResultTone.ok : ResultTone.warn,
                      ),
              ),
            ),
            const SizedBox(height: 20),
            Semantics(
              header: true,
              liveRegion: true,
              child: Swap(
                duration: VaultMotion.base,
                rise: 4,
                child: BalancedText(
                  result,
                  key: ValueKey(result),
                  textAlign: TextAlign.center,
                  style: context.type.title2,
                ),
              ),
            ),
          ],
        ),
        content: [
          if (controller.recoveryMessage case final message?) ...[
            Note(AppCopy.message(message), tone: NoteTone.warn),
            if (message == AppMessage.recoveryScreenshotExposure)
              TextButton(
                onPressed: controller.canOpenRecoveryGuide
                    ? controller.reviewRecoveryWordExposure
                    : null,
                child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
              ),
            const SizedBox(height: 24),
          ],
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionLabel('Vizor Vault checks'),
              GroupCard(
                children: [
                  _checkRow(
                    'Phone passcode',
                    phone,
                    warnWhenOn: false,
                    pending: pending || _resolved < 1,
                  ),
                  _checkRow(
                    'Network & Bluetooth',
                    _radios(networkSetting, bluetooth),
                    value: networkActive || bluetooth == ConnectionSetting.on
                        ? 'Active'
                        : null,
                    pending: pending || _resolved < 2,
                  ),
                  _checkRow(
                    'Location Services',
                    location,
                    pending: pending || _resolved < 3,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionLabel('You confirmed'),
              GroupCard(
                children: [
                  for (final (i, (_, done, _)) in _checks.indexed)
                    StatusRow(
                      label: done,
                      state: controller.setupConfirmed(i)
                          ? CheckState.ok
                          : CheckState.idle,
                    ),
                ],
              ),
            ],
          ),
          AnimatedSize(
            duration: VaultMotion.base,
            curve: VaultMotion.easeOut,
            alignment: Alignment.topCenter,
            child: recheck
                ? Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Note(
                      !ready
                          ? 'Protection could not be confirmed'
                          : _lock == ScreenLockAdvice.notSet
                          ? 'Set a passcode in Settings before this phone holds your keys.'
                          : ios
                          ? 'Swipe down from the top-right corner to turn on Airplane mode and turn off Bluetooth. Location Services is in Settings › Privacy & Security.'
                          : 'Swipe down from the top of the screen to turn on Airplane mode and turn off Bluetooth and Location.',
                      tone: NoteTone.warn,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
        actions: [
          if (recheck)
            VaultButton(
              label: 'Check again',
              identifier: VaultSemanticIds.actionRetry,
              onPressed: controller.busy ? null : _rerun,
            ),
          VaultButton(
            label: recheck ? 'Continue anyway' : 'Continue',
            kind: recheck ? VaultButtonKind.plain : VaultButtonKind.primary,
            identifier: controller.setupMode == RecoveryMode.restore
                ? VaultSemanticIds.setupRestore
                : VaultSemanticIds.setupCreate,
            onPressed: !done ? null : launch,
          ),
        ],
      );
    },
  );

  Widget _unconfirmedResult({
    required ConnectionSetting phone,
    required ConnectionSetting? network,
    required bool networkActive,
    required ConnectionSetting? bluetooth,
    required ConnectionSetting? location,
  }) => StepScaffold(
    progress: SetupStage.prepare.at(1),
    centered: true,
    onBack: () => unawaited(controller.goBack()),
    handlesSystemBack: false,
    hero: Column(
      children: [
        const ResultBadge(tone: ResultTone.warn),
        const SizedBox(height: 20),
        Semantics(
          header: true,
          liveRegion: true,
          child: BalancedText(
            'Protection could not be confirmed',
            textAlign: TextAlign.center,
            style: context.type.display,
          ),
        ),
      ],
    ),
    content: [
      if (controller.recoveryMessage case final message?) ...[
        Note(AppCopy.message(message), tone: NoteTone.warn),
        if (message == AppMessage.recoveryScreenshotExposure)
          TextButton(
            onPressed: controller.canOpenRecoveryGuide
                ? controller.reviewRecoveryWordExposure
                : null,
            child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
          ),
        const SizedBox(height: 24),
      ],
      const SectionLabel('Vault checks'),
      GroupCard(
        children: [
          _checkRow('Phone passcode', phone, warnWhenOn: false),
          _checkRow(
            'Network & Bluetooth',
            _radios(network, bluetooth),
            value: networkActive || bluetooth == ConnectionSetting.on
                ? 'Active'
                : null,
          ),
          _checkRow('Location Services', location),
        ],
      ),
      const SizedBox(height: 24),
      const SectionLabel('You confirmed'),
      GroupCard(
        children: [
          for (final (i, (_, done, _)) in _checks.indexed)
            StatusRow(
              label: done,
              state: controller.setupConfirmed(i)
                  ? CheckState.ok
                  : CheckState.idle,
            ),
        ],
      ),
      const SizedBox(height: 24),
      const Note('Protection could not be confirmed', tone: NoteTone.warn),
    ],
    actions: [
      VaultButton(
        label: 'Check again',
        identifier: VaultSemanticIds.actionRetry,
        onPressed: controller.busy ? null : _rerun,
      ),
      VaultButton(
        label: 'Continue anyway',
        kind: VaultButtonKind.plain,
        identifier: controller.setupMode == RecoveryMode.restore
            ? VaultSemanticIds.setupRestore
            : VaultSemanticIds.setupCreate,
        onPressed: null,
      ),
    ],
  );
}

ConnectionSetting _radios(ConnectionSetting? one, ConnectionSetting? two) {
  if (one == ConnectionSetting.on || two == ConnectionSetting.on) {
    return ConnectionSetting.on;
  }
  if (one == ConnectionSetting.off && two == ConnectionSetting.off) {
    return ConnectionSetting.off;
  }
  return ConnectionSetting.unknown;
}

StatusRow _checkRow(
  String label,
  ConnectionSetting? setting, {
  String? value,
  bool warnWhenOn = true,
  bool pending = false,
}) => StatusRow(
  label: label,
  state: pending
      ? CheckState.pending
      : switch (setting) {
          ConnectionSetting.on => warnWhenOn ? CheckState.warn : CheckState.ok,
          ConnectionSetting.off => warnWhenOn ? CheckState.ok : CheckState.warn,
          _ => CheckState.idle,
        },
  value: pending
      ? null
      : value ??
            switch (setting) {
              ConnectionSetting.on => 'On',
              ConnectionSetting.off => 'Off',
              _ => 'Check manually',
            },
);

/// Names the already committed wallet in the current native selection.
class WalletNamePage extends StatefulWidget {
  const WalletNamePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<WalletNamePage> createState() => _WalletNamePageState();
}

class _WalletNamePageState extends State<WalletNamePage> {
  late final _name = TextEditingController(
    text:
        widget.controller.accountDisplayName.customLabel ??
        widget.controller.homeWalletName,
  );
  final _focus = FocusNode();
  late final _initialName = _name.text;
  late AccountAvatar _avatar =
      widget.controller.accountAvatar ?? AccountAvatar.profile01;
  late final _initialAvatar = _avatar;
  late final _epoch = widget.controller.walletPresentationEpoch;
  late final _nameEdit = widget.controller.accountNames.canBeginEdit
      ? widget.controller.accountNames.beginEdit()
      : null;
  late final _avatarEdit = widget.controller.canEditAccountAvatar
      ? widget.controller.accountAvatars.beginEdit()
      : null;
  bool _saving = false;
  String? _error;
  bool _pictureChosen = false;
  bool get _valid => _name.text.trim().isNotEmpty;
  bool get _nameChanged => _name.text.trim() != _initialName;
  bool get _pictureChanged =>
      _pictureChosen &&
      (_avatar != _initialAvatar ||
          widget.controller.accountAvatars.replacementRequired);

  bool get _current =>
      mounted &&
      widget.controller.hasLockedVault &&
      _epoch == widget.controller.walletPresentationEpoch;

  @override
  void initState() {
    super.initState();
    // Bind at route creation, before any asynchronous write or selection switch.
    _initialName;
    _initialAvatar;
    _epoch;
    _nameEdit;
    _avatarEdit;
    widget.controller.accountAvatars.addListener(_avatarChanged);
  }

  void _avatarChanged() {
    if (!mounted) return;
    if (!_pictureChosen) {
      _avatar = widget.controller.accountAvatar ?? AccountAvatar.profile01;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.accountAvatars.removeListener(_avatarChanged);
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final controller = widget.controller;
    if (!_current || _saving || !_valid || controller.busy) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    var writingPicture = false;
    try {
      final input = _name.text.trim();
      if (_nameChanged) {
        final edit = _nameEdit;
        if (edit == null) {
          throw StateError('The wallet name edit was not bound');
        }
        await controller.accountNames.saveLocalInput(input, edit: edit);
        if (_current && !controller.accountNameAvailable) {
          await controller.refreshAccountName();
        }
      }
      if (!_current) return;
      if (_pictureChanged) {
        writingPicture = true;
        final edit = _avatarEdit;
        if (edit == null) throw StateError('The picture edit was not bound');
        await edit(_avatar);
      }
      if (!mounted || !_current) return;
      _focus.unfocus();
      Navigator.of(context).pop();
    } catch (_) {
      if (_current) {
        setState(
          () => _error = writingPicture
              ? ScreenCopy.profileImageSaveFailed
              : 'Name or picture could not be saved.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final avatars = widget.controller.accountAvatars;
    final canPickPicture =
        _avatarEdit != null &&
        !avatars.loading &&
        (avatars.available || avatars.replacementRequired);
    final nameStyle = t.title.copyWith(
      color: c.onDarkCard,
      fontSize: 24,
      height: 30 / 24,
      fontWeight: FontWeight.w600,
      letterSpacing: -.4,
    );
    return StepScaffold(
      onBack: () {
        if (!_saving) Navigator.of(context).pop();
      },
      title: 'Name and picture',
      content: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _focus.requestFocus,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: c.darkCard,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(28),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
              child: Column(
                children: [
                  SizedBox.square(
                    dimension: 72,
                    child: Swap(
                      scale: .9,
                      child: AccountAvatarImage(
                        key: ValueKey(_avatar),
                        avatar: _avatar,
                        size: 72,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.settingsNameInput,
                    child: TextField(
                      controller: _name,
                      focusNode: _focus,
                      textAlign: TextAlign.center,
                      textInputAction: TextInputAction.done,
                      textCapitalization: TextCapitalization.words,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => unawaited(_save()),
                      style: nameStyle,
                      cursorColor: c.onDarkCard,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        contentPadding: EdgeInsets.zero,
                        hintText: 'Vault name',
                        hintStyle: nameStyle.copyWith(
                          color: c.onDarkCard.withValues(alpha: .6),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: BalancedText(
            'Shown only on this phone.',
            textAlign: TextAlign.center,
            style: t.callout.copyWith(color: c.inkSecondary),
          ),
        ),
        const SizedBox(height: 32),
        const SectionLabel('Picture'),
        if (avatars.replacementRequired)
          const Note(ScreenCopy.replaceUnavailableProfileMetadata)
        else if (!avatars.available && !avatars.loading) ...[
          const Note(ScreenCopy.profileImageReadFailed),
          VaultButton.plain(
            label: 'Try again',
            onPressed: _saving ? null : widget.controller.refreshAccountAvatar,
          ),
        ],
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
            shadows: VaultShadows.raised(c),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: LayoutBuilder(
              builder: (context, box) {
                final cell = ((box.maxWidth - 32) / 5).floorToDouble();
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (i, picture) in AccountAvatar.values.indexed)
                      Pressable(
                        identifier: VaultSemanticIds.settingsProfileImageOption(
                          picture.id,
                        ),
                        selected:
                            picture == _avatar &&
                            (avatars.available || _pictureChosen),
                        semanticLabel: 'Picture ${i + 1}',
                        scale: .92,
                        onPressed: _saving || !canPickPicture
                            ? null
                            : () {
                                if (picture == _avatar &&
                                    (avatars.available || _pictureChosen)) {
                                  return;
                                }
                                Haptics.pick();
                                setState(() {
                                  _avatar = picture;
                                  _pictureChosen = true;
                                  _error = null;
                                });
                              },
                        child: AnimatedContainer(
                          duration: VaultMotion.reduced(context)
                              ? Duration.zero
                              : VaultMotion.quick,
                          curve: VaultMotion.easeOut,
                          width: cell,
                          height: cell,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color:
                                  picture == _avatar &&
                                      (avatars.available || _pictureChosen)
                                  ? c.ink
                                  : c.surface,
                              width: 3,
                            ),
                          ),
                          child: AccountAvatarImage(
                            avatar: picture,
                            size: cell - 12,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        if (_error case final message?)
          Semantics(
            liveRegion: true,
            child: Note(message, tone: NoteTone.warn),
          ),
      ],
      actions: [
        VaultButton(
          label: 'Save',
          identifier: VaultSemanticIds.settingsNameSave,
          onPressed: _saving || !_valid ? null : _save,
        ),
      ],
    );
  }
}

class ConnectWalletPage extends StatelessWidget {
  const ConnectWalletPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final disclosureInScroll =
        MediaQuery.textScalerOf(context).scale(16) > 20 ||
        MediaQuery.sizeOf(context).height < 700;
    const disclosure = Padding(
      padding: EdgeInsets.only(bottom: VaultSpace.sm),
      child: BadgeNote(
        icon: VaultIcons.shield,
        text: "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
      ),
    );
    return Semantics(
      identifier: VaultSemanticIds.screenAccountExport,
      container: true,
      child: StepScaffold(
        title: 'Connect Vizor Wallet',
        titleStyle: context.type.displaySmall,
        headingGap: 48,
        onBack: controller.closeAccountReveal,
        handlesSystemBack: false,
        content: [
          const _ConnectStep(
            1,
            'Vizor Wallet · 2nd phone',
            'Go to Import account › Connect Vizor Vault.',
          ),
          const _ConnectStep(
            2,
            'Vizor Vault · This phone',
            'Tap Show account QR below.',
          ),
          const _ConnectStep(
            3,
            'Vizor Wallet · 2nd phone',
            'Scan the QR, then pick when the wallet started.',
          ),
          if (disclosureInScroll) ...[
            const SizedBox(height: VaultSpace.lg),
            disclosure,
          ],
        ],
        actions: [
          if (!disclosureInScroll) disclosure,
          if (controller.accountMessage case final AppMessage message)
            Semantics(
              liveRegion: true,
              child: Note(AppCopy.message(message), tone: NoteTone.warn),
            ),
          VaultButton(
            label: 'Show account QR',
            identifier: VaultSemanticIds.accountExportApprove,
            onPressed:
                controller.busy ||
                    !controller.hasLockedVault ||
                    !controller.hasViewingContext
                ? null
                : () async {
                    controller.acknowledgeAccount(true);
                    await controller.revealAccount();
                  },
          ),
        ],
      ),
    );
  }
}

class _ConnectStep extends StatelessWidget {
  const _ConnectStep(this.number, this.where, this.what);
  final int number;
  final String where, what;

  static const marker = LogoSize.lm;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final last = number == 3;
    return CustomPaint(
      painter: last
          ? null
          : _ConnectRail(c.hairline, Directionality.of(context)),
      child: Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : 38),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: 'Step $number of 3.',
              excludeSemantics: true,
              child: number == 2
                  ? const VaultAppIcon(size: marker)
                  : const WalletAppIcon(size: marker),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(where, style: t.headline.copyWith(color: c.ink)),
                  const SizedBox(height: 2),
                  BalancedText(what, style: t.body.copyWith(color: c.ink)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectRail extends CustomPainter {
  const _ConnectRail(this.color, this.direction);
  final Color color;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final marker = _ConnectStep.marker.points;
    final x = direction == TextDirection.rtl
        ? size.width - marker / 2
        : marker / 2;
    canvas.drawLine(
      Offset(x, marker + 6),
      Offset(x, size.height - 6),
      Paint()
        ..color = color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ConnectRail oldDelegate) =>
      oldDelegate.color != color || oldDelegate.direction != direction;
}
