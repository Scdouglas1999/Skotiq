// One height and one corner radius per button role, on a pointer platform.
//
// Each row is a role, the control that plays it, and the tokens its painted
// face must match. A control whose height or radius drifts from its token
// fails here, so two buttons that play the same role cannot come to look
// different beside each other.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// A role, the control that plays it, and the face it must paint.
typedef _Role = ({
  String role,
  Widget Function() build,
  double height,
  double radius,
});

final List<_Role> _roles = <_Role>[
  for (final (size, height) in <(ButtonSize, double)>[
    (ButtonSize.small, SkotiqTokens.buttonHeightSm),
    (ButtonSize.medium, SkotiqTokens.buttonHeight),
    (ButtonSize.large, SkotiqTokens.buttonHeightLg),
  ])
    for (final variant in ButtonVariant.values)
      (
        role: 'SkotiqButton ${variant.name} ${size.name}',
        build: () => SkotiqButton(
          label: 'Park',
          icon: LucideIcons.parkingSquare,
          variant: variant,
          size: size,
          onPressed: () {},
        ),
        height: height,
        radius: SkotiqTokens.radiusButton,
      ),
  for (final (size, extent) in <(IconButtonSize, double)>[
    (IconButtonSize.md, SkotiqTokens.iconButtonSize),
    (IconButtonSize.sm, SkotiqTokens.iconButtonSizeSm),
    (IconButtonSize.strip, SkotiqTokens.iconButtonSizeStrip),
  ])
    (
      role: 'SkotiqIconButton ${size.name}',
      build: () => SkotiqIconButton(
        icon: LucideIcons.x,
        tooltip: 'Close',
        size: size,
        onPressed: () {},
      ),
      height: extent,
      radius: SkotiqTokens.radiusButton,
    ),
  for (final (size, height) in <(ButtonSize, double)>[
    (ButtonSize.small, SkotiqTokens.buttonHeightSm),
    (ButtonSize.medium, SkotiqTokens.buttonHeight),
  ])
    (
      role: 'SkotiqSplitButton ${size.name}',
      build: () => SizedBox(
        width: 200,
        child: SkotiqSplitButton<int>(
          label: 'Slew',
          menuTooltip: 'More slew options',
          entries: const <SkotiqMenuEntry<int>>[SkotiqMenuChoice(1, 'One')],
          onSelected: (_) {},
          onPressed: () {},
          size: size,
        ),
      ),
      height: height,
      radius: SkotiqTokens.radiusButton,
    ),
  (
    role: 'SegmentedControl (sits in a row of small buttons)',
    build: () => SegmentedControl(
      segments: const <String>['Nodes', 'Targets'],
      selectedIndex: 0,
      onSelected: (_) {},
    ),
    height: SkotiqTokens.buttonHeightSm,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'SkotiqFilterChip',
    build: () => SkotiqFilterChip(
      label: 'Sort: score',
      trailingIcon: LucideIcons.chevronDown,
      onTap: () {},
    ),
    height: SkotiqTokens.filterChipHeight,
    radius: SkotiqTokens.radiusSm,
  ),
  (
    role: 'SkotiqChip',
    build: () => const SkotiqChip(label: 'Tracking'),
    height: SkotiqTokens.chipHeight,
    radius: SkotiqTokens.radiusXs,
  ),
  (
    role: 'SkotiqChip (toggle, selected)',
    build: () => SkotiqChip(label: 'Auto-pick', selected: true, onTap: () {}),
    height: SkotiqTokens.chipHeight,
    radius: SkotiqTokens.radiusXs,
  ),
  (
    role: 'SkotiqChip (removable)',
    build: () => SkotiqChip(label: '#galaxy', onDeleted: () {}),
    height: SkotiqTokens.chipHeight,
    radius: SkotiqTokens.radiusXs,
  ),
  (
    role: 'SkotiqMenuButton (small)',
    build: () => SkotiqMenuButton<int>(
      tooltip: 'More actions',
      size: IconButtonSize.sm,
      entries: const <SkotiqMenuEntry<int>>[SkotiqMenuChoice(1, 'One')],
      onSelected: (_) {},
    ),
    height: SkotiqTokens.iconButtonSizeSm,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'SkotiqPadButton',
    build: () => SkotiqPadButton(label: 'N', onTap: () {}),
    height: SkotiqTokens.padButtonSize,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'SkotiqPadButton (Stop)',
    build: () =>
        SkotiqPadButton(label: 'STOP', destructive: true, onTap: () {}),
    height: SkotiqTokens.padButtonSize,
    radius: SkotiqTokens.radiusButton,
  ),
  // A raw Material button left in the app is a medium SkotiqButton.
  (
    role: 'Material TextButton',
    build: () => TextButton(onPressed: () {}, child: const Text('Cancel')),
    height: SkotiqTokens.buttonHeight,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'Material FilledButton',
    build: () => FilledButton(onPressed: () {}, child: const Text('Save')),
    height: SkotiqTokens.buttonHeight,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'Material OutlinedButton',
    build: () => OutlinedButton(onPressed: () {}, child: const Text('Back')),
    height: SkotiqTokens.buttonHeight,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'Material ElevatedButton',
    build: () => ElevatedButton(onPressed: () {}, child: const Text('Go')),
    height: SkotiqTokens.buttonHeight,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'Material TextButton.icon',
    build: () => TextButton.icon(
      onPressed: () {},
      icon: const Icon(LucideIcons.check),
      label: const Text('Apply'),
    ),
    height: SkotiqTokens.buttonHeight,
    radius: SkotiqTokens.radiusButton,
  ),
  (
    role: 'Material IconButton',
    build: () => IconButton(onPressed: () {}, icon: const Icon(LucideIcons.x)),
    height: SkotiqTokens.iconButtonSize,
    radius: SkotiqTokens.radiusButton,
  ),
];

