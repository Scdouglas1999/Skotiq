/// The run grader's verdict on a saved frame, as `captured_images.runtime_grade`
/// stores it.
enum FrameGrade {
  pass('pass'),
  reject('reject'),

  /// Between the pass and reject thresholds: kept, and shown for review.
  pending('pending');

  const FrameGrade(this.recordName);

  /// The `captured_images.runtime_grade` value.
  final String recordName;

  /// The grade a stored value names, any case; null for none or a value no
  /// grade spells. Older writers stored `accepted`, `rejected`, `borderline`
  /// and `review`, which stored rows still hold.
  static FrameGrade? fromRecord(String? value) =>
      switch (value?.toLowerCase()) {
        'pass' || 'accepted' => FrameGrade.pass,
        'reject' || 'rejected' => FrameGrade.reject,
        'pending' || 'borderline' || 'review' => FrameGrade.pending,
        _ => null,
      };
}
