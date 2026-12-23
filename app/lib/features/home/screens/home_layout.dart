part of 'home_content.dart';

extension _HomeLayout on _HomeContentState {
  /// How far each part rises as the ring reaches it: further the lower it
  /// sits.
  static const List<double> _introRise = [12, 18, 24];

  /// The wallet, an empty slot the 3D lock is framed into, Scan request and
  /// the two shortcuts. Clears out of the way when the key rises.
  Widget _homeLayout() {
    final c = context.colors;
    final t = context.type;
    final blocked = widget.warning != null && !widget.admittedWithRisk;

    Widget enter(int index, Widget child, {double leaveDy = 0}) => _LeaveWith(
      animation: _present,
      dy: leaveDy,
      still: _reduceMotion,
      child: !widget.animateEntrance
          ? child
          : _intro
          ? EntranceFade(
              animation: _entrance,
              total: HomeIntroMotion.total,
              delay: HomeIntroMotion.uiDelays[index],
              length: HomeIntroMotion.uiLength,
              offsetY: _introRise[index],
              child: child,
            )
          : EntranceFade(
              animation: _entrance,
              total: _HomeContentState._entranceTotal,
              delay: HomeMotion.stagger * index,
              child: child,
            ),
    );

    return IgnorePointer(
      ignoring: _stage != _Stage.home,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => EdgeFade.whenScrollable(
            child: SingleChildScrollView(
              key: widget.scrollStorageKey,
              controller: _homeScroll,
              physics: const ClampingScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 39, 24, 16),
                child: HomeColumn(
                  viewportHeight: math.max(0, constraints.maxHeight - 55),
                  header: NotificationListener<SizeChangedLayoutNotification>(
                    onNotification: (_) {
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => _measureSlot(),
                      );
                      return true;
                    },
                    child: SizeChangedLayoutNotifier(
                      child: Column(
                        children: [enter(0, _header(), leaveDy: -8)],
                      ),
                    ),
                  ),
                  // The lock is drawn by the 3D scene behind, framed to
                  // exactly this box: its height sets the lock's size
                  // (and the key's, which shares the camera).
                  lock: KeyedSubtree(
                    key: const ValueKey('home-lock-artwork'),
                    child: SizedBox(
                      key: _lockSlot,
                      width: 186,
                      height: _HomeContentState._lockSlotHeight,
                      child: _loadError != null
                          ? Center(
                              child: Text(
                                'The lock could not be drawn.',
                                textAlign: TextAlign.center,
                                style: t.footnote.copyWith(
                                  color: c.inkSecondary,
                                ),
                              ),
                            )
                          : _skeletonDue
                          // In quickly, out quicker; gone before the
                          // lock fades in.
                          ? TweenAnimationBuilder<double>(
                              tween: Tween(
                                begin: 0,
                                end: _skeletonShown ? 1 : 0,
                              ),
                              duration: _skeletonShown
                                  ? VaultMotion.base
                                  : VaultMotion.quick,
                              curve: VaultMotion.easeOut,
                              builder: (context, shown, child) =>
                                  Opacity(opacity: shown, child: child),
                              child: TickerMode(
                                enabled: _shown,
                                child: const LockSkeleton(),
                              ),
                            )
                          : null,
                    ),
                  ),
                  scan: enter(
                    1,
                    VaultToastAnchor(
                      edge: VaultToastEdge.dock,
                      child: _scanOrOnline(blocked: blocked),
                    ),
                    leaveDy: 16,
                  ),
                  shortcuts: enter(2, _tiles()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tiles() {
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal -
        48;
    final stack =
        width < 312 || MediaQuery.textScalerOf(context).scale(17) > 20.4;
    final cardWidth = stack ? width : (width - 11) / 2;
    final connect = HomeShortcutCard(
      icon: VaultIcons.qrCode,
      label: 'Connect Vizor Wallet',
      identifier: VaultSemanticIds.homeConnectWallet,
      width: cardWidth,
      onPressed: widget.onConnect,
    );
    final address = HomeShortcutCard(
      icon: VaultIcons.download,
      label: 'My address',
      identifier: VaultSemanticIds.homeShowMyAddress,
      width: cardWidth,
      onPressed: widget.onAddress,
    );
    return stack
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [connect, const SizedBox(height: 11), address],
          )
        : Row(
            children: [
              Expanded(child: connect),
              const SizedBox(width: 11),
              Expanded(child: address),
            ],
          );
  }

  /// The wallet's picture and name, with settings beside them. The
  /// passphrase wallet stands in for the wallet while it's open, with a way
  /// to close it.
  Widget _header() {
    final c = context.colors;
    final t = context.type;
    final name = widget.name;
    // Level with the picture: the two round things on the top line.
    const gearTop = -4.0;

    final header = SizedBox(
      width: double.infinity,
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          Padding(
            // Room for the settings button on both sides, so the name stays
            // centred and never runs under it.
            padding: const EdgeInsets.symmetric(
              horizontal: _GearButton.size + 12,
            ),
            child: Column(
              children: [
                SizedBox.square(
                  dimension: _avatarSize,
                  child: Swap(child: widget.avatar),
                ),
                const SizedBox(height: _nameGap),
                Swap(
                  child: Semantics(
                    key: ValueKey(name),
                    identifier: VaultSemanticIds.homeWalletName,
                    header: true,
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      style: t.headline.copyWith(color: c.ink),
                    ),
                  ),
                ),
                if (VaultIdentityScope.maybeOf(context)?.shortId
                    case final id?) ...[
                  const SizedBox(height: 2),
                  VaultShortId(value: id),
                ],
              ],
            ),
          ),
          Positioned(
            top: gearTop,
            right: -4,
            child: VaultToastAnchor(
              edge: VaultToastEdge.topRight,
              child: _GearButton(onPressed: widget.onSettings),
            ),
          ),
        ],
      ),
    );

    // Below the settings button, so it can use the full width.
    return Column(
      children: [
        header,
        Visibility(
          visible: widget.isTestnet,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Swap(
                    duration: VaultMotion.quick,
                    rise: 4,
                    child: widget.isTestnet
                        ? const TestnetBadge()
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  static const double _avatarSize = 40;
  static const double _nameGap = 12;

  /// The current state replaces Scan while blocked and remains below it after
  /// the warning is explicitly ignored.
  Widget _scanOrOnline({required bool blocked}) {
    void openGate() => widget.warning?.call();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The button's height either way, so nothing under it moves.
        SizedBox(
          height: _actionHeight,
          child: Swap(
            child: widget.scanBusy
                ? const Center(
                    key: ValueKey('home-scan-busy'),
                    child: Text('Preparing scanner…'),
                  )
                : blocked
                ? Center(
                    key: const ValueKey('online'),
                    child: widget.firstRun && !_arrivalFinished
                        ? const SizedBox.shrink()
                        : _NetworkStrip(held: true, onPressed: openGate),
                  )
                : SizedBox(
                    key: const ValueKey('scan'),
                    width: 243,
                    child: VaultButton(
                      label: 'Scan request',
                      identifier: VaultSemanticIds.actionScanRequest,
                      onPressed: widget.onScan == null ? null : _presentKey,
                    ),
                  ),
          ),
        ),
        if (widget.warning != null &&
            widget.admittedWithRisk &&
            (!widget.firstRun || _arrivalFinished))
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _NetworkStrip(held: false, onPressed: openGate),
          ),
      ],
    );
  }

  /// A main button's height.
  static const double _actionHeight = 54;
}

/// The round settings button in the header, in the shortcut cards' finish.
class _GearButton extends StatelessWidget {
  const _GearButton({required this.onPressed});

  final VoidCallback? onPressed;

  static const double size = VaultSizing.circularButton;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: VaultSemanticIds.settingsEntry,
      semanticLabel: 'Settings',
      scale: 0.92,
      onPressed: onPressed,
      builder: (context, pressed) => VaultCircularButton(
        animated: true,
        decoration: ShapeDecoration(
          color: c.isDark
              ? (pressed ? c.surfacePressed : c.surface)
              : (pressed ? c.canvas : c.surface),
          shape: const CircleBorder(),
          shadows: c.isDark ? null : VaultShadows.surface,
        ),
        child: Icon(
          VaultIcons.settings,
          size: 22,
          color: onPressed == null ? c.inkSecondary : c.ink,
        ),
      ),
    );
  }
}

