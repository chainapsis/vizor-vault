import 'package:seal/data/retirement_service.dart';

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
