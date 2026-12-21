/// A stale preparation blocks navigation. A slow one can finish after entry
/// with pending metadata. Callers still check ownership and the source route
/// immediately before navigating.
Future<bool> settingsPreparationAllowsEntry(Future<bool> preparation) =>
    preparation.timeout(
      const Duration(milliseconds: 300),
      onTimeout: () => true,
    );