class _WarnDot extends StatelessWidget {
  const _WarnDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// Current connection state. Opens the existing network sheet.
class _NetworkStrip extends StatelessWidget {
  const _NetworkStrip({required this.held, required this.onPressed});
  final bool held;
  final VoidCallback onPressed;

  static TextSpan _copy(BuildContext context, {required bool held}) => TextSpan(
    style: context.type.callout.copyWith(color: context.colors.inkSecondary),
    children: [
      TextSpan(
        text: held ? ScreenCopy.connectedToNetwork : ScreenCopy.online,
        style: context.type.callout.copyWith(
          color: context.colors.ink,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (!held) const TextSpan(text: ' · ${ScreenCopy.ignored}'),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: held
          ? VaultSemanticIds.homeConnectionWarning
          : VaultSemanticIds.homeConnectionNotice,
      semanticLabel: held
          ? ScreenCopy.connectedToNetwork
          : ScreenCopy.onlineIgnored,
      scale: 0.97,
      onPressed: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: ShapeDecoration(
          color: c.warnSoft,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _WarnDot(color: c.warn),
            const SizedBox(width: 8),
            Flexible(
              child: Text.rich(
                _copy(context, held: held),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fades and nudges a home element out of the way as [animation] runs
/// 0 → 1 (the key arriving), and back as it reverses.
class _LeaveWith extends StatelessWidget {
  const _LeaveWith({
    required this.animation,
    required this.dy,
    required this.still,
    required this.child,
  });

  final Animation<double> animation;
  final double dy;
  final bool still;
  final Widget child;

  static const Curve _curve = Interval(0, 0.55, curve: VaultMotion.easeOut);

  @override
  Widget build(BuildContext context) {
    final progress = animation.drive(CurveTween(curve: _curve));
    return FadeTransition(
      opacity: ReverseAnimation(progress),
      child: AnimatedBuilder(
        animation: progress,
        child: child,
        builder: (_, child) => Transform.translate(
          offset: Offset(0, still ? 0 : dy * progress.value),
          child: child,
        ),
      ),
    );
  }
}
