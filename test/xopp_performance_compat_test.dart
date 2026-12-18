import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/layer_contents/XppTexImage.dart';
import 'package:xournalpp/layer_contents/XppText.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/compat/xml_compression_io.dart';

Uint8List _gzipXml(String xml) =>
    Uint8List.fromList(GZipEncoder().encode(utf8.encode(xml)));

Future<XppFile> _openBytes(Uint8List bytes) => XppFile.fromFilePickerCross(
  FilePickerCross(bytes),
  null,
  (_) async => throw StateError('No external attachments'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'streamed XML matches DOM across multiple batches and roundtrips strokes',
    () async {
      const strokeCount = 1900;
      final file = XppFile.empty(title: 'Compat & Batching 中文 🖊️');
      final attachment = Uint8List.fromList(
        List.generate(48 * 1024 + 321, (i) => i % 251),
      );
      file.pdfAttachments['a&b<c>.pdf'] = attachment;

      final content = file.pages!.single.layers!.single.content!;
      const richText = '<a>&b "q" \'a\' &lt; &amp; — 中文 🖊️\nlinea 2';
      content.add(
        XppText(
          text: richText,
          color: Colors.black,
          size: 12,
          fontFamily: 'Sans',
          offset: const Offset(-12.5, 4.25),
        ),
      );
      content.add(
        XppTexImage(
          text: richText,
          color: Colors.blue,
          topLeft: const Offset(-20, -10),
          bottomRight: const Offset(120, 40),
        ),
      );

      for (var i = 0; i < strokeCount; i++) {
        final baseX = -50.0 + (i % 37) * 3.25;
        final baseY = -30.0 + (i % 29) * 2.5;
        final stroke = i.isEven
            ? XppStrokePen(
                color: Colors.black,
                points: [
                  XppStrokePoint(
                    x: baseX,
                    y: baseY,
                    width: 1.0 + (i % 5) * 0.25,
                  ),
                  XppStrokePoint(
                    x: baseX + 4.5,
                    y: baseY - 2.25,
                    width: 2.0 + (i % 3) * 0.5,
                  ),
                  XppStrokePoint(
                    x: baseX - 1.5,
                    y: baseY + 6.75,
                    width: 0.75 + (i % 4) * 0.25,
                  ),
                ],
              )
            : XppStrokeHighlight(
                color: Colors.yellow,
                points: [
                  XppStrokePoint(x: baseX, y: baseY, width: 3.5),
                  XppStrokePoint(x: baseX + 10.0, y: baseY - 5.0, width: 3.5),
                ],
              );
        if (i % 5 == 0) {
          stroke.erasures = [
            StrokeErasure(
              Offset(baseX - 1.0, baseY + 1.0),
              Offset(baseX + 2.0, baseY - 0.5),
              1.25 + (i % 3) * 0.5,
            ),
          ];
        }
        content.add(stroke);
      }

      final domXml = file.toXmlString();
      expect(domXml.length, greaterThan(3 * 64 * 1024));

      final streamedBytes = await file.toUint8ListAsync();
      final streamedXml = utf8.decode(GZipDecoder().decodeBytes(streamedBytes));
      expect(streamedXml, domXml);

      final reopened = await _openBytes(streamedBytes);
      expect(reopened.pdfAttachments['a&b<c>.pdf'], attachment);

      final items = reopened.pages!.single.layers!.single.content!;
      expect(items, hasLength(strokeCount + 2));
      expect((items[0] as XppText).text, richText);
      expect((items[1] as XppTexImage).text, richText);

      // Verify reused parser buffers never leak state across strokes.
      final firstStroke = items[2] as XppStroke;
      final secondStroke = items[3] as XppStroke;
      expect(identical(firstStroke.points, secondStroke.points), isFalse);
      expect(firstStroke.points, hasLength(3));
      expect(secondStroke.points, hasLength(2));
      expect(firstStroke.points!.first.x, -50.0);
      expect(firstStroke.points!.first.y, -30.0);
      expect(firstStroke.erasures, hasLength(1));
      expect(firstStroke.erasures.single.start, const Offset(-51.0, -29.0));
      expect(firstStroke.erasures.single.radius, 1.25);

      final lastIndex = strokeCount - 1;
      final lastBaseX = -50.0 + (lastIndex % 37) * 3.25;
      final lastBaseY = -30.0 + (lastIndex % 29) * 2.5;
      final lastStroke = items.last as XppStroke;
      expect(lastStroke, isA<XppStrokeHighlight>());
      expect(lastStroke.points, hasLength(2));
      expect(lastStroke.points!.first.x, lastBaseX);
      expect(lastStroke.points!.first.y, lastBaseY);
      expect(lastStroke.points!.every((p) => p.width == 3.5), isTrue);
      expect(lastStroke.erasures, isEmpty);

      final roundtrippedBytes = await reopened.toUint8ListAsync();
      final roundtripped = await _openBytes(roundtrippedBytes);
      final roundtrippedItems =
          roundtripped.pages!.single.layers!.single.content!;
      expect((roundtrippedItems[0] as XppText).text, richText);
      expect((roundtrippedItems[1] as XppTexImage).text, richText);
      expect((roundtrippedItems[2] as XppStroke).erasures, hasLength(1));
      expect(roundtrippedItems, hasLength(strokeCount + 2));
    },
  );

  test(
    'compressXml batches empty, small, and oversized UTF-8 parts exactly',
    () {
      final large = 'é中文🖊️' * 15000;
      final parts = <String>[
        '',
        '<root>',
        '',
        '<a>&amp;</a>',
        large,
        '</root>',
      ];
      final compressed = compressXml(parts);
      final decoded = utf8.decode(GZipDecoder().decodeBytes(compressed));
      expect(decoded, parts.join());
    },
  );

  test(
    'invalid strokes, erasures, and teximage bounds remain rejected',
    () async {
      const cases = <String>[
        // Erasure radius below minimum (0.001)
        '<stroke tool="pen" color="#000000ff" width="2" osipp-erasures="1 2 3 4 0.0005">1 2 3 4</stroke>',
        // Erasure radius above maximum (1000)
        '<stroke tool="pen" color="#000000ff" width="2" osipp-erasures="1 2 3 4 1001">1 2 3 4</stroke>',
        // Erasure coordinate out of bounds
        '<stroke tool="pen" color="#000000ff" width="2" osipp-erasures="100001 2 3 4 1">1 2 3 4</stroke>',
        '<stroke tool="pen" color="#000000ff" width="2" osipp-erasures="1 -100001 3 4 1">1 2 3 4</stroke>',
        // Missing stroke width
        '<stroke tool="pen" color="#000000ff" width="  ">1 2 3 4</stroke>',
        // Incomplete point coordinates
        '<stroke tool="pen" color="#000000ff" width="2">1 2 3</stroke>',
        // Too many widths for point count
        '<stroke tool="pen" color="#000000ff" width="1 2 3">1 2</stroke>',
        // Auto-sized teximage overflowing max coordinate
        '<teximage text="x" color="#000000ff" left="99995" top="0" right="0" bottom="0"/>',
      ];

      for (final node in cases) {
        final xml =
            '<xournal fileversion="4"><page width="100" height="100">'
            '<background type="solid" color="#ffffffff" style="plain"/>'
            '<layer>$node</layer></page></xournal>';
        await expectLater(
          () => _openBytes(_gzipXml(xml)),
          throwsA(isA<FormatException>()),
          reason: node,
        );
      }
    },
  );
}
