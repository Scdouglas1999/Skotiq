// The chart row before a run (TonightReady.dc.html): the last autofocus
// curve, the guider's idle card and the cooling ramp.
part of 'session_charts_row.dart';

// ---------------------------------------------------------------------------
// Inputs for the before-the-run cards
// ---------------------------------------------------------------------------

/// The last finished autofocus run of this app session.
@immutable
class NightAutofocusCurveVm {
  const NightAutofocusCurveVm({
    required this.points,
    this.bestPosition,
    this.bestHfr,
    this.temperature,
  });

  /// (focuser position, HFR) in acquisition order.
  final List<(int, double)> points;
  final int? bestPosition;
  final double? bestHfr;
  final double? temperature;

  @override
  bool operator ==(Object other) =>
      other is NightAutofocusCurveVm &&
      listEquals(other.points, points) &&
      other.bestPosition == bestPosition &&
      other.bestHfr == bestHfr &&
      other.temperature == temperature;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(points), bestPosition, bestHfr, temperature);
}

/// Keeps the curve of the last finished autofocus. The overlay clears its
/// result a few seconds after a run, so this holds it for the app session.
/// Nothing persists autofocus curves, so it starts empty after a restart.
final nightLastAutofocusProvider = Provider<NightAutofocusCurveVm?>(
  (ref) => ref.watch(_lastAutofocusRecorder),
);

final _lastAutofocusRecorder =
    NotifierProvider<_LastAutofocus, NightAutofocusCurveVm?>(
  _LastAutofocus.new,
);

class _LastAutofocus extends Notifier<NightAutofocusCurveVm?> {
  @override
  NightAutofocusCurveVm? build() {
    ref.listen<AutofocusOverlayState>(
      autofocusOverlayProvider,
      (_, next) => _take(next),
    );
    return _curveOf(ref.read(autofocusOverlayProvider));
  }

  void _take(AutofocusOverlayState af) {
    final curve = _curveOf(af);
    if (curve != null) state = curve;
  }

  static NightAutofocusCurveVm? _curveOf(AutofocusOverlayState af) {
    final result = af.result;
    if (af.isRunning || result == null || af.vcurvePoints.isEmpty) {
      return null;
    }
    return NightAutofocusCurveVm(
      points: <(int, double)>[
        for (final point in af.vcurvePoints)
          if (!point.isRejected) (point.position, point.hfr),
      ],
      bestPosition: result.bestPosition,
      bestHfr: result.bestHfr,
      temperature: result.temperature,
    );
  }
}

/// The autofocus running now, whoever started it: its accepted points so
/// far and where it stands. Null when none runs.
@immutable
class NightLiveAutofocusVm {
  const NightLiveAutofocusVm({
    required this.points,
    this.point,
    this.totalPoints,
  });

  /// (focuser position, HFR) in acquisition order.
  final List<(int, double)> points;

  /// "point 4 of 9"; null until the run reports one.
  final int? point;
  final int? totalPoints;

  @override
  bool operator ==(Object other) =>
      other is NightLiveAutofocusVm &&
      listEquals(other.points, points) &&
      other.point == point &&
      other.totalPoints == totalPoints;

  @override
  int get hashCode => Object.hash(Object.hashAll(points), point, totalPoints);
}

final nightLiveAutofocusProvider = Provider<NightLiveAutofocusVm?>((ref) {
  final af = ref.watch(autofocusOverlayProvider);
  if (!af.isRunning) return null;
  return NightLiveAutofocusVm(
    points: <(int, double)>[
      for (final point in af.vcurvePoints)
        if (!point.isRejected) (point.position, point.hfr),
    ],
    point: af.currentPoint > 0 ? af.currentPoint : null,
    totalPoints: af.totalPoints > 0 ? af.totalPoints : null,
  );
});

/// The guider before a run.
@immutable
class NightGuiderIdleVm {
  const NightGuiderIdleVm({
    required this.connected,
    required this.canCommand,
    this.state,
    this.guider = const ProfileGuider(kind: ProfileGuiderKind.phd2),
  });

  final bool connected;
  final bool canCommand;

  /// The profile's guider, which decides what the card offers while nothing
  /// is connected.
  final ProfileGuider guider;

  /// PHD2's own state; null when not connected.
  final Phd2State? state;

  @override
  bool operator ==(Object other) =>
      other is NightGuiderIdleVm &&
      other.connected == connected &&
      other.canCommand == canCommand &&
      other.state == state &&
      other.guider == guider;

