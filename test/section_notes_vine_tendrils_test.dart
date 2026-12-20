import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final font in {
      'Inter': 'fonts/Inter/Inter-Variable.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
    }.entries) {
      await (FontLoader(font.key)..addFont(rootBundle.load(font.value))).load();
    }
  });
}

List<Map<String, dynamic>> _sampleEntries(int count) {
  final base = DateTime.utc(2026, 12, 15, 10, 0);
  return <Map<String, dynamic>>[
    for (int i = 0; i < count; i++)
      <String, dynamic>{
        'name': 'Appunto ${i + 1}',
        'tag': 'Matematica',
        'path': '/virtual/note_$i.xopp',
        'modifiedAt': base.subtract(Duration(days: i)).toIso8601String(),
      },
  ];
}

Future<void> _saveScreenshotIfRequested(
  WidgetTester tester,
  GlobalKey repaintKey,
  String name, {
  double pixelRatio = 3.0,
}) async {
  final prefix = Platform.environment['SECTION_NOTES_VINE_SHOT_PREFIX'];
  if (prefix == null || prefix.isEmpty) return;
  final boundary =
      repaintKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final ui.Image image = (await tester.runAsync<ui.Image>(
    () => boundary.toImage(pixelRatio: pixelRatio),
  ))!;
  final ByteData? byteData = await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  image.dispose();
  if (byteData == null) {
    throw StateError('Failed to encode screenshot $name');
  }
  final outFile = File('build/${prefix}_$name.png');
  await tester.runAsync(() async {
    await outFile.parent.create(recursive: true);
    await outFile.writeAsBytes(byteData.buffer.asUint8List());
  });
}

Future<ui.Image> _captureImage(
  WidgetTester tester,
  GlobalKey repaintKey, {
  double pixelRatio = 3.0,
}) async {
  final boundary =
      repaintKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
  return (await tester.runAsync<ui.Image>(
    () => boundary.toImage(pixelRatio: pixelRatio),
  ))!;
}

double _stemCenterXWide(double docY) {
  const double gutterWidth = 104.0;
  const double rowExtent = 84.0;
  const double baseX = gutterWidth * 0.34;
  const double amp1 = 11.0;
  const double amp2 = 3.2;
  final double period = math.max(150.0, rowExtent * 2.15);
  final double phase = (docY / period) * math.pi * 2.0;
  return baseX +
      amp1 * math.sin(phase - 0.55) +
      amp2 * math.sin(phase * 1.9 + 0.8);
}

