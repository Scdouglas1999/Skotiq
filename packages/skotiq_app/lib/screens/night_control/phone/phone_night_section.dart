// "The night" on the phone's board: the night as a band from sunset to
// sunrise with dark marked and the plan's targets drawn on it, the sun and
// moon times under it, and the sky now.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../data/session/conditions_provider.dart';
import '../data/tonight_night.dart';
import '../night_control_contracts.dart';
import '../data/plan/night_timeline_provider.dart';
import '../night_format.dart';
import 'phone_widgets.dart';

class PhoneNightSection extends ConsumerWidget {
  const PhoneNightSection({super.key, required this.onOpenConditions});

  /// Opens the panel at the conditions: the sky line's tap.
  final VoidCallback onOpenConditions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final timeline = ref.watch(nightTimelineProvider);
    if (timeline == null) {
      // No site: the band waits for one.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Opacity(
            opacity: 0.5,
            child: _Band(
              sunset: null,
              sunrise: null,
              dark: null,
              dawn: null,
              now: null,
              windows: <TimelineWindowVm>[],
              emptyText: null,
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Text(
            l10n.text('phoneNightNoSite'),
            style: SkotiqTypography.bodySm.copyWith(color: colors.textMuted),
          ),
        ],
      );
    }
    final night = ref.watch(tonightNightProvider);
    final now = timeline.now;
    final dark = timeline.astroDark;
    final dawn = timeline.astroDawn;
    final String? note;
    if (dark != null && now.isBefore(dark)) {
      note = l10n.text(
        'nightCtlDarkIn',
        params: {'duration': nightSpan(l10n, dark.difference(now))},
      );
    } else if (dawn != null && now.isBefore(dawn)) {
      note = l10n.text(
        'phoneNightDawnIn',
        params: {'duration': nightSpan(l10n, dawn.difference(now))},
      );
    } else {
      note = null;
    }

    final times = <(String, String)>[
      (l10n.text('phoneNightSunset'), ClockFormat.hm(timeline.sunset)),
      (
        l10n.text('phoneNightDark'),
        dark == null ? kReadoutUnknown : ClockFormat.hm(dark),
      ),
      (
        l10n.text('phoneNightDawn'),
        dawn == null ? kReadoutUnknown : ClockFormat.hm(dawn),
      ),
      (l10n.text('phoneNightMoon'), _moon(l10n, night)),
    ];

    return PhoneSection(
      title: l10n.text('phoneNightTitle'),
      trailing: note == null ? null : PhoneNote(note),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Semantics(
            label: _semantics(l10n, timeline),
            excludeSemantics: true,
            child: _Band(
              sunset: timeline.sunset,
              sunrise: timeline.sunrise,
              dark: dark,
              dawn: dawn,
              now: now,
              windows: timeline.windows,
              emptyText: l10n.text('phoneNightNothingPlanned'),
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final (label, value) in times)
                Expanded(
                  child: Semantics(
                    label: '$label $value',
                    excludeSemantics: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          label,
                          style: SkotiqTypography.caption.copyWith(
                            color: colors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          value,
                          style: SkotiqTypography.monoSm.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          _SkyLine(onTap: onOpenConditions),
        ],
      ),
    );
  }

  /// "6% · sets 22:10", "41% · rises 01:12", "6%".
  static String _moon(SkotiqLocalizations l10n, TonightNight? night) {
    final percent = night?.moonIlluminationPercent;
    if (night == null || percent == null) return kReadoutUnknown;
    final lit = '${percent.round()}%';
    final set = night.moonSet;
    final rise = night.moonRise;
    if (set != null && (rise == null || set.isBefore(rise))) {
      return '$lit · ${l10n.text('phoneNightMoonSets', params: {
            'time': ClockFormat.hm(set)
          })}';
    }
    if (rise != null) {
      return '$lit · ${l10n.text('phoneNightMoonRises', params: {
            'time': ClockFormat.hm(rise)
          })}';
    }
    return lit;
  }

  static String _semantics(SkotiqLocalizations l10n, NightTimelineVm t) {
    final parts = <String>[
      l10n.text('phoneNightSemBand', params: {
        'sunset': ClockFormat.hm(t.sunset),
        'sunrise': ClockFormat.hm(t.sunrise),
      }),
      for (final w in t.windows)
        l10n.text('phoneNightSemWindow', params: {
          'name': w.name,
          'start': nightHmMaybeEstimated(w.start, estimated: w.estimated),
        }),
    ];
    return parts.join('; ');
  }
}

/// The band: twilight at both ends, dark between, each plan target as an
/// outlined block with its name, and a now marker.
class _Band extends StatelessWidget {
  const _Band({
    required this.sunset,
    required this.sunrise,
    required this.dark,
    required this.dawn,
    required this.now,
    required this.windows,
    required this.emptyText,
  });

  final DateTime? sunset;
  final DateTime? sunrise;
  final DateTime? dark;
  final DateTime? dawn;
  final DateTime? now;
  final List<TimelineWindowVm> windows;
  final String? emptyText;

  static const double height = 36;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final sunset = this.sunset;
    final sunrise = this.sunrise;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        double x(DateTime t) {
          if (sunset == null || sunrise == null) return 0;
          final span = sunrise.difference(sunset).inSeconds;
          if (span <= 0) return 0;
          return (t.difference(sunset).inSeconds / span).clamp(0.0, 1.0) *
              width;
        }

