/// Autofocus result types.
///
/// These types mirror the Rust autofocus structs but are pure Dart types.
library;

/// A single focus data point (position and HFR)
class FocusDataPoint {
  final int position;
  final double hfr;
  final double? fwhm;
  final int starCount;

  const FocusDataPoint({
    required this.position,
    required this.hfr,
    this.fwhm,
    required this.starCount,
  });

  factory FocusDataPoint.fromJson(Map<String, dynamic> json) {
    return FocusDataPoint(
      position: json['position'] as int,
      hfr: (json['hfr'] as num).toDouble(),
      fwhm: (json['fwhm'] as num?)?.toDouble(),
      starCount: json['starCount'] as int? ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'position': position,
    'hfr': hfr,
    'fwhm': fwhm,
    'starCount': starCount,
  };
}

/// Autofocus result containing all data for display and analysis
class AutofocusResult {
  final int bestPosition;
  final double bestHfr;
  final List<FocusDataPoint> focusData;
  final String method;
  final double? temperature;
  final int timestamp;
  final double curveFitQuality;
  final bool backlashApplied;

  const AutofocusResult({
    required this.bestPosition,
    required this.bestHfr,
    required this.focusData,
    required this.method,
    this.temperature,
    required this.timestamp,
    required this.curveFitQuality,
    required this.backlashApplied,
  });

  factory AutofocusResult.fromJson(Map<String, dynamic> json) {
    return AutofocusResult(
      bestPosition: json['bestPosition'] as int,
      bestHfr: (json['bestHfr'] as num).toDouble(),
      focusData: (json['focusData'] as List)
          .map((e) => FocusDataPoint.fromJson(e as Map<String, dynamic>))
          .toList(),
      method: json['method'] as String,
      temperature: (json['temperature'] as num?)?.toDouble(),
      timestamp: json['timestamp'] as int,
      curveFitQuality: (json['curveFitQuality'] as num).toDouble(),
      backlashApplied: json['backlashApplied'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'bestPosition': bestPosition,
    'bestHfr': bestHfr,
    'focusData': focusData.map((e) => e.toJson()).toList(),
    'method': method,
    'temperature': temperature,
    'timestamp': timestamp,
    'curveFitQuality': curveFitQuality,
    'backlashApplied': backlashApplied,
  };

  bool get isGoodFocus => curveFitQuality > 0.9;
}

class AutofocusConfig {
  final double exposureTime;
  final int stepSize;
  final int stepsOut;
  final String method; // "VCurve", "Hyperbolic", "Parabolic"
  final int binning;

  const AutofocusConfig({
    required this.exposureTime,
    required this.stepSize,
    required this.stepsOut,
    required this.method,
    required this.binning,
  });

  factory AutofocusConfig.fromJson(Map<String, dynamic> json) {
    return AutofocusConfig(
      exposureTime: (json['exposureTime'] as num).toDouble(),
      stepSize: json['stepSize'] as int,
      stepsOut: json['stepsOut'] as int,
      method: json['method'] as String,
      binning: json['binning'] as int,
    );
  }

  Map<String, dynamic> toJson() => {
    'exposureTime': exposureTime,
    'stepSize': stepSize,
    'stepsOut': stepsOut,
    'method': method,
    'binning': binning,
  };
}
