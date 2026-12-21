import 'package:flutter/services.dart';

import '../native/native_client.dart';
import 'wallet_selection_controller.dart';
import '../native/native_outcome.dart';
import '../native/native_support_diagnostic.dart';
import '../native/credential_operation_client.dart';
import '../native/credential_operation_contract.dart';
import '../native/credential_operation_start.dart';

/// A process-only display/validation mirror. Native code owns policy.
final class RuntimeNetworkState {
  const RuntimeNetworkState({required this.network, required this.epoch});
  final int network;
  final int epoch;
  String get name => network == 1 ? 'mainnet' : 'testnet';
  static RuntimeNetworkState parse(Object? value) {
    if (value is! Map ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'network', 'epoch'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['network'] is! int ||
        !const {1, 2}.contains(value['network']) ||
        value['epoch'] is! int ||
        (value['epoch'] as int) < 1) {
      throw const NativeFailure('vault_network_mismatch');
    }
    return RuntimeNetworkState(
      network: value['network'] as int,
      epoch: value['epoch'] as int,
    );
  }
}

RuntimeNetworkState _selected = const RuntimeNetworkState(network: 1, epoch: 1);
RuntimeNetworkState get signerNetworkState => _selected;
String get kSignerNetwork => _selected.name;

/// A successful activation reply could not be verified. The previous selection
/// must not be presented as usable when native publication may have occurred.
final class NetworkActivationUncertain extends NativeFailure {
  const NetworkActivationUncertain() : super('vault_network_mismatch');
}

abstract interface class SignerNetworkClient {
  Future<RuntimeNetworkState> switchTo(int target, {String? session});
  Future<RuntimeNetworkState> refresh();
}

final class PlatformSignerNetworkClient implements SignerNetworkClient {
  PlatformSignerNetworkClient({this.credentialOperations});
  final CredentialOperationRunner? credentialOperations;
  @override
  Future<RuntimeNetworkState> refresh() async {
    await verifyNativeSignerNetwork();
    return signerNetworkState;
  }

  @override
  Future<RuntimeNetworkState> switchTo(int target, {String? session}) async {
    final source = _selected;
    if (!const {1, 2}.contains(target) || target == source.network) {
      throw const NativeFailure('vault_network_mismatch');
    }
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.networkSwitch,
        'networkSwitch',
        {
          'version': 2,
          'session': WalletSelectionController.parse(
            session ?? WalletSelectionController.latest,
          ),
          'target': target,
        },
      );
      if (receipt.outcome != CredentialOutcome.completed) {
        throw const NativeFailure('vault_cancelled');
      }
      final reply = credentialPurposeValue(receipt);
      RuntimeNetworkState result;
      try {
        result = RuntimeNetworkState.parse(reply);
      } catch (_) {
        throw const NetworkActivationUncertain();
      }
      if (result.network != target ||
          result.epoch <= source.epoch ||
          !identical(source, _selected)) {
        throw const NetworkActivationUncertain();
      }
      _selected = result;
      return result;
    } on PlatformException catch (error) {
      final failure = NativeFailure(
        error.code,
        diagnostic: NativeSupportDiagnostic.tryParse(error.details),
      );
      if (NativeFailureInfo(failure).kind == NativeFailureKind.unknown) {
        throw const NetworkActivationUncertain();
      }
      throw failure;
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NetworkActivationUncertain();
    }
  }
}

Future<void> verifyNativeSignerNetwork() async {
  try {
    final state = RuntimeNetworkState.parse(
      await PlatformCapabilityClient.channel.invokeMethod<Object?>(
        'networkState',
      ),
    );
    if (state.epoch < _selected.epoch ||
        state.epoch == _selected.epoch && state.network != _selected.network) {
      throw const NativeFailure('vault_network_mismatch');
    }
    _selected = state;
  } on NativeFailure {
    rethrow;
  } catch (_) {
    throw const NativeFailure('vault_network_mismatch');
  }
}
