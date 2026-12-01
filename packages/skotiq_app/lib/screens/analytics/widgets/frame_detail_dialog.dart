import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/errors.dart' show userFacingError;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart'
    show frameForensicsReadsProvider, hostPathsProvider, loggingServiceProvider;
import 'package:skotiq_core/services.dart'
    show FrameQualityAssessment, imagingRecordsProvider;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/filter_label.dart';
import '../../../utils/snackbar_helper.dart';
import '../../../widgets/frame_thumbnail_loader.dart';
import '../analytics_providers.dart' show dbSessionImagesProvider;

/// Opens the frame inspector for [image].
///
/// Returns true when the frame's accepted flag changed, so the caller can
/// refresh whatever list it came from.
Future<bool> showFrameDetailDialog(
  BuildContext context, {
  required DbCapturedImage image,
  FrameQualityAssessment? assessment,
  FramePhotometricCalibrationRow? calibration,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    builder: (_) => FrameDetailDialog(
      image: image,
      assessment: assessment,
      calibration: calibration,
    ),
  );
  return changed == true;
}

/// The color a rejection cause is drawn in, wherever a cause is shown.
Color forensicsCauseColor(LikelyCause cause, SkotiqColors colors) =>
    switch (cause) {
      LikelyCause.cloudPassage => colors.textMuted,
      LikelyCause.seeingSpike => colors.warning,
      LikelyCause.guidingFailure => colors.error,
      LikelyCause.windGust => colors.accent,
      LikelyCause.satellitePass => colors.info,
      LikelyCause.hotPixelOrCosmic => colors.warning,
      LikelyCause.focusDrift => colors.error,
      LikelyCause.unknown => colors.textSecondary,
    };

/// The one inspector for a captured frame: its preview, what was recorded
/// with it, why the grader rejected it (the forensic record) and the
/// reject/restore control.
///
/// Opened with the captured image, the forensic record, or both. A record
/// that names its captured image brings that image's row in, so every entry
/// point shows the same frame the same way.
class FrameDetailDialog extends ConsumerStatefulWidget {
  final DbCapturedImage? image;
  final FrameForensicsRecord? record;
  final FrameQualityAssessment? assessment;
  final FramePhotometricCalibrationRow? calibration;

  const FrameDetailDialog({
    super.key,
    this.image,
    this.record,
    this.assessment,
    this.calibration,
  }) : assert(image != null || record != null);

