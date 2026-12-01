import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/imaging/frame_grade.dart';

void main() {
  test('stored grades keep their strings', () {
    expect(
      {for (final g in FrameGrade.values) g: g.recordName},
      {
        FrameGrade.pass: 'pass',
        FrameGrade.reject: 'reject',
        FrameGrade.pending: 'pending',
      },
    );
  });

  test('older writers\' grade words read as the grade they meant', () {
    expect(
      [
        for (final word in [
          'pass',
          'Accepted',
          'reject',
          'rejected',
          'pending',
          'borderline',
          'REVIEW',
          '',
          'graded',
          null,
        ])
          FrameGrade.fromRecord(word),
      ],
      [
        FrameGrade.pass,
        FrameGrade.pass,
        FrameGrade.reject,
        FrameGrade.reject,
        FrameGrade.pending,
        FrameGrade.pending,
        FrameGrade.pending,
        null,
        null,
        null,
      ],
    );
  });
}
