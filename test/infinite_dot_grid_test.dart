import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/XppPageSize.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/widgets/infinite_canvas.dart';

const _step = 24.0;
Future<FilePickerCross> _noFile(String? _) async => throw StateError('missing');

typedef _Call = ({
  Offset offset,
  Float32List points,
  Color color,
  StrokeCap cap,
  double width,
});

class _SpyCanvas implements Canvas {
  final _stack = <Offset>[];
  final calls = <_Call>[];
  Offset _offset = Offset.zero;
  int circles = 0, lines = 0;
  Color? bg;

  bool get balanced => _stack.isEmpty && _offset == Offset.zero;
  int get totalPoints => calls.fold(0, (s, c) => s + c.points.length ~/ 2);
  List<Offset> get dots => [
    for (final c in calls)
      for (var i = 0; i < c.points.length; i += 2)
        Offset(c.offset.dx + c.points[i], c.offset.dy + c.points[i + 1]),
  ];

  @override
  void save() => _stack.add(_offset);
  @override
  void translate(double dx, double dy) =>
      _offset = Offset(_offset.dx + dx, _offset.dy + dy);
  @override
  void restore() => _offset = _stack.removeLast();
  @override
  void drawColor(Color color, BlendMode blendMode) => bg ??= color;
  @override
  void drawCircle(Offset c, double r, Paint p) => circles++;
  @override
  void drawLine(Offset p1, Offset p2, Paint p) => lines++;
  @override
  void drawRawPoints(ui.PointMode mode, Float32List pts, Paint p) {
    expect(mode, ui.PointMode.points);
    calls.add((
      offset: _offset,
      points: pts,
      color: p.color,
      cap: p.strokeCap,
      width: p.strokeWidth,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

List<Offset> _expectedDots(Offset origin, Size size) => [
  for (var y = (-origin.dy) % _step; y < size.height; y += _step)
    for (var x = (-origin.dx) % _step; x < size.width; x += _step) Offset(x, y),
];

void _expectDots(List<Offset> actual, List<Offset> expected) {
  expect(actual.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i].dx, closeTo(expected[i].dx, 1e-3));
    expect(actual[i].dy, closeTo(expected[i].dy, 1e-3));
  }
}

Future<CustomPaint> _pump(
  WidgetTester t,
  CanvasController c,
  TransformationController m,
  Size v,
) async {
  await t.pumpWidget(
    MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: v,
          child: InfiniteCanvas(canvas: c, transform: m),
        ),
      ),
    ),
  );
  await t.pump();
  return t
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .firstWhere((w) => w.painter != null);
}