        final darkX = dark == null ? width * 0.12 : x(dark!);
        final dawnX = dawn == null ? width * 0.9 : x(dawn!);
        final nowX = now == null ? null : x(now!);
        final showNow = nowX != null && nowX > 0 && nowX < width;
        final labelStyle = SkotiqTypography.monoXs.copyWith(
          color: colors.textMuted,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              height: height,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        SkotiqTokens.radiusLg,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          SizedBox(
                            width: darkX,
                            child: ColoredBox(color: colors.bandDusk),
                          ),
                          SizedBox(
                            width: (dawnX - darkX).clamp(0.0, width),
                            child: ColoredBox(color: colors.bandDark),
                          ),
                          Expanded(child: ColoredBox(color: colors.bandDawn)),
                        ],
                      ),
                    ),
                  ),
                  // The label takes the wider side of the now marker, so the
                  // marker never runs through it.
                  if (windows.isEmpty && emptyText != null)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: showNow && nowX < width / 2 ? nowX + 8 : 0,
                      right:
                          showNow && nowX >= width / 2 ? width - nowX + 8 : 0,
                      child: Center(
                        child: Text(
                          emptyText!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SkotiqTypography.caption.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  for (final w in windows)
                    _window(context, x(w.start), x(w.end), w.name),
                  if (showNow)
                    Positioned(
                      left: nowX - 1,
                      top: -4,
                      bottom: -4,
                      child: Container(width: 2, color: colors.textPrimary),
                    ),
                ],
              ),
            ),
            if (sunset != null && sunrise != null) ...<Widget>[
              const SizedBox(height: SkotiqTokens.spaceXs),
              SizedBox(
                height: 16,
                child: Stack(
                  children: <Widget>[
                    if (showNow)
                      Positioned(
                        left: (nowX - 20).clamp(0.0, width - 40),
                        child: Text(
                          ClockFormat.hm(now!),
                          style: labelStyle.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    if (dark != null && (!showNow || (nowX - darkX).abs() > 48))
                      Positioned(
                        left: (darkX - 20).clamp(0.0, width - 40),
                        child: Text(ClockFormat.hm(dark!), style: labelStyle),
                      ),
                    if (dawn != null && (!showNow || (nowX - dawnX).abs() > 48))
                      Positioned(
                        left: (dawnX - 20).clamp(0.0, width - 40),
                        child: Text(ClockFormat.hm(dawn!), style: labelStyle),
                      ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _window(BuildContext context, double left, double right, String name) {
    final colors = context.skotiqColors;
    final w = (right - left - 2).clamp(0.0, double.infinity);
    return Positioned(
      left: left + 1,
      top: 5,
      bottom: 5,
      width: w,
      child: Container(
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: 0.14),
          border: Border.all(color: colors.primary),
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusSm),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        alignment: Alignment.centerLeft,
        child: w < 28
            ? null
            : Text(
                name,
                style: SkotiqTypography.captionSm.copyWith(
                  color: colors.accent,
                ),
                maxLines: 1,
                overflow: TextOverflow.clip,
                softWrap: false,
              ),
      ),
    );
  }
}

/// The sky now, when something reports it: cloud from the weather source,
/// then the conditions device's readings. Tapping it opens the conditions.
class _SkyLine extends ConsumerWidget {
  static const Set<String> _cloudKeys = <String>{
    'nightSessionClouds',
    'nightSessionCloudsNow',
  };

  const _SkyLine({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final sky = ref.watch(nightSkyNowProvider);
    final conditions = ref.watch(nightConditionsProvider);
    // Cloud leads the line, so the readings after it leave it out.
    final readings = <String>[
      for (final metric in conditions.metrics)
        if (!_cloudKeys.contains(metric.label.key))
          if (metric.value case final value?) value,
    ].take(3).toList();
    if (sky == null && readings.isEmpty) return const SizedBox.shrink();
    final cloud = sky == null
        ? l10n.text('phoneNightConditions')
        : l10n.text(
            'phoneNightCloud',
            params: {'percent': '${sky.percent.round()}'},
          );
    final safe = conditions.safe;
    return Padding(
      padding: const EdgeInsets.only(top: SkotiqTokens.spaceMd),
      child: PhoneCard(
        padding: const EdgeInsets.symmetric(
          horizontal: SkotiqTokens.spaceMd,
          vertical: SkotiqTokens.spaceSm,
        ),
        onTap: onTap,
        semanticLabel: <String>[cloud, ...readings].join(', '),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight:
                SkotiqTouchTarget.minExtent(context) - 2 * SkotiqTokens.spaceSm,
          ),
          child: Row(
            children: <Widget>[
              Icon(
                sky == null || sky.percent < 30
                    ? LucideIcons.sun
                    : LucideIcons.cloud,
                size: 16,
                color: safe == false
                    ? colors.warning
                    : sky != null && sky.percent < 30
                        ? colors.success
                        : colors.textSecondary,
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Text(
                cloud,
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: Text(
                  readings.join(' · '),
                  style: SkotiqTypography.monoXs.copyWith(
                    color: colors.textSecondary,
                  ),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
