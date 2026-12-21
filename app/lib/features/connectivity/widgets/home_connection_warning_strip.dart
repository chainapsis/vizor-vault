part of 'home_connection_warning.dart';

/// A display-only warning for an admitted scan or frozen review.
class HomeConnectionWarningStrip extends StatelessWidget {
  const HomeConnectionWarningStrip({super.key, required this.connections});

  final ConnectionStateController connections;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connections,
    builder: (context, _) {
      final observation = connections.observation;
      if (observation.homeBlockingCauses.isEmpty) {
        return const SizedBox.shrink();
      }
      return Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 20),
          child: const Note(ScreenCopy.connectedToNetwork, tone: NoteTone.warn),
        ),
      );
    },
  );
}
