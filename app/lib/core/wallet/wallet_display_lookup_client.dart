import 'wallet_display_identity.dart';
import 'wallet_selection_controller.dart';

/// Reads display metadata for the exact observed native selection.
abstract interface class WalletDisplayLookupClient {
  Future<String> captureSelection();
  String? get latestSelection;
  Future<WalletDisplayIdentity> readIdentity(
    String session, {
    required String viewingGeneration,
  });
}

final class PlatformWalletDisplayLookupClient
    implements WalletDisplayLookupClient {
  const PlatformWalletDisplayLookupClient();

  @override
  Future<String> captureSelection() => WalletSelectionController.capture();
  @override
  String? get latestSelection => WalletSelectionController.latest;
  @override
  Future<WalletDisplayIdentity> readIdentity(
    String session, {
    required String viewingGeneration,
  }) =>
      WalletDisplayIdentity.read(session, viewingGeneration: viewingGeneration);
}
