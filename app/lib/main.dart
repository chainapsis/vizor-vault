import 'package:material_ui/material_ui.dart';

import 'core/native/native_client.dart';
import 'core/native/presentation_preferences_client.dart';
import 'core/wallet/setup_metadata_client.dart';
import 'app/error_reporting.dart';
import 'app/vault_controller.dart';
import 'app/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installVaultErrorHandlers();
  runApp(
    VaultApp(
      controller: VaultController(PlatformCapabilityClient()),
      accountDisplayNameStore: PlatformAccountDisplayNameClient(),
      setupMetadataService: PlatformSetupMetadataClient(),
    ),
  );
}
