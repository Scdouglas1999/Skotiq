// Guards the staleness check plus the three parsing traps that each silently
// emptied part of the index while the generator still exited 0 — the failure
// mode that matters here is a generator that looks like it worked.
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void _check(String what, bool ok, [String? detail]) {
  expect(ok, isTrue, reason: detail == null ? what : '$what: $detail');
}

void main() {
  test('settings search index is current and complete', () async {
    final generated = File(
      '$repoRoot/packages/skotiq_app/lib/screens/settings/settings_search_index.g.dart',
    );

    // 1. The committed index must match a fresh generation, or the Settings
    //    search box silently cannot find whatever changed.
    final check = await runTool(
      'settings_search_index_gen',
      ['--check'],
      workingDirectory: repoRoot,
      allowFailure: true,
    );
    _check(
      'generated index is up to date',
      check.exitCode == 0,
      '${check.stdout}${check.stderr}'.trim(),
    );

    final index = generated.readAsStringSync();

    // 2. The exact terms observed returning "No settings match your search" on
    //    the running app while the setting was visibly on screen.
    for (final term in const [
      'Safety fail mode',
      'Park on unsafe weather',
      'Default watermark template',
      'Default thumbnail size',
    ]) {
      _check('indexes "$term"', index.contains(term));
    }

    // 3. Nested-call lookback. `_OverrideField(key: ValueKey('x'),
    //    label: '...')` closes an inner call before the label, so a naive
    //    "nearest preceding constructor" read answers ValueKey and rejects the
    //    label. That dropped the whole Adaptive Exposure page. Checked inside
    //    that page's own list: "min s" is its per-filter override field.
    final adaptive = RegExp(
      r"'adaptive-exposure': \[(.*?)\],",
      dotAll: true,
    ).firstMatch(index)?.group(1);
    _check(
      'resolves labels past a closed nested call',
      adaptive != null && adaptive.contains("'min s'"),
    );

    // 4. Composition following. Files & Storage and Autofocus render no rows of
    //    their own; they stack other settings pages inside a shared shell.
    for (final key in const ['files-storage', 'autofocus']) {
      _check("indexes composed page '$key'", index.contains("'$key': ["));
    }

    // 4b. A page outside screens/settings/ is followed through its own feature
    //     folder. Equipment profiles is the profile manager under
    //     screens/equipment/ and its settings are the profile editor's rows;
    //     not followed, the section indexed nothing at all.
    final profiles = RegExp(
      r"'equipment-profiles': \[(.*?)\],",
      dotAll: true,
    ).firstMatch(index)?.group(1);
    for (final term in const ['Optical train', 'Camera defaults']) {
      _check(
        'indexes the profile editor\'s "$term" under Equipment profiles',
        profiles != null && profiles.contains("'$term'"),
      );
    }

    // 4c. Help lists the workflow tours from the tour data, not from literal
    //     titles; each is read from packages/skotiq_app/lib/tours/tour.dart.
    final help = RegExp(
      r"'help': \[(.*?)\],",
      dotAll: true,
    ).firstMatch(index)?.group(1);
    for (final title in const [
      'Equipment setup',
      'Target planning',
      'Automated imaging',
      'Calibration frames',
      'Advanced features',
    ]) {
      _check(
        'indexes the tour "$title" under Help',
        help != null && help.contains("'$title'"),
      );
    }

    // 4d. A translated subtitle names its row, as a literal one does, so a
    //     search that matches the description lists the row once.
    _check(
      'maps a translated subtitle to its row',
      index.contains(
        "'Launch app minimized to system tray': 'Start minimized'",
      ),
    );

    // 4e. A term is the text the screen shows: escapes decoded, adjacent
    //     literals joined, double quotes read.
    for (final term in const [
      "'R² threshold'",
      "'Try ASTAP first; fall back to Astrometry.net if ASTAP fails or is "
          "missing.'",
      r"'Skotiq\'s own alerts'",
    ]) {
      _check('indexes the shown text $term', index.contains(term));
    }

    // 5. Button verbs must NOT be indexed, or "delete" matches settings pages.
    for (final verb in const [
      "    'Cancel',",
      "    'Delete',",
      "    'Rename',",
    ]) {
      _check(
        'does not index the bare verb ${verb.trim()}',
        !index.contains(verb),
      );
    }
  });
}
