// The plan column of Tonight: target, plan, steps, and coming up (or "The
// night" before a run).
//
// In the column modes the layout gives this slot a bounded height and the
// column scrolls on its own, the header staying put. In the single column
// the page scrolls, so the sections only size to their content.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/plan/night_plan_inputs.dart';
import '../data/plan/night_target_provider.dart';
import '../night_control_layout.dart';
import 'coming_up_section.dart';
import 'plan_section.dart';
import 'steps_section.dart';
import 'target_section.dart';

/// The left slot of [NightControlLayout].
class NightLeftColumn extends ConsumerStatefulWidget {
  const NightLeftColumn({super.key});

  @override
  ConsumerState<NightLeftColumn> createState() => _NightLeftColumnState();
}

class _NightLeftColumnState extends ConsumerState<NightLeftColumn> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scrollsItself =
        NightControlDensity.maybeOf(context)?.slotsScrollThemselves ?? true;
    // In single-column (phone/foldable) layouts, omit redundant empty Target
    // and Steps placeholders when no plan is loaded so Plan, The night, and
    // Before you start sit above the fold instead of three empty banners.
    final hideEmptyPlanPlaceholders = !scrollsItself &&
        ref.watch(nightTargetProvider) == null &&
        (ref.watch(nightPlanTreeProvider)?.entries.isEmpty ?? true);
    final sections = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!hideEmptyPlanPlaceholders) const NightTargetSection(),
        const NightPlanSection(),
        if (!hideEmptyPlanPlaceholders) const NightStepsSection(),
        const NightComingUpSection(),
      ],
    );
    if (!scrollsItself) return sections;
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        primary: false,
        child: sections,
      ),
    );
  }
}
