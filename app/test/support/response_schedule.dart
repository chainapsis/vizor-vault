import 'package:vizor_vault/core/qr/response_limits.dart';

Map<String, Object> responseSchedule(int primary) => {
  'canonicalBytes': (primary - 1) * ResponseLimits.responseFragmentBytes + 1,
  'frameCount': primary,
  'coarserFrameCounts': <int>[
    if (primary * 2 <= ResponseLimits.maximumCycleFrames) primary * 2,
  ],
  'repairFrameCount': primary > 1 ? primary : 0,
};

// Native slots span both densities, but each frame reports its own
// density's data count, including when the requested slot is a repair.
int responseFrameCountForSlot(int primary, int index) {
  final schedule = responseSchedule(primary);
  final primarySlots = primary + (schedule['repairFrameCount'] as int);
  if (index < primarySlots) return primary;
  return (schedule['coarserFrameCounts'] as List<int>).single;
}
