import 'package:vault/data/signer_network.dart';
import 'package:vault/data/retirement_service.dart';

class RecordingRetirementService implements RetirementService {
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
class RemovalNetworkService implements NetworkService {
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
