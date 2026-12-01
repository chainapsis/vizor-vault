import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';

class RecordingRetirementService implements RetirementClient {
  final launches = <String>[];
  final cancellations = <String>[];
  Future<RetirementStatus> Function(String)? onLaunch, onCancel;

  @override
  Future<RetirementStatus> launch(String id) async {
    launches.add(id);
    return onLaunch == null ? RetirementStatus.cancelled : await onLaunch!(id);
  }

  @override
  Future<RetirementStatus> cancel(String id) async {
    cancellations.add(id);
    return onCancel == null ? RetirementStatus.cancelled : await onCancel!(id);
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