const List<SkotiqMenuEntry<int>> _menuEntries = <SkotiqMenuEntry<int>>[
  SkotiqMenuChoice(1, 'Park', icon: LucideIcons.parkingSquare),
  SkotiqMenuChoice(2, 'Unpark', enabled: false, tooltip: 'Already unparked'),
  SkotiqMenuDivider(),
  SkotiqMenuChoice(3, 'Delete', destructive: true),
];

/// The painted faces under [root]: every box decoration or Material shape
/// with rounded corners, with the size it was laid out at.
List<({Size size, BorderRadius radius})> _faces(
  WidgetTester tester,
  Finder root,
) {
  final faces = <({Size size, BorderRadius radius})>[];
  void visit(Element element) {
    final widget = element.widget;
    BorderRadius? radius;
    if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
      final r = (widget.decoration as BoxDecoration).borderRadius;
      if (r is BorderRadius) radius = r;
    } else if (widget is Material && widget.shape is RoundedRectangleBorder) {
      final r = (widget.shape! as RoundedRectangleBorder).borderRadius;
      if (r is BorderRadius) radius = r;
    }
    final box = element.renderObject;
    if (radius != null && box is RenderBox && box.hasSize) {
      faces.add((size: box.size, radius: radius));
    }
    element.visitChildren(visit);
  }

  root.evaluate().forEach(visit);
  return faces;
}

double _largestCorner(BorderRadius r) => <double>[
  r.topLeft.x,
  r.topRight.x,
  r.bottomLeft.x,
  r.bottomRight.x,
].reduce((a, b) => a > b ? a : b);

void main() {
  // A menu opens in the overlay, outside any role's subtree: its rows and its
  // surface are measured from there.
  for (final (opener, open) in <(String, Future<void> Function(BuildContext))>[
    (
      'below a control',
      (context) => showSkotiqMenu<int>(context, _menuEntries),
    ),
    (
      'at a pointer',
      (context) =>
          showSkotiqMenuAt<int>(context, const Offset(40, 40), _menuEntries),
    ),
  ]) {
    testWidgets('a menu opened $opener: rows ${SkotiqTokens.menuRowHeight} px, '
        'surface radius ${SkotiqTokens.radiusMd}', (tester) async {
      late BuildContext anchor;
      await tester.pumpWidget(
        MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) {
                  anchor = context;
                  return const SizedBox(width: 32, height: 32);
                },
              ),
            ),
          ),
        ),
      );
      unawaited(open(anchor));
      await tester.pumpAndSettle();

      for (final label in <String>['Park', 'Delete']) {
        final row = find.ancestor(
          of: find.text(label),
          matching: find.byType(PopupMenuItem<(int,)>),
        );
        expect(
          tester.getSize(row).height,
          SkotiqTokens.menuRowHeight,
          reason: '$label row height',
        );
      }
      final surface = tester
          .widgetList<Material>(
            find.ancestor(
              of: find.text('Park'),
              matching: find.byType(Material),
            ),
          )
          .firstWhere((m) => m.shape is RoundedRectangleBorder);
      final radius =
          (surface.shape! as RoundedRectangleBorder).borderRadius
              as BorderRadius;
      expect(_largestCorner(radius), SkotiqTokens.radiusMd);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  for (final role in _roles) {
    testWidgets(
      '${role.role}: ${role.height} px tall, radius ${role.radius}',
      (tester) async {
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: Center(
                child: KeyedSubtree(key: key, child: role.build()),
              ),
            ),
          ),
        );
        final faces = _faces(tester, find.byKey(key));
        expect(faces, isNotEmpty, reason: '${role.role} paints no face');
        for (final face in faces) {
          expect(
            face.size.height,
            role.height,
            reason: '${role.role} face height',
          );
          expect(
            _largestCorner(face.radius),
            role.radius,
            reason: '${role.role} corner radius',
          );
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }
}
