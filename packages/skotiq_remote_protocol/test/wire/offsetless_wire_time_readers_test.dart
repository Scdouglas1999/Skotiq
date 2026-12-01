// Every reader of a wire time reads a string without an offset as UTC, the
// instant the native bridge means by one. The checks compare instants, so they
// hold in any zone; only a run in a zone other than UTC (TZ=Asia/Tokyo) tells
// a reader that took the string as local time from one that did not.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../../../skotiq_core/test/harness/in_time_zone.dart';

final DateTime _instant = DateTime.utc(2026, 11, 12, 1, 9, 15);
const String _offsetless = '2026-11-12T01:09:15.000';

typedef _Reader = DateTime? Function(Map<String, dynamic> body);

void _reads(String name, Map<String, dynamic> body, String key, _Reader read) {
  test('$name reads $key without an offset as UTC', () {
    final row = {...body, key: _offsetless};
    expect(read(row)!.isAtSameMomentAs(_instant), isTrue);
  });
}

void main() => testsInTimeZone(
  'test/wire/offsetless_wire_time_readers_test.dart',
  _readers,
);

void _readers() {
  final local = _instant.toLocal();

  test('a wire time without an offset is UTC', () {
    expect(parseWireTime(_offsetless).isAtSameMomentAs(_instant), isTrue);
    expect(tryParseWireTime(_offsetless)!.isUtc, isFalse);
  });

  final run = RemoteSequenceRun(
    id: 1,
    startedAt: local,
    endedAt: local,
    status: 'completed',
  ).toJson();
  _reads(
    'a run',
    run,
    'startedAt',
    (b) => RemoteSequenceRun.fromJson(b).startedAt,
  );
  _reads('a run', run, 'endedAt', (b) => RemoteSequenceRun.fromJson(b).endedAt);

  final detail = RemoteSequenceRunDetail(
    id: 1,
    startedAt: local,
    endedAt: local,
    status: 'completed',
    frameCount: 0,
  ).toJson();
  _reads(
    'a run detail',
    detail,
    'startedAt',
    (b) => RemoteSequenceRunDetail.fromJson(b).startedAt,
  );
  _reads(
    'a run detail',
    detail,
    'endedAt',
    (b) => RemoteSequenceRunDetail.fromJson(b).endedAt,
  );

  _reads(
    'a replay event',
    RemoteReplayEvent(
      timestamp: local,
      timestampMs: _instant.millisecondsSinceEpoch,
      severity: 'info',
      message: 'Started',
    ).toJson(),
    'timestamp',
    (b) => RemoteReplayEvent.fromJson(b).timestamp,
  );

  _reads(
    'a replay frame',
    RemoteReplayFrame(
      id: 1,
      fileName: 'a.fits',
      filePath: '/f/a.fits',
      capturedAt: local,
      capturedAtMs: _instant.millisecondsSinceEpoch,
      frameType: 'light',
      exposureDuration: 60,
      binX: 1,
      binY: 1,
      isAccepted: true,
    ).toJson(),
    'capturedAt',
    (b) => RemoteReplayFrame.fromJson(b).capturedAt,
  );

  final summary = RemoteSequenceSummary(
    id: 7,
    name: 'M31',
    nodeCount: 1,
    targetCount: 1,
    exposureCount: 1,
    totalIntegrationSecs: 60,
    runCount: 1,
    tags: const [],
    isFavorite: false,
    createdAt: local,
    modifiedAt: local,
    lastRunAt: local,
  ).toJson();
  for (final key in ['createdAt', 'modifiedAt']) {
    _reads('a sequence', summary, key, (b) {
      final read = RemoteSequenceSummary.fromJson(b);
      return key == 'createdAt' ? read.createdAt : read.modifiedAt;
    });
  }
  _reads(
    'a sequence',
    summary,
    'lastRunAt',
    (b) => RemoteSequenceSummary.fromJson(b).lastRunAt,
  );

  _reads(
    'a sequence version',
    RemoteSequenceVersionSummary(
      id: 1,
      sequenceId: 7,
      createdAt: local,
    ).toJson(),
    'createdAt',
    (b) => RemoteSequenceVersionSummary.fromJson(b).createdAt,
  );
  _reads(
    'a sequence version snapshot',
    RemoteSequenceVersion(
      id: 1,
      sequenceId: 7,
      snapshotJson: '{}',
      createdAt: local,
    ).toJson(),
    'createdAt',
    (b) => RemoteSequenceVersion.fromJson(b).createdAt,
  );

  _reads(
    'a plugin',
    RemotePluginManifest(
      id: 'p',
      name: 'P',
      version: '1.0.0',
      enabled: true,
      signed: false,
      signatureValid: false,
      installedAt: local,
    ).toJson(),
    'installedAt',
    (b) => RemotePluginManifest.fromJson(b).installedAt,
  );

  _reads(
    'a notes-journal entry',
    RemoteNotesJournalEntry(
      id: 1,
      timestamp: local,
      objectName: 'M31',
      ra: 10.7,
      dec: 41.3,
    ).toJson(),
    'timestamp',
    (b) => RemoteNotesJournalEntry.fromJson(b).timestamp,
  );
  _reads(
    'a guide RMS entry',
    RemoteGuideRmsHistoryEntry(
      id: 1,
      totalRmsArcsec: 0.8,
      sampleCount: 10,
      recordedAt: local,
    ).toJson(),
    'recordedAt',
    (b) => RemoteGuideRmsHistoryEntry.fromJson(b).recordedAt,
  );
  final polar = RemotePolarAlignmentHistoryEntry(
    id: 1,
    startedAt: local,
    completedAt: local,
    autoCompleted: false,
    isNorth: true,
  ).toJson();
  _reads(
    'a polar alignment',
    polar,
    'startedAt',
    (b) => RemotePolarAlignmentHistoryEntry.fromJson(b).startedAt,
  );
  _reads(
    'a polar alignment',
    polar,
    'completedAt',
    (b) => RemotePolarAlignmentHistoryEntry.fromJson(b).completedAt,
  );

  final job = RemoteJob(
    jobId: 'j',
    operation: 'stack',
    state: 'running',
    createdAt: local,
    updatedAt: local,
  ).toJson();
  _reads('a job', job, 'createdAt', (b) => RemoteJob.fromJson(b).createdAt);
  _reads('a job', job, 'updatedAt', (b) => RemoteJob.fromJson(b).updatedAt);

  _reads(
    'a log file',
    RemoteLogFileInfo(
      name: 'skotiq.log',
      sizeBytes: 1,
      modifiedAt: local,
      isCurrent: true,
    ).toJson(),
    'modifiedAt',
    (b) => RemoteLogFileInfo.fromJson(b).modifiedAt,
  );

  _reads(
    'a dark library entry',
    RemoteDarkLibraryEntry(
      id: 1,
      filePath: '/d/a.fits',
      fileName: 'a.fits',
      exposureDuration: 60,
      sensorTempC: -10,
      gain: 100,
      offset: 10,
      binX: 1,
      binY: 1,
      frameType: 'dark',
      width: 10,
      height: 10,
      masterPath: null,
      frameCount: 1,
      createdAt: local,
      fileSize: 1,
      fileExists: true,
    ).toJson(),
    'createdAt',
    (b) => RemoteDarkLibraryEntry.fromJson(b).createdAt,
  );
  _reads(
    'a flat history entry',
    RemoteFlatHistoryEntry(
      id: 1,
      filter: 'L',
      exposureDuration: 1,
      histogramTarget: 0.5,
      adu: 30000,
      gain: 100,
      binning: 1,
      panelBrightness: null,
      skyAduRate: null,
      twilightPhase: null,
      equipmentProfileId: null,
      createdAt: local,
    ).toJson(),
    'createdAt',
    (b) => RemoteFlatHistoryEntry.fromJson(b).createdAt,
  );
  _reads(
    'a defect map',
    RemoteDefectMap(
      id: 1,
      cameraId: 'cam',
      width: 10,
      height: 10,
      temperatureBucketDecicelsius: -100,
      defectivePixelCount: 3,
      lastRebuiltAt: local,
      sourceFilePath: null,
      fileSize: null,
      fileExists: false,
    ).toJson(),
    'lastRebuiltAt',
    (b) => RemoteDefectMap.fromJson(b).lastRebuiltAt,
  );
}
