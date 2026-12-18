import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/XppLayer.dart';
import 'package:xournalpp/src/XppPage.dart';
import 'package:xournalpp/src/eraser_spatial_index.dart';

XppStroke _lineStroke(
  double x1,
  double y1,
  double x2,
  double y2, {
  double width = 2.0,
  XppStrokeTool tool = XppStrokeTool.PEN,
  bool widthIsDiameter = true,
}) => XppStroke.byTool(
  tool: tool,
  widthIsDiameter: widthIsDiameter,
  color: Colors.black,
  points: [
    XppStrokePoint(x: x1, y: y1, width: width),
    XppStrokePoint(x: x2, y: y2, width: width),
  ],
);

List<int> _linearCandidates(List<XppContent?> contents, Rect query) {
  final expected = <int>[];
  for (var i = contents.length - 1; i >= 0; i--) {
    final item = contents[i];
    if (item is! XppStroke) continue;
    final points = item.points;
    if (points == null || points.isEmpty) continue;
    final bounds = item.bounds();
    if (bounds != null && bounds.overlaps(query)) {
      expected.add(i);
    }
  }
  return expected;
}

CanvasController _makeController(List<XppPage> pages) {
  return CanvasController(autosaveEnabled: false)..file = XppFile(pages: pages);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('query matches linear scan across cells, negative coords, and oversized strokes', () {
    final contents = <XppContent?>[
      for (var row = -5; row < 5; row++)
        for (var col = -5; col < 5; col++)
          _lineStroke(
            col * 80.0 - 10.0,
            row * 80.0 - 10.0,
            col * 80.0 + 75.0,
            row * 80.0 + 15.0,
          ),
      // Oversized stroke spanning far more than maxCellsPerItem.
      _lineStroke(-1000, -1000, 1000, 1000, width: 4),
      // Empty stroke and non-stroke should be ignored.
      XppStrokePen(points: [], color: Colors.black),
      XppImage(
        data: Uint8List.fromList([0]),
        topLeft: const Offset(0, 0),
        bottomRight: const Offset(50, 50),
      ),
      null,
      // Non-finite stroke bounds should not crash and stay linear-equivalent.
      _lineStroke(double.nan, 0, 10, 10),
    ];

    final index = EraserSpatialIndex.build(
      pageIndex: 0,
      contents: contents,
      revision: 0,
    );
    expect(index.oversizedCount, greaterThanOrEqualTo(2));

    for (final query in const [
      Rect.fromLTRB(-130, -90, -50, 20),
      Rect.fromLTRB(0, 0, 64, 64),
      Rect.fromLTRB(64, 64, 128, 128),
      Rect.fromLTRB(-400, -400, -390, -390),
      Rect.fromLTRB(5000, 5000, 5010, 5010),
    ]) {
      final actual = index.queryCandidates(query);
      expect(actual, isNotNull);
      expect(actual!.toSet().length, actual.length);
      expect(actual, _linearCandidates(contents, query));
      expect(index.debugLastUsedFallback, isFalse);
    }
  });

  test('reduces candidates on dense layer and falls back on huge or non-finite queries', () {
    final contents = <XppContent?>[
      for (var i = 0; i < 400; i++)
        _lineStroke(
          (i % 20) * 100.0,
          (i ~/ 20) * 100.0,
          (i % 20) * 100.0 + 20.0,
          (i ~/ 20) * 100.0 + 10.0,
        ),
    ];

    final index = EraserSpatialIndex.build(
      pageIndex: 0,
      contents: contents,
      revision: 0,
    );

    final smallHits = index.queryCandidates(const Rect.fromLTRB(0, 0, 30, 20));
    expect(smallHits, isNotNull);
    expect(
      smallHits,
      _linearCandidates(contents, const Rect.fromLTRB(0, 0, 30, 20)),
    );
    expect(index.debugLastRawCandidates, lessThan(20));

    expect(
      index.queryCandidates(const Rect.fromLTRB(-5000, -5000, 5000, 5000)),
      isNull,
    );
    expect(index.debugLastUsedFallback, isTrue);

    expect(
      index.queryCandidates(const Rect.fromLTRB(double.nan, 0, 10, 10)),
      isNull,
    );
    expect(index.debugLastUsedFallback, isTrue);
  });

  test('lazy gesture index, 1:1 replacement, single undo, and cleanup', () {
    final contents = <XppContent?>[
      for (var i = 0; i < 120; i++)
        _lineStroke(i * 15.0, 0, i * 15.0 + 8.0, 20.0),
    ];
    final controller = _makeController([
      XppPage(layers: [XppLayer(content: contents)]),
    ]);
    final originalPoints = [
      for (final item in contents) (item! as XppStroke).points,
    ];
    var notifications = 0;
    controller.addListener(() => notifications++);

    // Small layers or inactive gesture must not retain an index.
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(4, 10),
      radius: 5,
    );
    expect(controller.debugEraserIndex, isNull);

    controller.undo();
    notifications = 0;

    controller.beginEraserGesture();
    // Lazy: not built before the first filterEraser call.
    expect(controller.debugEraserIndex, isNull);

    final layerContents = controller.activeLayer(0).content!;
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(4, 10),
      previousCoordinates: const Offset(0, 10),
      radius: 5,
    );
    final firstIndex = controller.debugEraserIndex;
    expect(firstIndex, isNotNull);
    expect(controller.undoStack.length, 1);
    expect(controller.hasUnsavedChanges, isTrue);
    expect(notifications, greaterThan(0));

    // Second move reuses the same index and preserves points identity & order.
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(34, 10),
      previousCoordinates: const Offset(4, 10),
      radius: 5,
    );
    expect(identical(controller.debugEraserIndex, firstIndex), isTrue);
    expect(controller.undoStack.length, 1);
    expect(layerContents.length, originalPoints.length);
    for (var i = 0; i < originalPoints.length; i++) {
      expect(
        identical((layerContents[i]! as XppStroke).points, originalPoints[i]),
        isTrue,
      );
    }
    expect((layerContents[0]! as XppStroke).erasures, isNotEmpty);
    expect((layerContents[2]! as XppStroke).erasures, isNotEmpty);

    // Undo restores strokes and invalidates the index.
    controller.undo();
    expect(controller.debugEraserIndex, isNull);
    expect(
      (controller.activeLayer(0).content![0]! as XppStroke).erasures,
      isEmpty,
    );

    controller.beginEraserGesture();
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(4, 10),
      radius: 5,
    );
    expect(controller.debugEraserIndex, isNotNull);
    controller.endEraserGesture();
    expect(controller.debugEraserIndex, isNull);

    controller.beginEraserGesture();
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(4, 10),
      radius: 5,
    );
    expect(controller.debugEraserIndex, isNotNull);
    controller.dispose();
    expect(controller.debugEraserIndex, isNull);
  });

  test('invalidates on page change, list replacement, length, external revision, and removal', () {
    List<XppContent?> makeDense() => <XppContent?>[
      for (var i = 0; i < 80; i++)
        _lineStroke(i * 10.0, 0, i * 10.0 + 5.0, 10.0),
    ];

    final controller = _makeController([
      XppPage(layers: [XppLayer(content: makeDense())]),
      XppPage(layers: [XppLayer(content: makeDense())]),
    ]);
    controller.beginEraserGesture();

    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(2, 5),
      radius: 4,
    );
    final idx1 = controller.debugEraserIndex;
    expect(idx1, isNotNull);

    // External revision bump invalidates and rebuilds lazily.
    controller.hasUnsavedChanges = true;
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(2, 5),
      radius: 4,
    );
    final idx2 = controller.debugEraserIndex;
    expect(idx2, isNotNull);
    expect(identical(idx1, idx2), isFalse);

    // List length change without revision bump invalidates.
    controller.activeLayer(0).content!.add(_lineStroke(900, 0, 910, 10));
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(2, 5),
      radius: 4,
    );
    final idx3 = controller.debugEraserIndex;
    expect(idx3, isNotNull);
    expect(identical(idx2, idx3), isFalse);

    // List instance replacement invalidates.
    controller.activeLayer(0).content = makeDense();
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(2, 5),
      radius: 4,
    );
    final idx4 = controller.debugEraserIndex;
    expect(idx4, isNotNull);
    expect(identical(idx3, idx4), isFalse);

    // Page change invalidates.
    controller.filterEraser(
      pageIndex: 1,
      coordinates: const Offset(2, 5),
      radius: 4,
    );
    final idx5 = controller.debugEraserIndex;
    expect(idx5, isNotNull);
    expect(identical(idx4, idx5), isFalse);

    // Removal clears the index immediately.
    controller.removeLastContent(1);
    expect(controller.debugEraserIndex, isNull);

    controller.endEraserGesture();
  });

  test('respects tool and widthIsDiameter bounds when strokes share points and preserves stroke/non-stroke erasing', () {
    final flat = XppStroke.byTool(
      tool: XppStrokeTool.PEN,
      widthIsDiameter: true,
      color: Colors.black,
      points: [XppStrokePoint(x: 100, y: 100, width: 1.0)],
    );
    // Legacy pen at width 1.0 has radius 1.45 vs flat radius 0.5.
    final legacy = flat.copyWithSharedPoints()..widthIsDiameter = false;
    final image = XppImage(
      data: Uint8List.fromList([0]),
      topLeft: const Offset(200, 200),
      bottomRight: const Offset(240, 240),
    );
    expect(identical(flat.points, legacy.points), isTrue);

    final controller = _makeController([
      XppPage(
        layers: [
          XppLayer(content: [legacy, flat, image]),
        ],
      ),
    ]);

    // Pixel mode skips non-stroke objects and uses distinct bounds per stroke.
    controller.beginEraserGesture();
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(97.9, 100),
      radius: 1.0,
    );
    controller.endEraserGesture();

    final content = controller.activeLayer(0).content!;
    expect((content[0]! as XppStroke).erasures, isNotEmpty);
    expect((content[1]! as XppStroke).erasures, isEmpty);
    expect(content.length, 3);

    // Stroke mode preserves whole-object deletion for non-stroke content.
    controller.eraserMode = EraserMode.stroke;
    controller.beginEraserGesture();
    controller.filterEraser(
      pageIndex: 0,
      coordinates: const Offset(220, 220),
      radius: 4.0,
    );
    controller.endEraserGesture();

    expect(controller.activeLayer(0).content!.length, 2);
    expect(controller.activeLayer(0).content!.whereType<XppImage>(), isEmpty);
  });

  test('filterEraser indexed matches linear scan across passes, overlaps, and negative coords', () {
    List<XppContent?> makeContents() => <XppContent?>[
      for (var row = -4; row < 4; row++)
        for (var col = -4; col < 4; col++)
          _lineStroke(
            col * 64.0 - 12.0,
            row * 64.0 - 8.0,
            col * 64.0 + 48.0,
            row * 64.0 + 28.0,
            width: (row + col).isEven ? 2.0 : 4.0,
            tool: (row + col) % 3 == 0
                ? XppStrokeTool.HIGHLIGHTER
                : XppStrokeTool.PEN,
            widthIsDiameter: row.isEven,
          ),
      for (var i = 0; i < 12; i++)
        _lineStroke(
          -80.0 + i * 6.0,
          -40.0 + (i % 3) * 12.0,
          80.0 - i * 5.0,
          50.0 - (i % 4) * 10.0,
          width: 3.0,
          widthIsDiameter: i.isEven,
        ),
      _lineStroke(-900, -900, 900, 900, width: 4),
      XppStrokePen(points: [], color: Colors.black),
      XppImage(
        data: Uint8List.fromList([0]),
        topLeft: const Offset(-20, -20),
        bottomRight: const Offset(20, 20),
      ),
      null,
    ];

    final indexed = _makeController([
      XppPage(layers: [XppLayer(content: makeContents())]),
    ]);
    final linear = _makeController([
      XppPage(layers: [XppLayer(content: makeContents())]),
    ]);
    indexed.beginEraserGesture();

    const passes = <(Offset?, Offset, double)>[
      (Offset(-140, -72), Offset(-52, -16), 6),
      (Offset(-25, -20), Offset(40, 22), 5),
      (Offset(40, 22), Offset(-25, -20), 4),
      (null, Offset(-64, 0), 7),
      (Offset(58, -4), Offset(132, 68), 8),
      (null, Offset(-500, -500), 10),
    ];

    for (final (prev, curr, radius) in passes) {
      indexed.filterEraser(
        pageIndex: 0,
        previousCoordinates: prev,
        coordinates: curr,
        radius: radius,
      );
      linear.filterEraser(
        pageIndex: 0,
        previousCoordinates: prev,
        coordinates: curr,
        radius: radius,
      );
    }

    expect(indexed.debugEraserIndex, isNotNull);
    expect(indexed.debugEraserIndex!.debugLastUsedFallback, isFalse);
    expect(linear.debugEraserIndex, isNull);
    indexed.endEraserGesture();

    final indexedXml = [
      for (final item in indexed.activeLayer(0).content!)
        item?.toXmlElement().toXmlString(),
    ];
    final linearXml = [
      for (final item in linear.activeLayer(0).content!)
        item?.toXmlElement().toXmlString(),
    ];
    expect(
      indexed
          .activeLayer(0)
          .content!
          .any((item) => item is XppStroke && item.erasures.isNotEmpty),
      isTrue,
    );
    expect(indexedXml, linearXml);
  });
}
