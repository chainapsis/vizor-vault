part of 'shared_request_screen.dart';

class _ReviewPhaseSemantics extends StatelessWidget {
  const _ReviewPhaseSemantics({
    required this.phase,
    required this.child,
    this.ownsScreenIdentifier = true,
  });
  final RequestPhase phase;
  final Widget child;
  final bool ownsScreenIdentifier;

  @override
  Widget build(BuildContext context) {
    final announcement = switch (phase) {
      RequestPhase.verifying => ScreenCopy.verifyingRequestAnnouncement,
      RequestPhase.reviewing => ScreenCopy.reviewReadyAnnouncement,
      RequestPhase.authorizing => ScreenCopy.signingRequest,
      RequestPhase.responded => ScreenCopy.signedResponseAnnouncement,
      _ => null,
    };
    final identifier = switch (phase) {
      RequestPhase.reviewing ||
      RequestPhase.authorizing => VaultSemanticIds.screenReview,
      RequestPhase.responded => VaultSemanticIds.screenResponse,
      _ => VaultSemanticIds.screenRequestScan,
    };
    if (announcement == null) {
      return Semantics(
        identifier: ownsScreenIdentifier ? identifier : null,
        container: true,
        child: child,
      );
    }
    if (phase == RequestPhase.responded) {
      return Stack(
        children: [
          Semantics(
            container: true,
            identifier: ownsScreenIdentifier ? identifier : null,
            child: child,
          ),
          Semantics(
            key: ValueKey('shared-request-phase-${phase.name}'),
            container: true,
            liveRegion: true,
            label: announcement,
            child: const SizedBox.shrink(),
          ),
        ],
      );
    }
    return Semantics(
      key: ValueKey('shared-request-phase-${phase.name}'),
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      label: announcement,
      identifier: ownsScreenIdentifier ? identifier : null,
      child: child,
    );
  }
}