  @override
  int get hashCode => Object.hash(connected, canCommand, state, guider);
}

/// The guider is guiding, so before a run its steps draw the guide chart in
/// place of the idle card: guiding started by hand or in PHD2 needs watching
/// as much as a run's.
bool nightGuiderIsGuiding(NightGuiderIdleVm guider) =>
    guider.connected &&
    switch (guider.state) {
      Phd2State.guiding || Phd2State.settling || Phd2State.lostLock => true,
      _ => false,
    };

final nightGuiderIdleProvider = Provider<NightGuiderIdleVm>((ref) {
  final connected = ref.watch(
    guiderStateProvider.select(
      (g) => g.connectionState == DeviceConnectionState.connected,
    ),
  );
  return NightGuiderIdleVm(
    connected: connected,
    canCommand: ref.watch(backendCanCommandProvider),
    state: connected ? ref.watch(phd2StateProvider) : null,
    guider: ref.watch(profileGuiderProvider),
  );
});

// ---------------------------------------------------------------------------
// Before the run
// ---------------------------------------------------------------------------

class _FocusCard extends ConsumerWidget {
  const _FocusCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final title = l10n.text('nightCtrChartFocus');
    final live = ref.watch(nightLiveAutofocusProvider);
    if (live != null) return _liveCell(context, live, title);
    final curve = ref.watch(nightLastAutofocusProvider);
    if (curve == null) {
      return _Cell(
        title: title,
        body: _ChartBody(
          semanticLabel:
              l10n.text('nightCtrSemNoData', params: {'title': title}),
          lines: const <SeriesChartLine>[],
          empty: l10n.text('nightCtrFocusNone'),
        ),
      );
    }
    final best = curve.bestPosition;
    final bestHfr = curve.bestHfr;
    final temp = curve.temperature;
    final caption = <String>[
      if (best != null)
        l10n.text(
          'nightCtrFocusBest',
          params: <String, String>{'position': nightGrouped(best)},
        ),
      if (bestHfr != null)
        l10n.text(
          'nightCtrHfrValue',
          params: <String, String>{'hfr': bestHfr.toStringAsFixed(2)},
        ),
      if (temp != null) nightCelsius(temp),
    ].join(' · ');
    return _Cell(
      title: title,
      note: l10n.text('nightCtrFocusThisSession'),
      body: Semantics(
        label: l10n.text(
          'nightCtrSemFocus',
          params: <String, String>{
            'count': '${curve.points.length}',
            'details': caption,
          },
        ),
        excludeSemantics: true,
        child: _FocusCurve(
          points: curve.points,
          best: best,
          color: colors.primary,
        ),
      ),
      legend: Text(caption),
    );
  }

  /// The run in progress, drawn point by point: the Focus tab and the frame
  /// say the same thing at the same time.
  Widget _liveCell(
    BuildContext context,
    NightLiveAutofocusVm live,
    String title,
  ) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final point = live.point;
    final total = live.totalPoints;
    final note = point != null && total != null
        ? l10n.text(
            'nightPanelAfRunningPoint',
            params: <String, String>{'n': '$point', 'total': '$total'},
          )
        : l10n.text('nightPanelAfRunning');
    if (live.points.isEmpty) {
      return _Cell(
        title: title,
        note: note,
        noteColor: colors.warning,
        body: _ChartBody(
          semanticLabel: '$title, $note',
          lines: const <SeriesChartLine>[],
          empty: l10n.text('nightPanelAfWaiting'),
        ),
      );
    }
    final latest = live.points.last;
    final caption = l10n.text(
      'nightCtrFocusLatest',
      params: <String, String>{
        'position': nightGrouped(latest.$1),
        'hfr': latest.$2.toStringAsFixed(2),
      },
    );
    return _Cell(
      title: title,
      note: note,
      noteColor: colors.warning,
      body: Semantics(
        label: l10n.text(
          'nightCtrSemFocusLive',
          params: <String, String>{
            'count': '${live.points.length}',
            'details': caption,
          },
        ),
        excludeSemantics: true,
        child: _FocusCurve(
          points: live.points,
          best: null,
          color: colors.warning,
        ),
      ),
      legend: Text(caption),
    );
  }
}

/// A focus curve in a Tonight cell: the samples in focuser order with the
/// one nearest the fitted best (or the lowest, with no fit) ringed.
class _FocusCurve extends StatelessWidget {
  const _FocusCurve({
    required this.points,
    required this.best,
    required this.color,
  });

