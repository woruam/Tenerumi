import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';
import 'package:xournalpp/widgets/section_vine.dart';

Widget _wrapVine({
  required List<String> sections,
  Map<String, int> fileCounts = const <String, int>{},
  String? addedSection,
  String? archivingSection,
  VoidCallback? onArchiveAnimationEnd,
  ValueChanged<String>? onSelect,
  ValueChanged<String>? onLongPress,
  VoidCallback? onAdd,
  bool disableAnimations = false,
  Brightness brightness = Brightness.light,
}) {
  final BotanicalPalette palette = BotanicalPalette.forBrightness(brightness);
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: MaterialApp(
      theme: palette.toThemeData(),
      home: Scaffold(
        backgroundColor: palette.background,
        body: SectionVine(
          sections: sections,
          fileCounts: fileCounts,
          addedSection: addedSection,
          archivingSection: archivingSection,
          onArchiveAnimationEnd: onArchiveAnimationEnd,
          onAdd: onAdd ?? () {},
          onSelect: onSelect ?? (_) {},
          onSectionLongPress: onLongPress,
        ),
      ),
    ),
  );
}

void _assertStemAndAttachmentsContinuous(
  VineReflowSnapshot snap, {
  required String contextLabel,
}) {
  // Stem Y must stay strictly decreasing (bottom -> top) so binary search and
  // ribbon normals never invert during interpolation.
  for (int i = 0; i + 1 < snap.stemSamples.length; i++) {
    expect(
      snap.stemSamples[i].dy,
      greaterThan(snap.stemSamples[i + 1].dy),
      reason: '$contextLabel: stem Y inverted at $i',
    );
  }

  // Every petiole root must stay seated on the interpolated central stem.
  for (int i = 0; i < snap.leafPetioleStarts.length; i++) {
    final Offset start = snap.leafPetioleStarts[i];
    final double expectedStemX = debugSampleSectionVineStemX(
      snap.stemSamples,
      start.dy,
    );
    expect(
      start.dx,
      closeTo(expectedStemX, 0.05),
      reason: '$contextLabel: petiole ${snap.leafNames[i]} detached from stem',
    );
  }

  // Every tendril anchor must stay seated on the interpolated central stem.
  for (int i = 0; i < snap.tendrilAnchors.length; i++) {
    final Offset anchor = snap.tendrilAnchors[i];
    final double expectedStemX = debugSampleSectionVineStemX(
      snap.stemSamples,
      anchor.dy,
    );
    expect(
      anchor.dx,
      closeTo(expectedStemX, 0.05),
      reason: '$contextLabel: tendril $i detached from stem',
    );
    expect(
      snap.tendrilOpacities[i],
      inInclusiveRange(0.0, 1.0),
      reason: '$contextLabel: tendril $i opacity out of range',
    );
  }
}

void _assertSnapshotsMatch(
  VineReflowSnapshot actual,
  VineReflowSnapshot expected, {
  double tolerance = 0.5,
  required String contextLabel,
}) {
  expect(actual.leafNames, expected.leafNames, reason: contextLabel);
  expect(
    actual.virtualHeight,
    closeTo(expected.virtualHeight, tolerance),
    reason: '$contextLabel: virtualHeight',
  );
  expect(
    (actual.topNode - expected.topNode).distance,
    lessThanOrEqualTo(tolerance),
    reason: '$contextLabel: topNode',
  );
  expect(
    (actual.addButtonOrigin - expected.addButtonOrigin).distance,
    lessThanOrEqualTo(tolerance),
    reason: '$contextLabel: addButtonOrigin',
  );
  for (int i = 0; i < expected.leafNames.length; i++) {
    final String name = expected.leafNames[i];
    final Rect a = actual.leafBounds[i];
    final Rect b = expected.leafBounds[i];
    expect(a.left, closeTo(b.left, tolerance), reason: '$contextLabel: $name left');
    expect(a.top, closeTo(b.top, tolerance), reason: '$contextLabel: $name top');
    expect(a.width, closeTo(b.width, tolerance), reason: '$contextLabel: $name width');
    expect(a.height, closeTo(b.height, tolerance), reason: '$contextLabel: $name height');
    expect(
      actual.leafFlipScaleX[i],
      closeTo(expected.leafFlipScaleX[i], 0.02),
      reason: '$contextLabel: $name flipScaleX',
    );
  }
}

