/// Bodies of the `SequencerApi` routes whose value types are core models: the
/// host writes them with the `*Answer` function, the network backend reads
/// them with the matching `*FromWire` function.
library;

import '../sequence/sequence_models.dart' show AdaptiveSwapSnapshot;

/// `GET /api/sequencer/adaptive-swap`: the run's adaptive-swap snapshot, or
/// null when no adaptive swap is running.
Map<String, Object?> adaptiveSwapAnswer(AdaptiveSwapSnapshot? snapshot) => {
  'adaptiveSwap': snapshot?.toJson(),
};

AdaptiveSwapSnapshot? adaptiveSwapFromWire(Map<String, dynamic> json) {
  final value = json['adaptiveSwap'];
  if (value == null) return null;
  if (value is Map<String, dynamic>) {
    return AdaptiveSwapSnapshot.fromJson(value);
  }
  throw const FormatException(
    'adaptive swap answer.adaptiveSwap must be an object or null',
  );
}