  /// (focuser position, HFR) in acquisition order.
  final List<(int, double)> points;
  final int? best;
  final Color color;

  @override
  Widget build(BuildContext context) {
    var mark = points.first;
    for (final sample in points) {
      final better = best == null
          ? sample.$2 < mark.$2
          : (sample.$1 - best!).abs() < (mark.$1 - best!).abs();
      if (better) mark = sample;
    }
    return VCurveChart(
      density: VCurveChartDensity.compact,
      axisTitles: false,
      series: <VCurveSeries>[
        VCurveSeries(
          points: <VCurveSample>[
            for (final (position, hfr) in points)
              VCurveSample(position: position, hfr: hfr),
          ],
          color: color,
          vertexPosition: mark.$1,
        ),
      ],
    );
  }
}

class _GuiderIdleCard extends ConsumerWidget {
  const _GuiderIdleCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final guider = ref.watch(nightGuiderIdleProvider);
    final state = guider.state;
    final (String status, Color statusColor) = !guider.connected
        ? (l10n.text('nightCtrGuideNotConnected'), colors.textMuted)
        : (
            l10n.text(guiderStateLabel(
              state ?? Phd2State.unknown,
              cameraLost: ref.watch(guiderLoopingCameraLostProvider),
            ).$1),
            switch (state) {
              Phd2State.guiding || Phd2State.looping => colors.success,
              Phd2State.calibrating ||
              Phd2State.settling ||
              Phd2State.selected =>
                colors.textSecondary,
              Phd2State.paused ||
              Phd2State.lostLock ||
              Phd2State.stopped =>
                colors.warning,
              Phd2State.unknown || null => colors.textMuted,
            },
          );
    final idle = guider.connected &&
        (state == Phd2State.stopped || state == Phd2State.selected);
    // Connected, the note says the state; the card adds no second line.
    final body = guider.connected
        ? null
        : switch (guider.guider.kind) {
            ProfileGuiderKind.phd2 => l10n.text('nightCtrGuideOpenBody'),
            ProfileGuiderKind.device => l10n.text('nightCtrGuideConnectBody'),
            ProfileGuiderKind.none => l10n.text('nightCtrGuideNoneBody'),
          };

    final String? loopReason = !guider.canCommand
        ? l10n.text('nightActWhyNoHost')
        : !guider.connected
            ? l10n.text('nightActWhyNoGuider')
            : !idle
                ? l10n.text('nightCtrGuideAlreadyRunning')
                : null;
    final String? openReason =
        guider.canCommand ? null : l10n.text('nightActWhyNoHost');