void main() {
  testWidgets(
    'middle removal reflows stem, tendrils, add button, and side-changing leaves smoothly with identity',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // First capture reference settled layout for the target 4-leaf vine.
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'C', 'D', 'E']),
      );
      await tester.pumpAndSettle();
      final VineReflowSnapshot targetRef = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;
      expect(targetRef.isReflowing, isFalse);

      // Now mount initial 5-leaf vine.
      String? selected;
      String? longPressed;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'B', 'C', 'D', 'E'],
          onSelect: (String name) => selected = name,
          onLongPress: (String name) => longPressed = name,
        ),
      );
      await tester.pumpAndSettle();

      final Element vineEl = tester.element(find.byType(SectionVine));
      final VineReflowSnapshot before = debugSectionVineReflowSnapshot(vineEl)!;
      expect(before.isReflowing, isFalse);

      final Map<String, Element> leafElementsBefore = <String, Element>{
        for (final String n in const <String>['A', 'C', 'D', 'E'])
          n: tester.element(find.byKey(ValueKey<String>('vine-leaf-$n'))),
      };
      final Map<String, Element> fallElementsBefore = <String, Element>{
        for (final String n in const <String>['A', 'C', 'D', 'E'])
          n: tester.element(find.byKey(ValueKey<String>('fall-$n'))),
      };
      final Rect rectCBefore = tester.getRect(
        find.byKey(const ValueKey<String>('vine-leaf-C')),
      );
      final Rect rectCTarget = targetRef.leafBounds[1];
      expect(rectCBefore.left, isNot(closeTo(rectCTarget.left, 10.0)));
      expect(before.leafIsLeft[2], isTrue); // C was left
      expect(targetRef.leafIsLeft[1], isFalse); // C moves to right

      // Remove middle leaf B.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'C', 'D', 'E'],
          onSelect: (String name) => selected = name,
          onLongPress: (String name) => longPressed = name,
        ),
      );
      await tester.pump();

      // Frame 0: B is gone immediately (no duplicate/ghost leaf), surviving
      // leaves keep exact element identity and exact previous positions.
      expect(find.byKey(const ValueKey<String>('vine-leaf-B')), findsNothing);
      expect(find.byKey(const ValueKey<String>('fall-B')), findsNothing);
      for (final String n in const <String>['A', 'C', 'D', 'E']) {
        expect(
          find.byKey(ValueKey<String>('vine-leaf-$n')),
          findsOneWidget,
          reason: 'exactly one leaf for $n',
        );
        expect(
          identical(
            tester.element(find.byKey(ValueKey<String>('vine-leaf-$n'))),
            leafElementsBefore[n],
          ),
          isTrue,
          reason: 'InkWell element preserved for $n',
        );
        expect(
          identical(
            tester.element(find.byKey(ValueKey<String>('fall-$n'))),
            fallElementsBefore[n],
          ),
          isTrue,
          reason: 'FallingSectionLeaf element preserved for $n',
        );
      }

      final VineReflowSnapshot frame0 = debugSectionVineReflowSnapshot(vineEl)!;
      expect(frame0.isReflowing, isTrue);
      _assertStemAndAttachmentsContinuous(frame0, contextLabel: 't=0');
      expect(frame0.leafBounds[1].left, closeTo(rectCBefore.left, 0.5));
      expect(frame0.leafBounds[1].top, closeTo(rectCBefore.top, 0.5));
      expect(frame0.topNode.dy, closeTo(before.topNode.dy, 0.5));
      expect(
        frame0.addButtonOrigin.dy,
        closeTo(before.addButtonOrigin.dy, 0.5),
      );

      // Sample multiple intermediate frames and verify monotonic glide,
      // side-flip smoothness, upright label visibility, and stem continuity.
      double prevLeftC = frame0.leafBounds[1].left;
      bool sawSideFlipTurn = false;
      for (final int ms in const <int>[105, 105, 105]) {
        await tester.pump(Duration(milliseconds: ms));
        final VineReflowSnapshot mid = debugSectionVineReflowSnapshot(vineEl)!;
        expect(mid.isReflowing, isTrue);
        _assertStemAndAttachmentsContinuous(
          mid,
          contextLabel: 'progress=${mid.progress.toStringAsFixed(2)}',
        );

        final double currentLeftC = mid.leafBounds[1].left;
        expect(
          currentLeftC,
          greaterThan(prevLeftC - 0.01),
          reason: 'C should move smoothly rightward from left column to right',
        );
        expect(currentLeftC, lessThanOrEqualTo(rectCTarget.left + 0.01));
        prevLeftC = currentLeftC;

        // Rendered InkWell rect matches snapshot bounds smoothly.
        final Rect renderedC = tester.getRect(
          find.byKey(const ValueKey<String>('vine-leaf-C')),
        );
        expect(renderedC.left, closeTo(mid.leafBounds[1].left, 0.5));
        expect(renderedC.top, closeTo(mid.leafBounds[1].top, 0.5));

        // C's text label stays mounted & visible even while blade flips edge-on.
        expect(find.text('C'), findsOneWidget);
        if (mid.leafFlipScaleX[1] < 0.85) {
          sawSideFlipTurn = true;
        }
      }
      expect(sawSideFlipTurn, isTrue, reason: 'expected smooth side-flip turn');

      // Finish reflow and verify exact match to settled target layout.
      await tester.pumpAndSettle();
      final VineReflowSnapshot after = debugSectionVineReflowSnapshot(vineEl)!;
      expect(after.isReflowing, isFalse);
      _assertSnapshotsMatch(after, targetRef, contextLabel: 'settled 4 leaves');
      _assertStemAndAttachmentsContinuous(after, contextLabel: 'settled');

      // Tap and long-press remain intact on reflowed leaves.
      await tester.tap(find.byKey(const ValueKey<String>('vine-leaf-C')));
      expect(selected, 'C');
      await tester.longPress(find.byKey(const ValueKey<String>('vine-leaf-D')));
      expect(longPressed, 'D');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'removing first leaf and last leaf down to empty reflow smoothly without jumps',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Reference layouts for 2 leaves, 1 leaf, and 0 leaves.
      await tester.pumpWidget(_wrapVine(sections: const <String>['B', 'C']));
      await tester.pumpAndSettle();
      final VineReflowSnapshot ref2 = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_wrapVine(sections: const <String>['B']));
      await tester.pumpAndSettle();
      final VineReflowSnapshot ref1 = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_wrapVine(sections: const <String>[]));
      await tester.pumpAndSettle();
      final VineReflowSnapshot ref0 = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;

      // Start with [A, B, C] and remove FIRST leaf A.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'B', 'C']),
      );
      await tester.pumpAndSettle();
      final Element vineEl = tester.element(find.byType(SectionVine));
      final VineReflowSnapshot before3 = debugSectionVineReflowSnapshot(
        vineEl,
      )!;

      await tester.pumpWidget(_wrapVine(sections: const <String>['B', 'C']));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('vine-leaf-A')), findsNothing);
      final VineReflowSnapshot f0First = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(f0First.isReflowing, isTrue);
      expect(f0First.leafBounds[0].left, closeTo(before3.leafBounds[1].left, 0.5));
      expect(f0First.leafBounds[0].top, closeTo(before3.leafBounds[1].top, 0.5));

      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot midFirst = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(midFirst.isReflowing, isTrue);
      _assertStemAndAttachmentsContinuous(midFirst, contextLabel: 'first mid');

      await tester.pumpAndSettle();
      _assertSnapshotsMatch(
        debugSectionVineReflowSnapshot(vineEl)!,
        ref2,
        contextLabel: 'after removing first',
      );

      // Remove LAST leaf C -> [B].
      await tester.pumpWidget(_wrapVine(sections: const <String>['B']));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('vine-leaf-C')), findsNothing);
      final VineReflowSnapshot f0Last2 = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(f0Last2.isReflowing, isTrue);
      expect(f0Last2.leafBounds[0].top, closeTo(ref2.leafBounds[0].top, 0.5));

      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot midLast2 = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      _assertStemAndAttachmentsContinuous(midLast2, contextLabel: 'last2 mid');

      await tester.pumpAndSettle();
      _assertSnapshotsMatch(
        debugSectionVineReflowSnapshot(vineEl)!,
        ref1,
        contextLabel: 'after removing C',
      );

      // Remove very LAST leaf B -> [].
      await tester.pumpWidget(_wrapVine(sections: const <String>[]));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('vine-leaf-B')), findsNothing);
      final VineReflowSnapshot f0Empty = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(f0Empty.isReflowing, isTrue);
      expect(f0Empty.leafNames, isEmpty);
      expect(f0Empty.topNode.dy, closeTo(ref1.topNode.dy, 0.5));

      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot midEmpty = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      _assertStemAndAttachmentsContinuous(midEmpty, contextLabel: 'empty mid');
      expect(
        midEmpty.tendrilOpacities.any((double o) => o > 0.01 && o < 0.99),
        isTrue,
        reason: 'tendrils should fade smoothly when transitioning to empty',
      );

      await tester.pumpAndSettle();
      _assertSnapshotsMatch(
        debugSectionVineReflowSnapshot(vineEl)!,
        ref0,
        contextLabel: 'after removing last leaf',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'consecutive removals mid-reflow retarget smoothly from exact current pose without jumping',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Capture reference final state for [A, C, E].
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'C', 'E']),
      );
      await tester.pumpAndSettle();
      final VineReflowSnapshot refFinal = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;

      // Mount [A, B, C, D, E].
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'B', 'C', 'D', 'E']),
      );
      await tester.pumpAndSettle();
      final Element vineEl = tester.element(find.byType(SectionVine));

      final Element elemC = tester.element(
        find.byKey(const ValueKey<String>('vine-leaf-C')),
      );
      final Element elemE = tester.element(
        find.byKey(const ValueKey<String>('vine-leaf-E')),
      );

      // Removal 1: drop B.
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'C', 'D', 'E']),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final VineReflowSnapshot mid1 = debugSectionVineReflowSnapshot(vineEl)!;
      expect(mid1.isReflowing, isTrue);

      // Removal 2 mid-flight: drop D while reflow 1 is still animating!
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'C', 'E']),
      );
      await tester.pump();
      final VineReflowSnapshot retarget0 = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(retarget0.isReflowing, isTrue);
      expect(find.byKey(const ValueKey<String>('vine-leaf-D')), findsNothing);

      // Surviving leaves A, C, E must NOT jump on retarget!
      expect(retarget0.leafBounds[0].left, closeTo(mid1.leafBounds[0].left, 0.5));
      expect(retarget0.leafBounds[0].top, closeTo(mid1.leafBounds[0].top, 0.5));
      expect(retarget0.leafBounds[1].left, closeTo(mid1.leafBounds[1].left, 0.5));
      expect(retarget0.leafBounds[1].top, closeTo(mid1.leafBounds[1].top, 0.5));
      expect(retarget0.leafBounds[2].left, closeTo(mid1.leafBounds[3].left, 0.5));
      expect(retarget0.leafBounds[2].top, closeTo(mid1.leafBounds[3].top, 0.5));
      expect(retarget0.topNode.dy, closeTo(mid1.topNode.dy, 0.5));
      expect(
        retarget0.addButtonOrigin.dy,
        closeTo(mid1.addButtonOrigin.dy, 0.5),
      );
      expect(retarget0.virtualHeight, closeTo(mid1.virtualHeight, 0.5));
      _assertStemAndAttachmentsContinuous(retarget0, contextLabel: 'retarget0');

      // Identity preserved across BOTH consecutive removals.
      expect(
        identical(
          tester.element(find.byKey(const ValueKey<String>('vine-leaf-C'))),
          elemC,
        ),
        isTrue,
      );
      expect(
        identical(
          tester.element(find.byKey(const ValueKey<String>('vine-leaf-E'))),
          elemE,
        ),
        isTrue,
      );

      // Midpoint of retargeted reflow stays smooth and connected.
      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot mid2 = debugSectionVineReflowSnapshot(vineEl)!;
      _assertStemAndAttachmentsContinuous(mid2, contextLabel: 'mid2');

      await tester.pumpAndSettle();
      _assertSnapshotsMatch(
        debugSectionVineReflowSnapshot(vineEl)!,
        refFinal,
        contextLabel: 'after consecutive removals',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'many sections shrink height and scroll cleanly while reflowing bottom and middle removals',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final List<String> initial = List<String>.generate(
        14,
        (int i) => 'Sezione ${i + 1}',
      );
      String? selected;
      String? longPressed;
      await tester.pumpWidget(
        _wrapVine(
          sections: initial,
          onSelect: (String s) => selected = s,
          onLongPress: (String s) => longPressed = s,
        ),
      );
      await tester.pumpAndSettle();

      final Element vineEl = tester.element(find.byType(SectionVine));
      final ScrollableState scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pumpAndSettle();

      final double heightBefore = debugSectionVineReflowSnapshot(
        vineEl,
      )!.virtualHeight;

      // Delete the very last section while scrolled to bottom.
      final List<String> afterLast = initial.sublist(0, initial.length - 1);
      await tester.pumpWidget(
        _wrapVine(
          sections: afterLast,
          onSelect: (String s) => selected = s,
          onLongPress: (String s) => longPressed = s,
        ),
      );
      await tester.pump();
      final VineReflowSnapshot f0 = debugSectionVineReflowSnapshot(vineEl)!;
      expect(f0.isReflowing, isTrue);
      expect(f0.virtualHeight, closeTo(heightBefore, 0.5));

      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot mid = debugSectionVineReflowSnapshot(vineEl)!;
      expect(mid.virtualHeight, lessThan(heightBefore));
      _assertStemAndAttachmentsContinuous(mid, contextLabel: 'scroll last mid');
      expect(
        scrollable.position.pixels,
        lessThanOrEqualTo(scrollable.position.maxScrollExtent + 0.01),
      );

      await tester.pumpAndSettle();
      final double heightAfterLast = debugSectionVineReflowSnapshot(
        vineEl,
      )!.virtualHeight;
      expect(heightAfterLast, lessThan(mid.virtualHeight));

      // Now remove a middle section while scrolled.
      final List<String> afterMid = List<String>.of(afterLast)
        ..remove('Sezione 7');
      await tester.pumpWidget(
        _wrapVine(
          sections: afterMid,
          onSelect: (String s) => selected = s,
          onLongPress: (String s) => longPressed = s,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 210));
      final VineReflowSnapshot mid2 = debugSectionVineReflowSnapshot(vineEl)!;
      _assertStemAndAttachmentsContinuous(
        mid2,
        contextLabel: 'scroll middle mid',
      );
      await tester.pumpAndSettle();

      // Remaining bottom leaf is still interactive.
      final Finder lastLeaf = find.byKey(
        const ValueKey<String>('vine-leaf-Sezione 13'),
      );
      await tester.ensureVisible(lastLeaf);
      await tester.pumpAndSettle();
      await tester.tap(lastLeaf);
      expect(selected, 'Sezione 13');
      await tester.longPress(lastLeaf);
      expect(longPressed, 'Sezione 13');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'respects disableAnimations immediately and cancels active reflow when toggled on',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Reference settled state for [A, C, D].
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'C', 'D'],
          disableAnimations: true,
        ),
      );
      await tester.pumpAndSettle();
      final VineReflowSnapshot ref3 = debugSectionVineReflowSnapshot(
        tester.element(find.byType(SectionVine)),
      )!;

      // With disableAnimations already true -> immediate snap, no reflow.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'B', 'C', 'D'],
          disableAnimations: true,
        ),
      );
      await tester.pumpAndSettle();
      Element vineEl = tester.element(find.byType(SectionVine));

      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'C', 'D'],
          disableAnimations: true,
        ),
      );
      await tester.pump();
      final VineReflowSnapshot immediate = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(immediate.isReflowing, isFalse);
      _assertSnapshotsMatch(immediate, ref3, contextLabel: 'reduced motion');

      // Toggle disableAnimations from false -> true mid-reflow.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'B', 'C', 'D'],
          disableAnimations: false,
        ),
      );
      await tester.pumpAndSettle();
      vineEl = tester.element(find.byType(SectionVine));

      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'C', 'D'],
          disableAnimations: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isTrue);

      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['A', 'C', 'D'],
          disableAnimations: true,
        ),
      );
      await tester.pump();
      final VineReflowSnapshot cancelled = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(cancelled.isReflowing, isFalse);
      _assertSnapshotsMatch(
        cancelled,
        ref3,
        contextLabel: 'disableAnimations toggled mid-reflow',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'preserves fileCounts sizing, creation growth, falling integration, resize and theme switch',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const Map<String, int> counts = <String, int>{
        'Vuota': 0,
        'Media': 3,
        'Piena': 40,
      };
      int archiveEnds = 0;

      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Vuota', 'Media', 'Piena'],
          fileCounts: counts,
          onArchiveAnimationEnd: () => archiveEnds++,
        ),
      );
      await tester.pumpAndSettle();
      final Element vineEl = tester.element(find.byType(SectionVine));

      final Size mediaSizeBefore = tester.getSize(
        find.byKey(const ValueKey<String>('vine-leaf-Media')),
      );
      final Size pienaSizeBefore = tester.getSize(
        find.byKey(const ValueKey<String>('vine-leaf-Piena')),
      );
      expect(pienaSizeBefore.width, greaterThan(mediaSizeBefore.width));

      // Trigger fall on Vuota: reflow must NOT start while Vuota is still listed.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Vuota', 'Media', 'Piena'],
          fileCounts: counts,
          archivingSection: 'Vuota',
          onArchiveAnimationEnd: () => archiveEnds++,
        ),
      );
      await tester.pump();
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isFalse);
      expect(find.byKey(const ValueKey<String>('fall-Vuota')), findsOneWidget);
      await tester.pump(FallingSectionLeaf.duration);
      await tester.pump(const Duration(milliseconds: 50));
      expect(archiveEnds, 1);

      // Now remove Vuota after fall completes: reflow starts smoothly and
      // keeps note-count sizes intact for Media and Piena.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Media', 'Piena'],
          fileCounts: counts,
          onArchiveAnimationEnd: () => archiveEnds++,
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('vine-leaf-Vuota')), findsNothing);
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isTrue);

      await tester.pump(const Duration(milliseconds: 140));
      // Switch theme mid-reflow: must stay smooth and error-free.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Media', 'Piena'],
          fileCounts: counts,
          brightness: Brightness.dark,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isTrue);
      expect(tester.takeException(), isNull);

      await tester.pumpAndSettle();
      final Size mediaSizeAfter = tester.getSize(
        find.byKey(const ValueKey<String>('vine-leaf-Media')),
      );
      final Size pienaSizeAfter = tester.getSize(
        find.byKey(const ValueKey<String>('vine-leaf-Piena')),
      );
      // After moving from slot 1->0 (base 153->152) and 2->1 (base 152->153),
      // each leaf keeps its exact fileCounts scale factor at its new slot.
      expect(
        mediaSizeAfter.width,
        closeTo(152.0 * debugSectionVineLeafSizeFactor(3), 0.1),
      );
      expect(
        pienaSizeAfter.width,
        closeTo(153.0 * debugSectionVineLeafSizeFactor(40), 0.1),
      );
      expect(pienaSizeAfter.width, greaterThan(mediaSizeAfter.width));

      // Add a new section right after reflow: creation animation works normally.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Media', 'Piena', 'Nuova'],
          fileCounts: counts,
          addedSection: 'Nuova',
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('vine-leaf-Nuova')), findsOneWidget);

      // Resize mid-reflow settles cleanly onto new viewport geometry.
      await tester.pumpWidget(
        _wrapVine(
          sections: const <String>['Media', 'Nuova'],
          fileCounts: counts,
          brightness: Brightness.dark,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isTrue);

      tester.view.physicalSize = const Size(360, 740);
      await tester.pump();
      expect(debugSectionVineReflowSnapshot(vineEl)!.isReflowing, isFalse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'consecutive removals reversing a leaf side flip mid-flight stay continuous',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapVine(sections: const <String>['A', 'B', 'C', 'D']),
      );
      await tester.pumpAndSettle();
      final Element vineEl = tester.element(find.byType(SectionVine));

      // Initially D is index 3 (right side).
      final VineReflowSnapshot initial = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(initial.leafIsLeft[3], isFalse);
      expect(initial.leafFlipScaleX[3], closeTo(1.0, 0.001));

      // Remove A -> D shifts to index 2 (left side) and begins flipping.
      await tester.pumpWidget(
        _wrapVine(sections: const <String>['B', 'C', 'D']),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      final VineReflowSnapshot mid1 = debugSectionVineReflowSnapshot(vineEl)!;
      expect(mid1.isReflowing, isTrue);
      final double dFlipAtRetarget = mid1.leafFlipScaleX[2];
      expect(dFlipAtRetarget, lessThan(0.95));

      // Remove B mid-flight -> D shifts to index 1 (back to right side!).
      await tester.pumpWidget(_wrapVine(sections: const <String>['C', 'D']));
      await tester.pump();
      final VineReflowSnapshot retarget0 = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(retarget0.isReflowing, isTrue);
      expect(
        retarget0.leafFlipScaleX[1],
        closeTo(dFlipAtRetarget, 0.02),
        reason: 'D must resume flipping from its exact mid-flight angle',
      );
      expect(
        retarget0.leafBounds[1].left,
        closeTo(mid1.leafBounds[2].left, 0.5),
      );
      _assertStemAndAttachmentsContinuous(
        retarget0,
        contextLabel: 'flip-reversal retarget0',
      );

      await tester.pump(const Duration(milliseconds: 150));
      _assertStemAndAttachmentsContinuous(
        debugSectionVineReflowSnapshot(vineEl)!,
        contextLabel: 'flip-reversal mid',
      );

      await tester.pumpAndSettle();
      final VineReflowSnapshot settled = debugSectionVineReflowSnapshot(
        vineEl,
      )!;
      expect(settled.isReflowing, isFalse);
      expect(settled.leafIsLeft[1], isFalse);
      expect(settled.leafFlipScaleX[1], closeTo(1.0, 0.001));
      expect(tester.takeException(), isNull);
    },
  );
}
