/// The screens the operator can be looking at.
///
/// A notice that a screen already shows keeps its in-app banner quiet while
/// the operator is on that screen.
enum AppScreen {
  dashboard,
  equipment,
  imaging,
  guiding,
  sequencer,

  /// Plan on its first tab, or on a tab with no value of its own.
  planner,

  /// Plan > Targets.
  planTargets,
  planetarium,
  framing,
  analytics,
  darkroom,
  science,
  flatWizard,
  weather,
  transients,
  diagnostics,
  settings,

  /// The plate solver's own settings page.
  plateSolving,
  unknown,
}
