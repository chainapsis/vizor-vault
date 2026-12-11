import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';

import 'session_state_fakes.dart';

class RecordingRetirementService implements RetirementClient {
  RecordingSessionStates? sessions;
  final launches = <String>[];
  final cancellations = <String>[];
  Future<RetirementStatus> Function(String)? onLaunch, onCancel;

  @override
  Future<RetirementStatus> launch(String id) async {
    launches.add(id);
    final result = onLaunch == null
        ? RetirementStatus.cancelled
        : await onLaunch!(id);
    if (result == RetirementStatus.removed) sessions?.locked();
    return result;
  }

  @override
  Future<RetirementStatus> cancel(String id) async {
    cancellations.add(id);
    final result = onCancel == null
        ? RetirementStatus.cancelled
        : await onCancel!(id);
    if (result == RetirementStatus.removed) sessions?.locked();
    return result;
  }
}

/// The confirmed-removal native contract, without a MethodChannel in host tests.
class RemovalNetworkService implements SignerNetworkClient {
  int reads = 0;
  @override
  Future<RuntimeNetworkState> refresh() async {
    reads++;
    return RuntimeNetworkState(network: 1, epoch: signerNetworkState.epoch + 1);
  }

  @override
  Future<RuntimeNetworkState> switchTo(int target, {String? session}) =>
      throw UnimplementedError();
}
