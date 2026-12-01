// The tally against the WIRE shape, not a convenient one.
//
// The step's report crosses under `report` as its kind beside its fields, as
// the generated codec writes `InstructionProgressDetail`.
//
// The second half of this file pins the id-less boundary: `ExposureCompleted`
// carries no node id on the wire (the generated codec's ExposureCompleted
// case has frame/total/duration only), and `NodeStarted` for the next node can be
// emitted BEFORE the previous node's last frame. Attributing an id-less event
// to "the run's current node" therefore credits the wrong node — a join by
// position, with the node id available in the structured event.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

SkotiqEvent _seq(String type, Map<String, dynamic> data) => SkotiqEvent(
  timestamp: DateTime.now().microsecondsSinceEpoch,
  severity: EventSeverity.info,
  category: EventCategory.sequencer,
  eventType: type,
  data: data,
);

/// `SequencerEvent::InstructionProgress` exactly as the wire carries it.
SkotiqEvent _exposureProgress(String nodeId, int frame, int total) =>
    _seq('InstructionProgress', {
      'node_id': nodeId,
      'instruction': 'Exposure',
      'progress_percent': frame / total * 100.0,
      'report': {
        'kind': 'Exposure',
        'frame': frame,
        'total': total,
        'duration_secs': 15.0,
      },
    });

/// A Smart Exposure step's report after a burst, as the wire carries it.
SkotiqEvent _smartProgress(
  String nodeId,
  String filter,
  int frameInPlan,
  int totalFrames,
) => _seq('InstructionProgress', {
  'node_id': nodeId,
  'instruction': 'Smart Exposure',
  'progress_percent': 0.0,
  'report': {
    'kind': 'SmartExposure',
    'current_filter': filter,
    'plan_index': 0,
    'total_plans': 2,
    'frame_in_plan': frameInPlan,
    'total_frames': totalFrames,
  },
});

void main() {
  const node1 = '7837c026-node-one';
  const node2 = '9617e5f0-node-two';

  test('the wire shape reaches the tally', () {
    final tally = RunRecordNotifier();
    _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));
    for (var frame = 1; frame <= 4; frame++) {
      _applyTally(tally, _exposureProgress(node1, frame, 4));
    }

    expect(
      tally.state.tally[node1],
      const NodeExposureTally(captured: 4, planned: 4),
      reason: 'the node-addressed source must reach the tally on the real path',
    );
  });

  test('a report missing its fields is ignored, not counted', () {
    final tally = RunRecordNotifier();
    _applyTally(
      tally,
      _seq('InstructionProgress', {
        'node_id': node1,
        'report': {'kind': 'Exposure'},
      }),
    );

    expect(tally.state.tally, isEmpty);
  });

  test('the node boundary cannot credit node 2 with node 1 frames', () {
    final tally = RunRecordNotifier();
    _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));
    for (var frame = 1; frame <= 3; frame++) {
      _applyTally(tally, _exposureProgress(node1, frame, 4));
      _applyTally(
        tally,
        _seq('ExposureCompleted', {
          'frame': frame,
          'total': 4,
          'duration_secs': 15.0,
        }),
      );
    }

    // The waveF ordering: NodeStarted for node 2 is emitted 53 us BEFORE
    // node 1's final frame, so the run's "current node" has already advanced.
    _applyTally(tally, _seq('NodeStarted', {'node_id': node2}));
    _applyTally(tally, _exposureProgress(node1, 4, 4));
    _applyTally(
      tally,
      _seq('ExposureCompleted', {
        'frame': 4,
        'total': 4,
        'duration_secs': 15.0,
      }),
    );

    expect(
      tally.state.tally[node1],
      const NodeExposureTally(captured: 4, planned: 4),
      reason: 'the finished node captured four frames and must read 4 / 4',
    );
    expect(
      tally.state.tally[node2],
      isNull,
      reason: 'node 2 has captured nothing; crediting it is join-by-position',
    );
  });

  test('structured progress with no node id is not attributed to anyone', () {
    final tally = RunRecordNotifier();
    _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));
    _applyTally(
      tally,
      _seq('InstructionProgress', {
        'instruction': 'Exposure',
        'report': {'kind': 'Exposure', 'frame': 2, 'total': 4},
      }),
    );

    expect(tally.state.tally, isEmpty);
  });

  test('a fresh pass over a node clears the previous pass frames', () {
    final tally = RunRecordNotifier();
    for (var frame = 1; frame <= 4; frame++) {
      _applyTally(tally, _exposureProgress(node1, frame, 4));
    }
    _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));

    expect(tally.state.tally[node1], isNull);
  });

  // A Smart Exposure takes its frames in bursts it delegates under its own
  // node id: each burst reports Exposure k/batch, then the step reports its
  // per-filter count (`total_frames` 0 when it loops until stopped).
  test(
    'a looping Smart Exposure counts every frame it took, with no total',
    () {
      final tally = RunRecordNotifier();
      _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));
      for (final (filter, n) in [('L', 1), ('R', 1), ('L', 2), ('R', 2)]) {
        _applyTally(tally, _exposureProgress(node1, 1, 1));
        _applyTally(tally, _smartProgress(node1, filter, n, 0));
      }

      final frames = exposureNodeFrames(
        tally: tally.state.tally[node1],
        status: NodeStatus.running,
      );
      expect(frames?.captured, 4);
      expect(frames?.planned, isNull);
    },
  );

  test('a Smart Exposure with counts counts its frames across bursts', () {
    final tally = RunRecordNotifier();
    _applyTally(tally, _seq('NodeStarted', {'node_id': node1}));
    for (final (filter, n) in [('L', 2), ('R', 2), ('L', 4)]) {
      _applyTally(tally, _exposureProgress(node1, 1, 2));
      _applyTally(tally, _exposureProgress(node1, 2, 2));
      _applyTally(tally, _smartProgress(node1, filter, n, 4));
    }

    final frames = exposureNodeFrames(
      tally: tally.state.tally[node1],
      status: NodeStatus.running,
      plannedFallback: 8,
    );
    expect(frames?.captured, 6);
    expect(frames?.planned, 8);

    // The next burst's first frame counts before the step reports it.
    _applyTally(tally, _exposureProgress(node1, 1, 2));
    expect(tally.state.tally[node1]?.captured, 7);
    _applyTally(tally, _smartProgress(node1, 'R', 3, 4));
    expect(tally.state.tally[node1]?.captured, 7);
  });
}

void _applyTally(RunRecordNotifier tally, SkotiqEvent event) {
  final typed = sequencerEventOf(event);
  if (typed != null) applyRunEventToNodeExposureTally(tally, typed);
}
