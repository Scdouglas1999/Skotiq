import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

void main() {
  test('cloud motion: null before the first reading, refused when absent', () {
    expect(
      CloudMotionAnswer.fromJson(
        const CloudMotionAnswer(cloudMotion: null).toJson(),
      ).cloudMotion,
      isNull,
    );
    expect(() => CloudMotionAnswer.fromJson({}), throwsFormatException);
    expect(
      () => CloudMotionAnswer.fromJson({'cloudMotion': 3}),
      throwsFormatException,
    );
  });

  test('recovery answers read back what the host writes', () {
    expect(
      RecoveryContextAnswer.fromJson(
        const RecoveryContextAnswer(context: '{"cause":"x"}').toJson(),
      ).context,
      '{"cause":"x"}',
    );
    expect(RecoveryHistoryAnswer.fromJson({}).history, '[]');
    expect(
      HasCheckpointAnswer.fromJson(
        const HasCheckpointAnswer(hasCheckpoint: true).toJson(),
      ).hasCheckpoint,
      isTrue,
    );
    expect(() => HasCheckpointAnswer.fromJson({}), throwsFormatException);
  });

  test('optional request fields are left out, not sent as null', () {
    expect(
      const PluginNodeFinishedRequest(
        nodeId: 'n',
        requestId: 'r',
        success: true,
      ).toJson(),
      {'nodeId': 'n', 'requestId': 'r', 'success': true},
    );
  });
}
