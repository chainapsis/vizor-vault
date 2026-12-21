part of 'settings_screen.dart';

class _OfflineCheck extends StatefulWidget {
  const _OfflineCheck({required this.connections});
  final ConnectionStateController? connections;

  @override
  State<_OfflineCheck> createState() => _OfflineCheckState();
}

class _OfflineCheckState extends State<_OfflineCheck> {
  final _confirmed = <DeviceCheckId>{};

  bool get _noPath {
    final data = widget.connections?.observation;
    return data?.support == ConnectionSupport.iosPath &&
        data?.networkStatus == NetworkConnectionStatus.notDetected;
  }

  DeviceCheckProjection get _projection => _noPath
      ? DeviceCheckProjection.iosOfflineChecklist()
      : DeviceCheckProjection(
          observation: widget.connections?.observation,
          support:
              widget.connections?.service.support ??
              ConnectionSupport.staticOnly,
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
    final noPath = _noPath;
    final complete =
        checks.manual.isEmpty &&
        checks.observed.isNotEmpty &&
        checks.observed.every(deviceCheckIsSafe);
    final heading = blocking
        ? 'This phone is not offline'
        : noPath
        ? 'Not connected'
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
          if (!blocking && !complete && !noPath)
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
                  : ConnectionSignal.observedOff,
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