/// Samples the peak color distance from [background] along the bottom curl
/// centerline (past the stem join) to catch beaded/dotted cap-overlap spikes.
Future<({double minDist, double maxStepDelta})> _measureBottomCurlSmoothness(
  WidgetTester tester,
  ui.Image image, {
  required int itemCount,
  required double pixelRatio,
  required Color background,
}) async {
  final data = (await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  ))!;
  final bytes = data.buffer.asUint8List();
  final int width = image.width;
  final int height = image.height;

  final double anchorY = 10.0 + itemCount * 84.0 + 6.0;
  final double anchorX = _stemCenterXWide(anchorY);
  final Path curl = Path()
    ..moveTo(anchorX, anchorY)
    ..cubicTo(
      anchorX + 10.0,
      anchorY - 14.0,
      anchorX + 34.0,
      anchorY - 18.0,
      anchorX + 38.0,
      anchorY + 2.0,
    )
    ..cubicTo(
      anchorX + 41.0,
      anchorY + 14.0,
      anchorX + 26.0,
      anchorY + 22.0,
      anchorX + 18.0,
      anchorY + 13.0,
    )
    ..cubicTo(
      anchorX + 12.0,
      anchorY + 6.0,
      anchorX + 18.0,
      anchorY - 4.0,
      anchorX + 26.0,
      anchorY - 2.0,
    );

  final metric = curl.computeMetrics().first;
  final bgR = background.r * 255.0;
  final bgG = background.g * 255.0;
  final bgB = background.b * 255.0;

  double colorDist(int x, int y) {
    final idx = (y * width + x) * 4;
    final dr = bytes[idx] - bgR;
    final dg = bytes[idx + 1] - bgG;
    final db = bytes[idx + 2] - bgB;
    return math.sqrt(dr * dr + dg * dg + db * db);
  }

  final List<double> samples = <double>[];
  const int count = 90;
  for (int i = 0; i <= count; i++) {
    final double t = 0.14 + (0.80 * i / count);
    final tangent = metric.getTangentForOffset(metric.length * t)!;
    final int cx = (tangent.position.dx * pixelRatio).round();
    final int cy = (tangent.position.dy * pixelRatio).round();
    double peak = 0.0;
    for (int dy = -2; dy <= 2; dy++) {
      for (int dx = -2; dx <= 2; dx++) {
        final int x = cx + dx;
        final int y = cy + dy;
        if (x < 0 || x >= width || y < 0 || y >= height) continue;
        peak = math.max(peak, colorDist(x, y));
      }
    }
    samples.add(peak);
  }

  double minDist = double.infinity;
  double maxStepDelta = 0.0;
  for (int i = 0; i < samples.length; i++) {
    minDist = math.min(minDist, samples[i]);
    if (i > 0) {
      maxStepDelta = math.max(maxStepDelta, (samples[i] - samples[i - 1]).abs());
    }
  }
  return (minDist: minDist, maxStepDelta: maxStepDelta);
}