_SpyCanvas _paint(CustomPaint cp, [Size? size]) {
  final spy = _SpyCanvas();
  cp.painter!.paint(spy, size ?? cp.size);
  expect(spy.balanced, isTrue);
  return spy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'dotted variants align, support negative pan, edges and reuse buffer',
    (t) async {
      final variants = [
        (
          (XppPageSize s) => XppBackgroundSolidDot(size: s),
          Colors.white,
          const Color(0xffdbe1ea),
        ),
        (
          (XppPageSize s) => XppBackgroundNothingLight(size: s),
          Colors.white,
          const Color(0xffdbe1ea),
        ),
        (
          (XppPageSize s) => XppBackgroundNothingDark(size: s),
          const Color(0xff161616),
          Colors.white12,
        ),
      ];
      const origins = [
        Offset.zero,
        Offset(10.5, 14.25),
        Offset(-50, -37.5),
        Offset(-48, 24),
      ];
      ByteBuffer? shared;
      for (final (bgFn, bgColor, dotColor) in variants) {
        final ctrl = CanvasController(autosaveEnabled: false)
          ..init(
            XppFile.empty(
              pageSize: XppPageSize(width: 240, height: 192),
              template: bgFn,
            ),
          );
        final m = TransformationController();
        try {
          for (final o in origins) {
            m.value = Matrix4.identity()..translate(-o.dx, -o.dy);
            final cp = await _pump(t, ctrl, m, const Size(240, 192));
            final spy = _paint(cp);
            final expected = _expectedDots(m.toScene(Offset.zero), cp.size);
            expect(spy.bg?.toARGB32(), bgColor.toARGB32());
            expect(spy.circles, 0);
            expect(spy.calls.length, expected.map((p) => p.dy).toSet().length);
            shared ??= spy.calls.first.points.buffer;
            for (final c in spy.calls) {
              expect(c.cap, StrokeCap.round);
              expect(c.width, closeTo(1.6, 1e-6));
              expect(c.color.toARGB32(), dotColor.toARGB32());
              expect(c.points.buffer == shared, isTrue);
            }
            _expectDots(spy.dots, expected);
          }
          m.value = Matrix4.identity();
          final cp = await _pump(t, ctrl, m, const Size(24, 24));
          expect(_paint(cp, Size.zero).calls, isEmpty);
          _expectDots(_paint(cp, const Size(24, 24)).dots, const [Offset.zero]);
        } finally {
          await t.pumpWidget(const SizedBox());
          ctrl.dispose();
          m.dispose();
        }
      }
    },
  );

  testWidgets(
    'zoom 0.1 reduces calls, chunks >4096 cols, zoom 10 aligns, graph uses lines',
    (t) async {
      final ctrl = CanvasController(autosaveEnabled: false)
        ..init(
          XppFile.empty(
            pageSize: XppPageSize(width: 1000, height: 800),
            template: (s) => XppBackgroundSolidDot(size: s),
          ),
        );
      final m = TransformationController();
      try {
        m.value = Matrix4.identity()..scale(0.1);
        final outCp = await _pump(t, ctrl, m, const Size(1000, 800));
        final out = _paint(outCp);
        final cols = (outCp.size.width / _step).ceil(),
            rows = (outCp.size.height / _step).ceil();
        expect(out.circles, 0);
        expect(out.totalPoints, cols * rows);
        expect(out.calls.length, rows);
        expect(out.calls.length, lessThan(out.totalPoints ~/ 100));
        expect(out.dots.first, Offset.zero);
        expect(out.dots.last.dx, closeTo((cols - 1) * _step, 1e-2));
        expect(out.dots.last.dy, closeTo((rows - 1) * _step, 1e-2));
        final buf = out.calls.first.points.buffer;
        for (final c in out.calls) {
          expect(c.points.buffer == buf, isTrue);
          expect(c.width, closeTo(1.6, 1e-6));
        }
        final wide = _paint(outCp, const Size(100000, 48));
        expect(wide.calls.length, 4);
        expect(wide.totalPoints, 4167 * 2);
        expect(wide.dots.last, const Offset(4166 * _step, _step));
        for (final c in wide.calls) {
          expect(c.points.buffer == buf, isTrue);
        }
        for (final (o, exp) in [
          (Offset.zero, const [Offset.zero]),
          (const Offset(5, 5), const [Offset(19, 19)]),
          (const Offset(2, 2), const <Offset>[]),
        ]) {
          m.value = Matrix4.identity()
            ..translate(-o.dx * 10, -o.dy * 10)
            ..scale(10.0);
          _expectDots(
            _paint(await _pump(t, ctrl, m, const Size(200, 200))).dots,
            exp,
          );
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        ctrl.dispose();
        m.dispose();
      }
      final graph = CanvasController(autosaveEnabled: false)
        ..init(
          XppFile.empty(
            pageSize: XppPageSize(width: 240, height: 192),
            template: (s) => XppBackgroundSolidGraph(size: s),
          ),
        );
      final gm = TransformationController();
      try {
        final spy = _paint(await _pump(t, graph, gm, const Size(240, 192)));
        expect(spy.calls, isEmpty);
        expect(spy.lines, greaterThan(0));
      } finally {
        await t.pumpWidget(const SizedBox());
        graph.dispose();
        gm.dispose();
      }
    },
  );

  test(
    'legacy gzipped infinite dotted XOPP roundtrip preserves strokes',
    () async {
      const xml = '''<?xml version="1.0" standalone="no"?>
<xournal creator="Xournal++ 1.1.0" fileversion="4">
  <title>Legacy</title>
  <page width="595.28" height="841.89" osipp-infinite="true">
    <background type="solid" style="dotted" color="white"/>
    <layer name="Layer 1">
      <stroke tool="pen" color="black" width="2.5">12 24 48 48 72 96</stroke>
      <stroke tool="highlighter" color="blue" width="6">10 10 40 20</stroke>
    </layer>
  </page>
</xournal>''';
      final raw = Uint8List.fromList(
        GZipEncoder().encodeBytes(utf8.encode(xml)),
      );
      final opened = await XppFile.fromFilePickerCross(
        FilePickerCross(raw, path: 'legacy.xopp'),
        null,
        _noFile,
      );
      expect(opened.importWarnings, isEmpty);
      final p1 = opened.pages!.single;
      expect(p1.infinite, isTrue);
      expect(p1.background, isA<XppBackgroundSolidDot>());
      final s1 = p1.layers!.single.content!.cast<XppStroke>();
      expect(s1.map((s) => s.tool), [
        XppStrokeTool.PEN,
        XppStrokeTool.HIGHLIGHTER,
      ]);
      expect(s1[0].color!.toARGB32(), Colors.black.toARGB32());
      expect(s1[1].color!.toARGB32(), Colors.blue.toARGB32());

      final saved = await opened.toUint8ListAsync();
      final savedXml = utf8.decode(GZipDecoder().decodeBytes(saved));
      expect(
        savedXml,
        allOf(
          contains('osipp-infinite="true"'),
          contains('style="dotted"'),
          contains('<stroke'),
        ),
      );
      final reopened = await XppFile.fromFilePickerCross(
        FilePickerCross(saved, path: 'legacy.xopp'),
        null,
        _noFile,
      );
      expect(reopened.importWarnings, isEmpty);
      final p2 = reopened.pages!.single;
      expect(p2.infinite, isTrue);
      expect(p2.background, isA<XppBackgroundSolidDot>());
      expect((p2.pageSize!.width, p2.pageSize!.height), (595.28, 841.89));
      final s2 = p2.layers!.single.content!.cast<XppStroke>();
      expect(s2.length, s1.length);
      for (var i = 0; i < s1.length; i++) {
        expect(
          (s2[i].tool, s2[i].color!.toARGB32()),
          (s1[i].tool, s1[i].color!.toARGB32()),
        );
        expect(
          s2[i].points!.map((p) => (p.x, p.y, p.width)).toList(),
          s1[i].points!.map((p) => (p.x, p.y, p.width)).toList(),
        );
      }
    },
  );
}
