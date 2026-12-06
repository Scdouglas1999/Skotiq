// ignore_for_file: invalid_use_of_protected_member
// Body-state, verdict, simulation and footer builders for the pre-flight
// dialog. The dialog's chrome — title, scroll body, footer rail — belongs to
// `SkotiqDialog` (05 §13), so there is no header builder here.
part of '../preflight_validation_dialog.dart';

/// Diameter of the busy spinner. Matches [EmptyState.iconSize] so a state that
/// is waiting and a state that is empty put their glyph on the same optical
/// line.
const double _busyGlyphSize = EmptyState.iconSize;

/// Vertical padding the dialog body adds for itself.
///
/// `SkotiqDialog` pads the body horizontally only: the header and the
/// footer own the vertical rhythm at the ends, and a body that also padded
/// vertically would double it.
const EdgeInsets _bodyPadding = EdgeInsets.symmetric(
  vertical: SkotiqTokens.spaceXl,
);

/// [issues] with errors first, then warnings, then notes, otherwise in the
/// order the checks reported them.
List<ValidationIssue> _bySeverity(Iterable<ValidationIssue> issues) {
  final sorted = issues.toList();
  mergeSort<ValidationIssue>(
    sorted,
    compare: (a, b) => a.severity.index.compareTo(b.severity.index),
  );
  return sorted;
}

extension _PreFlightSectionBuilders on _PreFlightValidationDialogState {
  Widget _buildLoadingState(SkotiqColors colors) => _buildBusyState(
        colors,
        title: 'Running validation checks…',
      );

  Widget _buildPreparingState(SkotiqColors colors) => _unparking
      ? _buildBusyState(
          colors,
          title: 'Unparking the mount…',
          body: 'The run starts once the mount is off its park.',
        )
      : _buildBusyState(
          colors,
          title: 'Preparing to start…',
          body: 'Checking for unfinished integration to carry over.',
        );

