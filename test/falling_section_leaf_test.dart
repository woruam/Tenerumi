import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';

void main() {
  testWidgets('non-falling leaf renders child untouched and never calls onEnd', (
    tester,
  ) async {
    var endCalls = 0;
    var taps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: FallingSectionLeaf(
              falling: false,
              onEnd: () => endCalls++,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox(
                  key: ValueKey('leaf-child'),
                  width: 120,
                  height: 80,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.byKey(const ValueKey('leaf-child')));
    expect(taps, 1);
    expect(endCalls, 0);
  });

  testWidgets('falling leaf drifts, fades, blocks taps, and calls onEnd once', (
    tester,
  ) async {
    var endCalls = 0;
    var taps = 0;

    Widget build(bool falling) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 120,
            height: 80,
            child: FallingSectionLeaf(
              falling: falling,
              onEnd: () => endCalls++,
              child: GestureDetector(
                onTap: () => taps++,
                child: const ColoredBox(
                  key: ValueKey('leaf-child'),
                  color: Colors.green,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(false));
    await tester.pump();
    final initialCenter = tester.getCenter(find.byKey(const ValueKey('leaf-child')));

    await tester.pumpWidget(build(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));

    // Moves downward with slight sway during fall.
    final midCenter = tester.getCenter(find.byKey(const ValueKey('leaf-child')));
    expect(midCenter.dy, greaterThan(initialCenter.dy));
    expect((midCenter.dx - initialCenter.dx).abs(), greaterThan(0.1));
    expect(endCalls, 0);

    // Pointers are ignored while falling.
    await tester.tap(find.byKey(const ValueKey('leaf-child')), warnIfMissed: false);
    expect(taps, 0);

    // Near the end it is visibly fading out.
    await tester.pump(const Duration(milliseconds: 320));
    final opacityMidLate = tester.widget<Opacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('leaf-child')),
        matching: find.byType(Opacity),
      ).first,
    );
    expect(opacityMidLate.opacity, lessThan(1.0));
    expect(endCalls, 0);

    // Complete animation and pump extra frames: onEnd must run exactly once.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 500));
    expect(endCalls, 1);

    // Rebuilding while still falling must not call onEnd again.
    await tester.pumpWidget(build(true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(endCalls, 1);

    // Resetting and re-triggering allows a new fall cycle.
    await tester.pumpWidget(build(false));
    await tester.pump();
    await tester.pumpWidget(build(true));
    await tester.pump();
    await tester.pump(FallingSectionLeaf.duration);
    await tester.pump(const Duration(milliseconds: 50));
    expect(endCalls, 2);
  });

  testWidgets('starting with falling=true animates and fires onEnd once', (
    tester,
  ) async {
    var endCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FallingSectionLeaf(
            falling: true,
            onEnd: () => endCalls++,
            child: const SizedBox(width: 80, height: 60),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(endCalls, 0);

    await tester.pump(FallingSectionLeaf.duration);
    await tester.pump(const Duration(milliseconds: 100));
    expect(endCalls, 1);
  });

  testWidgets('reduced motion hides leaf immediately and fires onEnd once', (
    tester,
  ) async {
    var endCalls = 0;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Scaffold(
            body: FallingSectionLeaf(
              falling: true,
              onEnd: () => endCalls++,
              child: const SizedBox(
                key: ValueKey('reduced-child'),
                width: 80,
                height: 60,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(endCalls, 1);
    final opacity = tester.widget<Opacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('reduced-child')),
        matching: find.byType(Opacity),
      ).first,
    );
    expect(opacity.opacity, 0.0);

    await tester.pump(const Duration(seconds: 1));
    expect(endCalls, 1);
  });

  testWidgets('toggling reduced motion mid-fall finishes cleanly once', (
    tester,
  ) async {
    var endCalls = 0;
    Widget build(bool disable) => MediaQuery(
      data: MediaQueryData(disableAnimations: disable),
      child: MaterialApp(
        home: Scaffold(
          body: FallingSectionLeaf(
            falling: true,
            onEnd: () => endCalls++,
            child: const SizedBox(width: 80, height: 60),
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(false));
    await tester.pump(const Duration(milliseconds: 200));
    expect(endCalls, 0);

    await tester.pumpWidget(build(true));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(endCalls, 1);
  });

  testWidgets('disposing mid-animation cancels cleanly without calling onEnd', (
    tester,
  ) async {
    var endCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FallingSectionLeaf(
            falling: true,
            onEnd: () => endCalls++,
            child: const SizedBox(width: 80, height: 60),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    expect(endCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('null onEnd completes without throwing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FallingSectionLeaf(
            falling: true,
            onEnd: null,
            child: SizedBox(width: 80, height: 60),
          ),
        ),
      ),
    );
    await tester.pump(FallingSectionLeaf.duration);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
