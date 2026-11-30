/// The standard Night Narrator detector set, shared by the service and the
/// unit tests.
library;

import 'narrator_engine.dart';
import 'detectors/discovery_detectors.dart';
import 'detectors/first_light_detectors.dart';
import 'detectors/milestone_detectors.dart';
import 'detectors/conditions_detectors.dart';
import 'detectors/equipment_detectors.dart';
import 'detectors/quality_detectors.dart';

/// The full detector catalog (22 detectors), discovery-first. The three First
/// Light (Pillar B) difference-imaging detectors join the original 19.
NarratorEngine buildDefaultNarratorEngine() {
  return NarratorEngine(
    detectors: [
      // Discovery
      MovingObjectDetector(),
      LightCurveEventDetector(),
      PeriodFoundDetector(),
      // First Light (Pillar B) — difference-imaging discoveries.
      TransientDiscoveryDetector(),
      BrighteningDetector(),
      MoverDetector(),
      // Milestone
      LimitingMagDetector(),
      CalibrationLockedDetector(),
      BestSeeingDetector(),
      IntegrationMilestoneDetector(),
      // Conditions
      TransparencyTrendDetector(),
      SkyDarknessDetector(),
      CloudsVsFocusDetector(),
      ExcellentTransparencyDetector(),
      // Equipment
      TiltDetector(),
      FocusDriftDetector(),
      GradientDetector(),
      GuidingDegradedDetector(),
      // Quality / pipeline
      ClippingDetector(),
      RejectBurstDetector(),
      SolveDropDetector(),
      PipelineFailureDetector(),
    ],
  );
}