    return _Cell(
      title: l10n.text('nightCtrChartGuide'),
      note: status,
      noteColor: statusColor,
      body: LayoutBuilder(
        builder: (context, constraints) {
          // In a short row at large text the sentence would show as a
          // clipped sliver above the button; the status note already says
          // it, so it steps aside.
          final scaler = MediaQuery.textScalerOf(context);
          final line = scaler.scale(16);
          final button = math.max(
            SkotiqTouchTarget.minExtent(context, desktopExtent: 28),
            line + 8,
          );
          final roomForBody = constraints.maxHeight >= line + button + 2;
          return _guiderCardBody(
            context,
            body: roomForBody ? body : null,
            guider: guider,
            loopReason: loopReason,
            openReason: openReason,
            ref: ref,
            l10n: l10n,
          );
        },
      ),
    );
  }

  Widget _guiderCardBody(
    BuildContext context, {
    required String? body,
    required NightGuiderIdleVm guider,
    required String? loopReason,
    required String? openReason,
    required WidgetRef ref,
    required SkotiqLocalizations l10n,
  }) {
    final colors = context.skotiqColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (body != null)
          Flexible(
            child: Text(
              body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: SkotiqTypography.captionSm.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
        const Spacer(),
        SingleChildScrollView(
          primary: false,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              if (guider.connected)
                _CardButton(
                  label: l10n.text('nightCtrGuideStartLooping'),
                  disabledReason: loopReason,
                  onPressed: () => _loop(ref, l10n),
                )
              else if (guider.guider.kind == ProfileGuiderKind.phd2)
                _CardButton(
                  label: l10n.text('nightCtrGuideOpen'),
                  disabledReason: openReason,
                  onPressed: () => _open(ref, l10n),
                )
              else if (guider.guider.kind == ProfileGuiderKind.device)
                _CardButton(
                  label: l10n.text('nightCtrGuideConnect'),
                  disabledReason: openReason,
                  onPressed: () => _connectDevice(ref, l10n, guider.guider),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void _loop(WidgetRef ref, SkotiqLocalizations l10n) {
    final notifications = ref.read(uiNotificationProvider.notifier);
    unawaited(
      ref.read(phd2ControllerProvider).loop().catchError((Object error) {
        notifications.showError(
          l10n.text('nightCtrGuideLoopFailed',
              params: {'detail': userFacingError(error)}),
        );
      }),
    );
  }

  /// Connects the profile's guider (and its guide camera) as a device.
  void _connectDevice(
    WidgetRef ref,
    SkotiqLocalizations l10n,
    ProfileGuider guider,
  ) {
    final notifications = ref.read(uiNotificationProvider.notifier);
    final guiderId = guider.guiderId;
    if (guiderId == null) return;
    unawaited(
      ref
          .read(deviceServiceProvider)
          .connectDeviceGuider(guiderId, guideCameraId: guider.guideCameraId)
          .catchError((Object error) {
        notifications.showError(
          l10n.text('nightCtrGuideConnectFailed',
              params: {'detail': userFacingError(error)}),
        );
      }),
    );
  }

  /// Connects PHD2 the way the Guide tab does, which starts PHD2 on this
  /// machine first when its socket is closed (the PHD2 launcher).
  void _open(WidgetRef ref, SkotiqLocalizations l10n) {
    final notifications = ref.read(uiNotificationProvider.notifier);
    unawaited(
      ref
          .read(phd2ControllerProvider)
          .connectFromSettings()
          .catchError((Object error) {
        notifications.showError(
          l10n.text('nightCtrGuideOpenFailed',
              params: {'detail': userFacingError(error)}),
        );
      }),
    );
  }
}

class _CardButton extends StatelessWidget {
  const _CardButton({
    required this.label,
    required this.onPressed,
    this.disabledReason,
  });

  final String label;
  final VoidCallback onPressed;
  final String? disabledReason;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final enabled = disabledReason == null;
    final button = Semantics(
      button: true,
      enabled: enabled,
      label: label,
      hint: disabledReason,
      excludeSemantics: true,
      onTap: enabled ? onPressed : null,
      child: Material(
        color: enabled
            ? colors.surfaceHover
            : colors.surfaceHover.withValues(alpha: SkotiqTokens.opacityMuted),
        borderRadius: SkotiqTokens.borderRadiusLg,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: SkotiqTokens.borderRadiusLg,
          child: ConstrainedBox(
            // The touch-target floor on phones; 28 px with a pointer.
            constraints: BoxConstraints(
              minHeight:
                  SkotiqTouchTarget.minExtent(context, desktopExtent: 28),
              minWidth: SkotiqTouchTarget.minExtent(context),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: SkotiqTypography.labelSm.copyWith(
                    color: enabled ? colors.textPrimary : colors.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final reason = disabledReason;
    if (reason == null) return button;
    return Tooltip(message: reason, excludeFromSemantics: true, child: button);
  }
}

class _CoolingCard extends ConsumerWidget {
  const _CoolingCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final vm = ref.watch(nightCoolerHistoryProvider);
    final title = l10n.text('nightCtrChartCooling');
    final sensor = _values(_lineOf(vm, NightSeriesId.sensorTemp));
    final from = vm.from;
    final semantic = sensor.isEmpty
        ? l10n.text('nightCtrSemNoData', params: {'title': title})
        : l10n.text(
            'nightCtrSemRange',
            params: <String, String>{
              'name': l10n.text('nightCtrSemSensor'),
              'from': nightCelsius(sensor.first),
              'to': nightCelsius(sensor.last),
            },
          );
    return _Cell(
      title: title,
      note: from == null
          ? null
          : l10n.text(
              'nightCtrSince',
              params: <String, String>{'time': ClockFormat.hm(from)},
            ),
      body: _ChartBody(
        leftUnit: ' °C',
        semanticLabel: semantic,
        empty: sensor.isEmpty ? l10n.text('nightCtrCoolingNone') : null,
        lines: <SeriesChartLine>[for (final line in vm.lines) _line(line)],
        from: vm.from,
        to: vm.to,
      ),
      legend: sensor.isEmpty ? null : _legend(context, vm),
    );
  }
}