void main() {
  test('section_notes_list painter does not split tendrils with extractPath', () {
    final source = File('lib/widgets/section_notes_list.dart').readAsStringSync();
    expect(source.contains('extractPath('), isFalse);
  });

  testWidgets(
    'renders smooth continuous tendrils across themes, sizes, empty state, and scroll',
    (tester) async {
      await _loadFonts(tester);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = <({
        String name,
        Size size,
        Brightness brightness,
        int count,
        bool scrollToBottom,
      })>[
        (
          name: 'narrow_light_top',
          size: const Size(390, 620),
          brightness: Brightness.light,
          count: 4,
          scrollToBottom: false,
        ),
        (
          name: 'narrow_dark_top',
          size: const Size(390, 620),
          brightness: Brightness.dark,
          count: 4,
          scrollToBottom: false,
        ),
        (
          name: 'wide_light_top',
          size: const Size(760, 620),
          brightness: Brightness.light,
          count: 4,
          scrollToBottom: false,
        ),
        (
          name: 'wide_dark_top',
          size: const Size(760, 620),
          brightness: Brightness.dark,
          count: 4,
          scrollToBottom: false,
        ),
        (
          name: 'narrow_light_scrolled',
          size: const Size(390, 520),
          brightness: Brightness.light,
          count: 14,
          scrollToBottom: true,
        ),
        (
          name: 'narrow_dark_scrolled',
          size: const Size(390, 520),
          brightness: Brightness.dark,
          count: 14,
          scrollToBottom: true,
        ),
        (
          name: 'wide_light_empty',
          size: const Size(720, 480),
          brightness: Brightness.light,
          count: 0,
          scrollToBottom: false,
        ),
      ];

      for (final s in scenarios) {
        tester.view.physicalSize = s.size;
        tester.view.devicePixelRatio = 1.0;

        final palette = BotanicalPalette.forBrightness(s.brightness);
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: palette.toThemeData(),
            home: Scaffold(
              backgroundColor: palette.background,
              body: RepaintBoundary(
                key: key,
                child: ColoredBox(
                  color: palette.background,
                  child: SectionNotesList(
                    entries: _sampleEntries(s.count),
                    fallbackIcon: Icons.description_outlined,
                    onTapEntry: (_) {},
                    emptyState: const Center(child: Text('Nessun documento')),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        if (s.scrollToBottom) {
          final scrollable = find.byType(Scrollable).first;
          final state = tester.state<ScrollableState>(scrollable);
          state.position.jumpTo(state.position.maxScrollExtent);
          await tester.pumpAndSettle();
        }

        await _saveScreenshotIfRequested(tester, key, s.name);

        if (s.name == 'wide_light_top' || s.name == 'wide_dark_top') {
          final image = await _captureImage(tester, key);
          final metrics = await _measureBottomCurlSmoothness(
            tester,
            image,
            itemCount: s.count,
            pixelRatio: 3.0,
            background: palette.background,
          );
          image.dispose();
          expect(metrics.minDist, greaterThan(15.0), reason: s.name);
          expect(metrics.maxStepDelta, lessThan(18.0), reason: s.name);
        }

        expect(tester.takeException(), isNull, reason: s.name);
      }
    },
  );

  testWidgets(
    'handles live resize and theme switches without errors',
    (tester) async {
      await _loadFonts(tester);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;

      final entries = _sampleEntries(8);
      for (final state in const [
        (Size(320, 640), Brightness.light),
        (Size(760, 640), Brightness.dark),
        (Size(390, 844), Brightness.dark),
        (Size(640, 900), Brightness.light),
      ]) {
        tester.view.physicalSize = state.$1;
        final palette = BotanicalPalette.forBrightness(state.$2);
        await tester.pumpWidget(
          MaterialApp(
            theme: palette.toThemeData(),
            home: Scaffold(
              body: SectionNotesList(
                entries: entries,
                fallbackIcon: Icons.description_outlined,
                onTapEntry: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'preserves descending date ordering, tap, long-press, and scrolling behavior',
    (tester) async {
      await _loadFonts(tester);
      tester.view.physicalSize = const Size(420, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = <Map<String, dynamic>>[
        {
          'name': 'Vecchia',
          'tag': 'Studio',
          'path': '/a.xopp',
          'modifiedAt': '2026-01-01T10:00:00Z',
        },
        {
          'name': 'Nuovissima',
          'tag': 'Studio',
          'path': '/b.xopp',
          'modifiedAt': '2026-12-01T10:00:00Z',
        },
        {
          'name': 'Media',
          'tag': 'Studio',
          'path': '/c.xopp',
          'modifiedAt': '2026-06-01T10:00:00Z',
        },
        for (int i = 0; i < 12; i++)
          {
            'name': 'Archivio $i',
            'tag': 'Studio',
            'path': '/arch_$i.xopp',
            'modifiedAt': DateTime.utc(2025, 12, 31 - i).toIso8601String(),
          },
      ];

      Map<String, dynamic>? tapped;
      Map<String, dynamic>? longPressed;

      await tester.pumpWidget(
        MaterialApp(
          theme: BotanicalPalette.light.toThemeData(),
          home: Scaffold(
            body: SectionNotesList(
              entries: entries,
              fallbackIcon: Icons.description_outlined,
              onTapEntry: (e) => tapped = e,
              onLongPressEntry: (e) => longPressed = e,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify newest-first visual ordering.
      final yNewest = tester.getTopLeft(find.text('Nuovissima')).dy;
      final yMiddle = tester.getTopLeft(find.text('Media')).dy;
      final yOld = tester.getTopLeft(find.text('Vecchia')).dy;
      expect(yNewest, lessThan(yMiddle));
      expect(yMiddle, lessThan(yOld));

      await tester.tap(find.text('Nuovissima'));
      expect(tapped?['path'], '/b.xopp');

      await tester.longPress(find.text('Media'));
      expect(longPressed?['path'], '/c.xopp');

      // Scroll to bottom and back to top cleanly.
      final scrollable = find.byType(Scrollable).first;
      final state = tester.state<ScrollableState>(scrollable);
      state.position.jumpTo(state.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Archivio 11'), findsOneWidget);

      state.position.jumpTo(0.0);
      await tester.pumpAndSettle();
      expect(find.text('Nuovissima'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
