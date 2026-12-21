import 'package:vizor_vault/core/qr/response_limits.dart';

Map<String, Object> responseSchedule(int primary) => {
  'frameCount': primary,
  'coarserFrameCounts': <int>[
    if (primary * 2 <= ResponseLimits.maximumCycleFrames) primary * 2,
  ],
  'repairFrameCount': primary > 1 ? primary : 0,
};