  Widget _buildBusyState(
    SkotiqColors colors, {
    required String title,
    String? body,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.space4xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: _busyGlyphSize,
            height: _busyGlyphSize,
            child: const SkotiqMark(
                motion: SkotiqMarkMotion.loading, size: _busyGlyphSize),
          ),
          const SizedBox(height: EmptyState.iconTitleGap),
          Text(
            title,
            style: SkotiqTypography.sectionTitle
                .copyWith(color: colors.textPrimary),
            textAlign: TextAlign.center,
          ),
          if (body != null) ...[
            const SizedBox(height: EmptyState.titleBodyGap),
            Text(
              body,
              style:
                  SkotiqTypography.bodySm.copyWith(color: colors.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  /// No sequence, or a validator that threw. One [EmptyState] either way —
  /// the raw error becomes the body sentence and stays selectable through the
  /// surrounding [SelectionArea].
  Widget _buildErrorState(SkotiqColors colors) {
    final error = _validationError;
    return SelectionArea(
      child: EmptyState(
        icon: LucideIcons.alertCircle,
        title: error == null
            ? 'No sequence to validate'
            : 'Could not validate sequence',
        body: error?.toString(),
        action: error == null
            ? null
            : SkotiqButton(
                label: 'Retry validation',
                icon: SkotiqIcons.refresh,
                variant: ButtonVariant.secondary,
                size: ButtonSize.small,
                onPressed: _retryValidation,
              ),
      ),
    );
  }

  Widget _buildResults(SkotiqColors colors) {
    final result = _result!;
    final hasSimulationIssues = _simulation?.issues.isNotEmpty ?? false;

    // The Dark Library, Equipment Health and Optical Train issues get their
    // own sections; everything else (structure, equipment, settings, ...) is
    // "General". Within a section and across sections, what blocks the run
    // comes first and the notes come last.
    List<ValidationIssue> inCategory(bool Function(ValidationCategory) test) =>
        _bySeverity(result.issues.where((i) => test(i.category)));
    const ownSections = {
      ValidationCategory.darkLibrary,
      ValidationCategory.equipmentHealth,
      ValidationCategory.opticalTrain,
    };
    // "Lum" on an "L" wheel is the same filter spelled differently: one
    // button renames every such step instead of one edit per step.
    final sequence = ref.read(currentSequenceProvider);
    final filterRenames = sequence != null &&
            result.issues.any((i) => i.code == kFilterNameMismatchCode)
        ? filterRenamesFor(sequence, ref.read(effectiveFiltersProvider))
        : const <String, String>{};
    final sections = <_PreflightSection>[
      _PreflightSection(
        colors: colors,
        icon: SkotiqIcons.checklist,
        title: 'General',
        issues: inCategory((c) => !ownSections.contains(c)),
        showCategory: true,
        trailing: filterRenames.isEmpty
            ? null
            : SkotiqButton(
                label: 'Match filter names (${[
                  for (final MapEntry(:key, :value) in filterRenames.entries)
                    '$key → $value',
                ].join(', ')})',
                icon: SkotiqIcons.refresh,
                variant: ButtonVariant.secondary,
                size: ButtonSize.small,
                onPressed: () => _matchFilterNames(filterRenames),
              ),
      ),
      _PreflightSection(
        colors: colors,
        icon: SkotiqIcons.moon,
        title: 'Dark library',
        issues: inCategory((c) => c == ValidationCategory.darkLibrary),
        trailing: SkotiqButton(
          label: 'Capture missing darks',
          icon: SkotiqIcons.cameraOff,
          variant: ButtonVariant.secondary,
          size: ButtonSize.small,
          onPressed: _openCalibrationCenter,
        ),
      ),
      _PreflightSection(
        colors: colors,
        icon: SkotiqIcons.activity,
        title: 'Equipment health',
        issues: inCategory((c) => c == ValidationCategory.equipmentHealth),
      ),
      _PreflightSection(
        colors: colors,
        icon: SkotiqIcons.crosshair,
        title: 'Optical train',
        issues: inCategory((c) => c == ValidationCategory.opticalTrain),
      ),
    ].where((section) => section.issues.isNotEmpty).toList();
    mergeSort<_PreflightSection>(
      sections,
      compare: (a, b) => a.issues.first.severity.index
          .compareTo(b.issues.first.severity.index),
    );

    return Padding(
      padding: _bodyPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Informational only; not a pre-flight blocker.
          if (_previousRunDiff != null && !_previousRunDiff!.isEmpty) ...[
            _buildPreviousRunDiffBanner(colors, _previousRunDiff!),
            const SizedBox(height: SkotiqTokens.spaceMd),
          ],
          if (_previousRunDiffError case final error?) ...[
            CouldNotReadNote(
              what: 'the last completed run',
              error: error,
              consequence: 'Changes since it are not shown.',
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
          ],

          if (_startError case final error?) ...[
            SkotiqBanner(
              title: 'The run did not start',
              message: error,
              tone: BannerTone.error,
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
          ],
          _buildVerdictBanner(colors, result, _simulation),
          if (_startUnparks(
            ref.watch(mountStateProvider),
            ref.watch(currentSequenceProvider),
          )) ...[
            const SizedBox(height: SkotiqTokens.spaceMd),
            SkotiqBanner(
              title: 'The mount is parked',
              message: widget.onStartSequence == null
                  ? 'Starting the run unparks it before the run begins.'
                  : 'Start unparks it before the run begins. Cancel to '
                      'keep it parked.',
              tone: BannerTone.warning,
            ),
          ],
          const SizedBox(height: SkotiqTokens.space2xl),
          _buildSimulationSection(colors),
          const SizedBox(height: SkotiqTokens.space2xl),

          // Without a simulation the timing checks did not run, so the
          // empty state says only what was checked.
          if (result.issues.isEmpty && !hasSimulationIssues)
            EmptyState.compact(
              icon:
                  _simulation == null ? SkotiqIcons.info : SkotiqIcons.success,
              title: 'No issues found',
              body: _simulation == null
                  ? 'The rule checks found nothing, but the run was not '
                      'simulated, so its timing was not checked.'
                  : 'The sequence is ready to run.',
            )
          else ...[
            ...sections,
          ],
        ],
      ),
    );
  }

  /// The run simulation: a [SectionTitle] over a `well` of [Readout]s, the
  /// segment bar and up to three issue lines.
  ///
  /// The four figures are measurements, so they are readouts and not tiles
  /// (05 §3). The end time is a fact about the run and rides on the section
  /// title; with no simulation it is [kReadoutUnknown], never `--:--`.
  Widget _buildSimulationSection(SkotiqColors colors) {
    final simulation = _simulation;
    final unavailableReason = _simulationUnavailableReason;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          icon: LucideIcons.ganttChart,
          title: 'Simulation',
          trailing: Text(
            'Ends ${simulation == null ? kReadoutUnknown : ClockFormat.hm(simulation.end)}',
            style: SkotiqTypography.readoutXs.copyWith(color: colors.textMuted),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
          decoration: SkotiqDecorations.well(colors),
          child: simulation == null
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      SkotiqIcons.info,
                      size: SkotiqTokens.iconGlyphRow,
                      color: colors.info,
                    ),
                    const SizedBox(width: ListRow.gap),
                    Expanded(
                      child: Text(
                        unavailableReason ?? 'Simulation unavailable.',
                        style: SkotiqTypography.bodySm
                            .copyWith(color: colors.textSecondary),
                      ),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ReadoutRow(
                      gap: SkotiqTokens.space2xl,
                      children: [
                        Readout(
                          value: DurationFormat.of(
                            simulation.duration,
                            style: DurationStyle.coarse,
                          ),
                          label: 'Duration',
                          size: ReadoutSize.sm,
                        ),
                        Readout(
                          value: '${simulation.segments.length}',
                          label: 'Segments',
                          size: ReadoutSize.sm,
                        ),
                        Readout(
                          value: '${simulation.targetWindows.length}',
                          label: 'Targets',
                          size: ReadoutSize.sm,
                        ),
                        Readout(
                          value: '${simulation.issues.length}',
                          label: 'Issues',
                          size: ReadoutSize.sm,
                          // Green only when the simulation actually walked
                          // something. An empty sequence simulates to 0
                          // segments and therefore 0 issues, which would paint
                          // a reassuring green "0" inside a dialog headed
                          // "Cannot start": the simulation did not clear the
                          // run, it did not evaluate it.
                          valueColor: simulation.hasBlockingIssues
                              ? colors.error
                              : simulation.issues.isNotEmpty
                                  ? colors.warning
                                  : simulation.segments.isEmpty
                                      ? colors.textMuted
                                      : colors.success,
                        ),
                      ],
                    ),
                    if (simulation.segments.isNotEmpty) ...[
                      const SizedBox(height: SkotiqTokens.spaceMd),
                      _SimulationTimeline(
                          colors: colors, simulation: simulation),
                    ],
                    if (simulation.issues.isNotEmpty) ...[
                      const SizedBox(height: SkotiqTokens.spaceMd),
                      for (final issue in simulation.issues.take(3))
                        _SimulationIssueRow(colors: colors, issue: issue),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  /// Deep-link to the Darkroom's calibration library. We deliberately do not
  /// build the capture sequence here; opening the existing tool keeps the
  /// responsibility with the calibration library.
  void _openCalibrationCenter() {
    // Capture the router before closing so the dialog's context isn't defunct
    // by the time we navigate.
    final router = GoRouter.maybeOf(context);
    Navigator.of(context).pop();
    router?.go(darkroomTabLocation(DarkroomTab.calibration));
  }

  /// ONE banner carries the verdict (05 §11). The counts ride on it as chips,
  /// not as stat tiles: they are labels on a sentence, not measurements the
  /// operator reads off an instrument.
  Widget _buildVerdictBanner(
    SkotiqColors colors,
    ValidationResult result,
    PreSessionSimulationResult? simulation,
  ) {
    final simulationErrorCount = simulation?.issues
            .where(
                (issue) => issue.severity == PreSessionSimulationSeverity.error)
            .length ??
        0;
    final simulationWarningCount = simulation?.issues
            .where((issue) =>
                issue.severity == PreSessionSimulationSeverity.warning)
            .length ??
        0;
    final simulationInfoCount = simulation?.issues
            .where(
                (issue) => issue.severity == PreSessionSimulationSeverity.info)
            .length ??
        0;

    final errorCount = result.errorCount + simulationErrorCount;
    final warningCount = result.warningCount + simulationWarningCount;
    final infoCount = result.infoCount + simulationInfoCount;
    final hasErrors = errorCount > 0;
    final hasWarnings = warningCount > 0;

    final counts = <Widget>[
      if (errorCount > 0)
        SkotiqChip(
          label: '$errorCount ${errorCount == 1 ? 'error' : 'errors'}',
          icon: SkotiqIcons.error,
          tone: ChipTone.error,
        ),
      if (warningCount > 0)
        SkotiqChip(
          label: '$warningCount ${warningCount == 1 ? 'warning' : 'warnings'}',
          icon: SkotiqIcons.warning,
          tone: ChipTone.warning,
        ),
      if (infoCount > 0)
        SkotiqChip(
          label: '$infoCount ${infoCount == 1 ? 'note' : 'notes'}',
          icon: SkotiqIcons.info,
          // A note needs nothing done; the accent read as an error.
          tone: ChipTone.info,
        ),
    ];

    final countChips = counts.isEmpty
        ? null
        : Wrap(
            spacing: SkotiqTokens.spaceXs,
            runSpacing: SkotiqTokens.spaceXs,
            children: counts,
          );
    // A phone's dialog has no room for the title and the counts on one line,
    // so the counts sit under the banner there.
    final countsBelow = countChips != null && Responsive.isPhone(context);
    // A passing verdict with no simulation is not "all checks": the
    // timing checks did not run.
    final simulated = simulation != null;
    final banner = SkotiqBanner(
      tone: hasErrors
          ? BannerTone.error
          : hasWarnings
              ? BannerTone.warning
              : simulated
                  ? BannerTone.success
                  : BannerTone.info,
      title: hasErrors
          ? 'Cannot start'
          : hasWarnings
              ? 'Ready with warnings'
              : simulated
                  ? 'All checks passed'
                  : 'Checks passed; the run was not simulated',
      action: countsBelow ? null : countChips,
    );
    if (!countsBelow) return banner;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        banner,
        const SizedBox(height: SkotiqTokens.spaceSm),
        countChips,
      ],
    );
  }

  /// Info banner shown when the in-editor sequence differs structurally from
  /// the most recent COMPLETED run of the same sequence. "View changes" pops
  /// the structural diff dialog.
  Widget _buildPreviousRunDiffBanner(
    SkotiqColors colors,
    SequenceDiffResult diff,
  ) {
    final changeCount =
        diff.added.length + diff.removed.length + diff.modified.length;
    return SkotiqBanner(
      tone: BannerTone.info,
      icon: LucideIcons.gitCompare,
      title: 'Sequence has changed since last successful run',
      message: '$changeCount change${changeCount == 1 ? '' : 's'} '
          'across ${diff.added.length} added, '
          '${diff.removed.length} removed, '
          '${diff.modified.length} modified '
          'step${diff.modified.length == 1 ? '' : 's'}.',
      action: SkotiqButton(
        label: 'View changes',
        icon: SkotiqIcons.visible,
        variant: ButtonVariant.secondary,
        size: ButtonSize.small,
        onPressed: () => SequenceDiffDialog.show(context, diff),
      ),
    );
  }

  /// Why Start cannot run, as a sentence fragment for [GatedAction.announce] —
  /// or null when it can.
  ///
  /// With errors on the board the primary is inert. Left undeclared it
  /// publishes a plain `button: Start sequence` beside its live siblings
  /// `Re-check` and `Cancel` — clicking does nothing and says nothing, so a
  /// blocked dialog is indistinguishable from a working one for anyone reading
  /// the screen through assistive tech.
  String? _startBlockedReason({
    required bool canStart,
    required bool hasWarningsOnly,
    required bool hasBlockingSimulationIssue,
  }) {
    if (canStart || hasWarningsOnly) return null;
    final result = _result;
    if (result == null) {
      return _isValidating
          ? 'the pre-flight checks have not finished'
          : 'the pre-flight checks have not run yet';
    }
    if (result.hasErrors) {
      final count = result.errorCount;
      return 'fix the $count pre-flight '
          '${count == 1 ? 'error' : 'errors'} above first';
    }
    if (hasBlockingSimulationIssue) {
      return 'the run simulation found a blocking issue';
    }
    return 'the pre-flight checks have not cleared this run';
  }

  /// The footer, in 05 §13's reading order: `[ghost Cancel] [secondary
  /// Re-check] [primary Start]`. `SkotiqDialog` right-aligns them with the
  /// 8px gap; the ONE primary of this dialog wears the `start` face because
  /// starting a night is the act the operator finds by color across a dark
  /// room (05 §6).
  List<Widget> _buildActions(SkotiqColors colors) {
    final hasBlockingSimulationIssue = _simulation?.hasBlockingIssues ?? false;
    final hasSimulationWarnings = _simulation?.issues.any(
            (issue) => issue.severity != PreSessionSimulationSeverity.error) ??
        false;
    final canStart = (_result?.isValid ?? false) && !hasBlockingSimulationIssue;
    final hasWarningsOnly = _result != null &&
        !_result!.hasErrors &&
        !hasBlockingSimulationIssue &&
        (_result!.hasWarnings || hasSimulationWarnings);

    final starts = widget.onStartSequence != null;
    return [
      SkotiqButton(
        label: starts ? 'Cancel' : 'Close',
        variant: ButtonVariant.ghost,
        onPressed: () => Navigator.of(context).pop(),
      ),
      SkotiqButton(
        label: 'Re-check',
        icon: SkotiqIcons.refresh,
        variant: ButtonVariant.secondary,
        onPressed: () {
          setState(() {
            _validationError = null;
            _isValidating = true;
          });
          _runValidation();
        },
      ),
      if (starts)
        _StartSequenceButton(
          label: widget.startLabel,
          canStart: canStart,
          hasWarningsOnly: hasWarningsOnly,
          blockedReason: _startBlockedReason(
            canStart: canStart,
            hasWarningsOnly: hasWarningsOnly,
            hasBlockingSimulationIssue: hasBlockingSimulationIssue,
          ),
          onPressed: (canStart || hasWarningsOnly)
              ? () async {
                  await _handleStartSequence();
                }
              : null,
        ),
    ];
  }
}