  /// Opens the inspector for captured image [imageId]: its row and its
  /// forensic record, whichever this machine has.
  static Future<void> showForFrame(
    BuildContext context, {
    required int imageId,
  }) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final DbCapturedImage? image;
    final FrameForensicsRecord? record;
    try {
      image = await container.read(imagingRecordsProvider).getImageById(
            imageId,
          );
      record = await container
          .read(frameForensicsReadsProvider)
          .loadForCapturedImage(imageId);
    } catch (error) {
      if (!context.mounted) return;
      await _showNotice(
        context,
        title: 'Could not read the frame',
        message: 'Captured image $imageId could not be read: '
            '${userFacingError(error)}',
      );
      return;
    }
    if (!context.mounted) return;
    if (record == null && image == null) {
      await _showNotice(
        context,
        title: 'Frame not found',
        message:
            'Captured image $imageId has no frame record or forensic record.',
      );
      return;
    }
    await showDialog<bool>(
      context: context,
      builder: (_) => FrameDetailDialog(image: image, record: record),
    );
  }

  static Future<void> _showNotice(
    BuildContext context, {
    required String title,
    required String message,
  }) =>
      showDialog<void>(
        context: context,
        builder: (ctx) => SkotiqDialog(
          title: title,
          width: 480,
          actions: [
            SkotiqButton(
              label: 'Close',
              variant: ButtonVariant.ghost,
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
          child: Text(message),
        ),
      );

  @override
  ConsumerState<FrameDetailDialog> createState() => _FrameDetailDialogState();
}

class _FrameDetailDialogState extends ConsumerState<FrameDetailDialog> {
  DbCapturedImage? _image;
  FrameForensicsRecord? _record;
  Future<FrameThumbnailPayload>? _preview;
  bool _isAccepted = true;
  bool _changed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _record = widget.record;
    final image = widget.image;
    if (image != null) {
      _showImage(image);
      if (_record == null) _lookUpRecord(image.id);
    } else if (_record?.capturedImageId case final id?) {
      _lookUpImage(id);
    }
  }

  Future<void> _lookUpRecord(int imageId) async {
    final log = ref.read(loggingServiceProvider);
    try {
      final record = await ref
          .read(frameForensicsReadsProvider)
          .loadForCapturedImage(imageId);
      if (!mounted || record == null) return;
      setState(() => _record = record);
    } catch (error) {
      log.warning(
        'Frame inspector could not read the forensic record of captured '
        'image $imageId: ${userFacingError(error)}',
        source: 'FrameDetailDialog',
      );
    }
  }

  void _showImage(DbCapturedImage image) {
    _image = image;
    _isAccepted = image.isAccepted;
    _preview = loadFrameThumbnail(ref, image);
  }

  Future<void> _lookUpImage(int imageId) async {
    final log = ref.read(loggingServiceProvider);
    try {
      final image = await ref.read(imagingRecordsProvider).getImageById(
            imageId,
          );
      if (!mounted || image == null) return;
      setState(() => _showImage(image));
    } catch (error) {
      log.warning(
        'Frame inspector could not read captured image $imageId: '
        '${userFacingError(error)}',
        source: 'FrameDetailDialog',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final image = _image;
    final record = _record;

    return SkotiqDialog(
      title: image?.fileName ?? _fileNameOf(record!.rejectPath),
      icon: LucideIcons.image,
      width: 560,
      closeEnabled: !_busy,
      onClose: () => Navigator.of(context).pop(_changed),
      actions: [
        if (image != null)
          SkotiqButton(
            label: _isAccepted ? 'Reject frame' : 'Restore frame',
            icon: _isAccepted ? LucideIcons.flag : LucideIcons.check,
            variant: ButtonVariant.secondary,
            onPressed: _busy ? null : _toggleAccepted,
          ),
        SkotiqButton(
          label: 'Close',
          variant: ButtonVariant.ghost,
          onPressed: _busy ? null : () => Navigator.of(context).pop(_changed),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _previewWell(colors),
          const SizedBox(height: SkotiqTokens.spaceLg),
          if (record != null) ...[
            _CauseBlock(record: record, colors: colors),
            const SizedBox(height: SkotiqTokens.spaceLg),
          ] else if (image != null && !_isAccepted) ...[
            SkotiqBanner(
              tone: BannerTone.warning,
              title: 'Rejected',
              message: image.rejectionReason?.trim().isNotEmpty == true
                  ? image.rejectionReason!
                  : 'This frame is excluded from stacks and session totals.',
            ),
            const SizedBox(height: SkotiqTokens.spaceLg),
          ],
          if (image != null && widget.assessment != null) ...[
            Text(
              widget.assessment!.summaryLine,
              style: SkotiqTypography.bodySm.copyWith(
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(height: SkotiqTokens.spaceXs),
            Text(
              widget.assessment!.scoreExplanation,
              style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
          ],
          _FactRows(
            rows: image != null
                ? _imageRows(image, record)
                : _recordRows(record!),
            colors: colors,
          ),
          if (record != null) ...[
            const SizedBox(height: SkotiqTokens.spaceLg),
            _SectionLabel(label: 'Environment at capture', colors: colors),
            const SizedBox(height: SkotiqTokens.spaceSm),
            if (record.environment.isEmpty)
              Text(
                'No telemetry available at capture time.',
                style: SkotiqTypography.caption.copyWith(
                  color: colors.textMuted,
                ),
              )
            else
              _FactRows(rows: _environmentRows(record), colors: colors),
          ],
        ],
      ),
    );
  }

  Widget _previewWell(SkotiqColors colors) {
    final preview = _preview;
    return SizedBox(
      height: preview == null ? 96 : 240,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.well,
          borderRadius: SkotiqTokens.borderRadiusMd,
          border: Border.all(color: colors.border),
        ),
        child: preview == null
            ? _NoPreview(
                colors: colors,
                message: 'No preview available for this frame.',
              )
            : FutureBuilder<FrameThumbnailPayload>(
                future: preview,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: SkotiqMark(
                          motion: SkotiqMarkMotion.loading,
                          size: 22,
                        ),
                      ),
                    );
                  }
                  final payload = snapshot.data ??
                      const FrameThumbnailPayload(fileExists: false);
                  if (payload.bytes != null && payload.bytes!.isNotEmpty) {
                    return ClipRRect(
                      borderRadius: SkotiqTokens.borderRadiusMd,
                      child: Image.memory(payload.bytes!, fit: BoxFit.contain),
                    );
                  }
                  final filePath = _image!.filePath;
                  final local = ref.read(hostPathsProvider).local(filePath);
                  if (payload.fileExists &&
                      isDisplayableImagePath(filePath) &&
                      local != null) {
                    return ClipRRect(
                      borderRadius: SkotiqTokens.borderRadiusMd,
                      child: Image.file(File(local), fit: BoxFit.contain),
                    );
                  }
                  // The usual cause is a FITS frame whose thumbnail was never
                  // cached; saying so keeps the dialog from reading as broken.
                  return _NoPreview(
                    colors: colors,
                    message: payload.fileExists
                        ? 'No cached preview for this frame. The file is on '
                            'disk but has no thumbnail.'
                        : 'No preview available for this frame.',
                  );
                },
              ),
      ),
    );
  }

  List<(String, String)> _imageRows(
    DbCapturedImage image,
    FrameForensicsRecord? record,
  ) {
    final calibration = widget.calibration;
    return [
      (
        'Captured',
        '${ClockFormat.weekdayMonthDayYear(image.capturedAt.toLocal())} · '
            '${ClockFormat.hms(image.capturedAt.toLocal())}'
      ),
      if (record != null)
        ('Frame', '${record.frameIndex} of ${record.totalFrames}'),
      ('Frame type', image.frameType),
      ('Exposure', QuantityFormat.exposure(image.exposureDuration)),
      ('Filter', filterLabel(image.filter)),
      if (image.gain != null)
        (
          image.recordedGainKind.label,
          image.recordedGainKind.valueText(image.gain!),
        ),
      if (image.offset != null && image.recordedGainKind == GainKind.gain)
        ('Offset', '${image.offset}'),
      ('Binning', '${image.binX}x${image.binY}'),
      if (image.sensorTemp != null)
        ('Sensor temperature', formatCelsius(image.sensorTemp!)),
      if (image.hfr != null) ('HFR', '${image.hfr!.toStringAsFixed(2)} px'),
      if (record?.eccentricity case final eccentricity?)
        ('Eccentricity', eccentricity.toStringAsFixed(2)),
      if (image.starCount != null) ('Stars detected', '${image.starCount}'),
      // The rail's tile shows the advisory score and the database keeps the
      // recorded one; they differ by the review penalties, so each is named.
      if (image.qualityScore != null)
        (
          'Recorded quality score',
          '${image.qualityScore!.toStringAsFixed(1)} / 100'
        ),
      if (widget.assessment != null)
        (
          'Advisory score',
          '${widget.assessment!.advisoryScore.toStringAsFixed(0)} / 100'
        ),
      if (image.guidingRmsTotal != null)
        ('Guiding RMS', '${image.guidingRmsTotal!.toStringAsFixed(2)} px'),
      if (image.focuserPosition != null)
        ('Focuser position', '${image.focuserPosition} steps'),
      if (image.mountAltitude != null)
        ('Mount altitude', '${image.mountAltitude!.toStringAsFixed(1)}°'),
      // solvedRa is in hours (the ASCOM convention), printed as h/m/s.
      if (image.isPlateSolved &&
          image.solvedRa != null &&
          image.solvedDec != null)
        (
          'Solved position',
          'RA ${CoordinateFormat.raReadout(image.solvedRa!)}  '
              'Dec ${CoordinateFormat.decReadout(image.solvedDec!)}'
        ),
      if (image.solvedPixelScale != null)
        (
          'Pixel scale',
          '${image.solvedPixelScale!.toStringAsFixed(2)}"/px',
        ),
      if (calibration?.zeroPoint != null)
        (
          'Zero point',
          '${calibration!.zeroPoint!.toStringAsFixed(3)} '
              '(${calibration.matchedStarCount} stars)'
        ),
      ('File', image.filePath),
    ];
  }

  List<(String, String)> _recordRows(FrameForensicsRecord record) => [
        (
          'Captured',
          '${ClockFormat.weekdayMonthDayYear(record.createdAt.toLocal())} · '
              '${ClockFormat.hms(record.createdAt.toLocal())}'
        ),
        ('Frame', '${record.frameIndex} of ${record.totalFrames}'),
        if (record.hfr case final hfr?) ('HFR', '${hfr.toStringAsFixed(2)} px'),
        if (record.eccentricity case final eccentricity?)
          ('Eccentricity', eccentricity.toStringAsFixed(2)),
        if (record.starCount case final stars?) ('Stars detected', '$stars'),
        ('File', record.rejectPath),
      ];

  List<(String, String)> _environmentRows(FrameForensicsRecord record) {
    final env = record.environment;
    String? fixed(double? value, String suffix, {int digits = 2}) =>
        value == null || !value.isFinite
            ? null
            : '${value.toStringAsFixed(digits)}$suffix';
    return [
      for (final (label, value) in [
        ('Sky brightness', fixed(env.skyBrightnessMag, ' mag/arcsec²')),
        ('Cloud cover', fixed(env.cloudCoverPercent, '%', digits: 0)),
        ('Wind', fixed(env.windKph, ' km/h', digits: 0)),
        ('Guide RMS', fixed(env.guideRmsArcsec, '"')),
        // The captured row's own sensor reading is listed with the frame.
        if (_image?.sensorTemp == null)
          ('Sensor temperature', fixed(env.sensorTempC, ' °C')),
      ])
        if (value != null) (label, value),
    ];
  }

  Future<void> _toggleAccepted() async {
    final image = _image!;
    final next = !_isAccepted;
    setState(() => _busy = true);
    try {
      // Through the repository, not the local DAO: in remote mode the write
      // has to reach the host that owns the row.
      final repo = ref.read(imagingRecordsProvider);
      if (next) {
        await repo.acceptImage(image.id);
      } else {
        await repo.rejectImage(image.id, 'Manual quality flag');
      }
      if (!mounted) return;
      // The strip, the stat strip and the charts read this provider.
      ref.invalidate(dbSessionImagesProvider);
      setState(() {
        _isAccepted = next;
        _changed = true;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      context.showErrorSnackBar(
          'Failed to update frame: ${userFacingError(error)}');
    }
  }
}

String _fileNameOf(String path) {
  final cut = path.lastIndexOf(RegExp(r'[/\\]'));
  return cut < 0 ? path : path.substring(cut + 1);
}

/// Why the grader rejected the frame: the cause, the grader's reason and the
/// evidence the classifier found.
class _CauseBlock extends StatelessWidget {
  final FrameForensicsRecord record;
  final SkotiqColors colors;

  const _CauseBlock({required this.record, required this.colors});

  @override
  Widget build(BuildContext context) {
    final causeColor = forensicsCauseColor(record.likelyCause, colors);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(SkotiqTokens.spaceSm),
              decoration: SkotiqDecorations.statusChip(
                causeColor,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusSm),
                bordered: false,
              ),
              child:
                  Icon(LucideIcons.alertOctagon, size: 18, color: causeColor),
            ),
            const SizedBox(width: SkotiqTokens.spaceMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _SectionLabel(label: 'Why did this fail?', colors: colors),
                  const SizedBox(height: 2),
                  Text(
                    record.likelyCause.humanLabel,
                    style: SkotiqTypography.sectionTitle.copyWith(
                      color: causeColor,
                    ),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceXs),
                  Text(
                    record.reason,
                    style: SkotiqTypography.bodySm.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: SkotiqTokens.spaceMd),
        if (record.evidence.isEmpty)
          Text(
            'No structured evidence: the classifier could not reach a verdict.',
            style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
          )
        else
          for (final bullet in record.evidence)
            Padding(
              padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceXs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        color: causeColor,
                        borderRadius:
                            BorderRadius.circular(SkotiqTokens.radiusXs),
                      ),
                    ),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Text(
                      bullet,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String label;
  final SkotiqColors colors;

  const _SectionLabel({required this.label, required this.colors});

  @override
  Widget build(BuildContext context) => Text(
        label,
        style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
      );
}

/// Label/value rows. Each row names itself to assistive tech: a
/// SelectableText alone reads as an unnamed text field.
class _FactRows extends StatelessWidget {
  final List<(String, String)> rows;
  final SkotiqColors colors;

  const _FactRows({required this.rows, required this.colors});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (label, value) in rows)
            Semantics(
              container: true,
              label: '$label: $value',
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(
                        label,
                        style: SkotiqTypography.caption
                            .copyWith(color: colors.textSecondary),
                      ),
                    ),
                    Expanded(
                      child: SelectableText(
                        value,
                        style: SkotiqTypography.labelSm
                            .copyWith(color: colors.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
}

class _NoPreview extends StatelessWidget {
  final SkotiqColors colors;
  final String message;

  const _NoPreview({required this.colors, required this.message});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(SkotiqTokens.spaceLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(SkotiqIcons.imageOff, size: 28, color: colors.textMuted),
              const SizedBox(height: SkotiqTokens.spaceSm),
              Text(
                message,
                textAlign: TextAlign.center,
                style:
                    SkotiqTypography.caption.copyWith(color: colors.textMuted),
              ),
            ],
          ),
        ),
      );
}
