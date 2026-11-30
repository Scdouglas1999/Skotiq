/// How far a dither moves the guide star and when guiding counts as settled
/// after a dither or a start of guiding: the one set of values every dither,
/// every start of guiding and every run use. Read through
/// `guideSettleProvider`; stored as the sequencer's dither settings
/// (`sequencer_dither_*`), which are what runs have always read.
///
/// Distances are guide-camera pixels: PHD2 and the built-in guider both take
/// the settle threshold and the dither amount in pixels.
class GuideSettle {
  const GuideSettle({
    required this.pixels,
    required this.seconds,
    required this.timeoutSeconds,
    required this.ditherPixels,
    required this.ditherRaOnly,
  });

  /// The guide error, in pixels, below which guiding counts as settled.
  final double pixels;

  /// How long the error must stay below [pixels].
  final double seconds;

  /// How long to wait for that before giving up.
  final double timeoutSeconds;

  /// How far a dither moves the guide star, in pixels.
  final double ditherPixels;
  final bool ditherRaOnly;
}
