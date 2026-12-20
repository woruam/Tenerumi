import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/layer_contents/XppTexImage.dart';
import 'package:xournalpp/layer_contents/XppText.dart';
import 'package:xournalpp/src/HexColor.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/document_limits.dart';

Uint8List _gzipXml(String xml) =>
    Uint8List.fromList(GZipEncoder().encode(utf8.encode(xml)));

Future<XppFile> _open(Uint8List bytes, {String? path}) =>
    XppFile.fromFilePickerCross(
      FilePickerCross(bytes, path: path),
      null,
      (_) async => throw StateError('No external callbacks'),
    );

int _doubleBits(double value) {
  final list = Float64List(1)..[0] = value;
  return list.buffer.asUint64List()[0];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parseAsciiDouble matches double.tryParse bit-for-bit', () {
    const cases = <String>[
      '0',
      '-0',
      '-0.0',
      '+0.0',
      '1',
      '-1',
      '+42',
      '.5',
      '-.25',
      '+.75',
      '12.',
      '-12.',
      '0.000000001',
      '0.0000000001',
      '123.456789',
      '-99999.999999',
      '123456789012345',
      '1234567890123456',
      '0000000000000000012.5',
      '3.141592653589793',
      '1.5e-3',
      '-2.25E+4',
      'NaN',
      'Infinity',
      '-Infinity',
      '',
      '-',
      '+',
      '.',
      '-.',
      '1.2.3',
      'abc',
      '12a',
    ];
    for (final raw in cases) {
      final padded = '  $raw  ';
      final actual = parseAsciiDouble(padded, 2, 2 + raw.length);
      final expected = double.tryParse(raw);
      if (expected == null) {
        expect(actual, isNull, reason: 'input="$raw"');
      } else {
        expect(actual, isNotNull, reason: 'input="$raw"');
        if (expected.isNaN) {
          expect(actual!.isNaN, isTrue, reason: 'input="$raw"');
        } else {
          expect(
            _doubleBits(actual!),
            _doubleBits(expected),
            reason: 'input="$raw" actual=$actual expected=$expected',
          );
        }
      }
    }
  });

  test('HexColor fast path matches RGB/RGBA hex and rejects invalid input', () {
    expect(HexColor('#000000FF').toARGB32(), 0xFF000000);
    expect(HexColor('#f44336ff').toARGB32(), 0xFFF44336);
    expect(HexColor('#1E3A8A').toARGB32(), 0xFF1E3A8A);
    expect(HexColor('dc2626').toARGB32(), 0xFFDC2626);
    expect(HexColor('DC262680').toARGB32(), 0x80DC2626);
    expect(HexColor('#AaBbCcDd').toARGB32(), 0xDDAABBCC);
    expect(() => HexColor('#ZZZZZZ'), throwsFormatException);
  });

  test('StrokeErasure.decode handles valid, unicode, and malformed inputs', () {
    expect(StrokeErasure.decode(null), isEmpty);
    expect(StrokeErasure.decode(''), isEmpty);
    expect(StrokeErasure.decode('  \t\r\n '), isEmpty);
    expect(StrokeErasure.decode('\u00a0'), isEmpty);

    final parsed = StrokeErasure.decode('1 2 3 4 5; 10.5\t-2.25 11 0 1.25');
    expect(parsed, hasLength(2));
    expect(parsed[0].start, const Offset(1, 2));
    expect(parsed[0].end, const Offset(3, 4));
    expect(parsed[0].radius, 5);
    expect(parsed[1].start, const Offset(10.5, -2.25));
    expect(parsed[1].end, const Offset(11, 0));
    expect(parsed[1].radius, 1.25);

    final unicode = StrokeErasure.decode('1\u00a02\u00a03\u00a04\u00a05');
    expect(unicode, hasLength(1));
    expect(unicode.single.radius, 5);

    for (final bad in [
      '1 2 3 4 5;',
      ';1 2 3 4 5',
      '1 2 3 4',
      '1 2 3 4 5 6',
      '1 2 3 4 0',
      '1 2 3 4 -1',
      '1 2 NaN 4 1',
      '1 2 Infinity 4 1',
    ]) {
      expect(
        () => StrokeErasure.decode(bad),
        throwsFormatException,
        reason: 'input="$bad"',
      );
    }
  });

  test('streaming parser preserves warnings, audio, flashcards, CDATA and self-closing tags', () async {
    final audioBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    final cropBytes = Uint8List.fromList([9, 8, 7]);
    final validCard = jsonEncode({
      'id': 'card-1',
      'front': {'text': 'Q', 'page': 0, 'image': base64Encode(cropBytes)},
      'back': {'text': 'A', 'page': 0},
    });
    final xml =
        '<xournal fileversion="3" unknown-root="1">'
        '<title>ignored</title>'
        '<future-root/>'
        '<preview/>'
        '<osipp-audio id="rec1" duration-ms="1000">${base64Encode(audioBytes)}</osipp-audio>'
        '<osipp-audio id="rec1" duration-ms="1000">${base64Encode(audioBytes)}</osipp-audio>'
        '<osipp-flashcard>$validCard</osipp-flashcard>'
        '<osipp-flashcard>{broken</osipp-flashcard>'
        '<osipp-flashcard>[1,2,3]</osipp-flashcard>'
        '<page width="200" height="300">'
        '<background type="solid" style="graph" color="#112233"/>'
        '<background type="solid" style="plain" color="#ffffff"/>'
        '<extra-page-child/>'
        '<layer name="L1" osipp-visible="false" osipp-locked="true">'
        '<stroke tool="pen" color="#000000ff" width="2" osipp-audio-id="rec1" '
        'osipp-audio-start="0" osipp-audio-end="100" osipp-audio-times="10 50">'
        '<![CDATA[1 2]]> 3 4</stroke>'
        '<stroke tool="pen" color="#000000ff" width="2" osipp-audio-id="rec1">1 2 3 4</stroke>'
        '<text color="#ff0000ff" size="12" font="Sans" x="1" y="2"><![CDATA[hi]]> there</text>'
        '<text color="#000000ff" size="12" font="Sans" x="3" y="4"/>'
        '<image left="0" top="0" right="10" bottom="10">AQID</image>'
        '<teximage text="x" color="#000000ff" left="0" top="0" right="0" bottom="0"/>'
        '<foreign:stroke foo="1"/>'
        '<unknown-item bar="1"/>'
        '</layer>'
        '<layer/>'
        '</page>'
        '<page width="100" height="100"/>'
        '</xournal>';

    final bytes = _gzipXml(xml);
    final file = await _open(bytes, path: 'stream.xopp');

    expect(file.originHash, sha256.convert(bytes).toString());
    expect(file.pages, hasLength(2));
    expect(file.pages!.first.background, isA<XppBackgroundSolidGraph>());
    expect(file.pages!.first.layers, hasLength(2));
    expect(file.pages!.first.layers!.first.visible, isFalse);
    expect(file.pages!.first.layers!.first.locked, isTrue);
    expect(file.pages!.first.layers!.last.content, isEmpty);
    expect(file.pages!.last.layers, hasLength(1));

    final items = file.pages!.first.layers!.first.content!;
    expect(items, hasLength(6));
    final firstStroke = items[0] as XppStroke;
    expect(firstStroke.audioLink, isNotNull);
    expect(firstStroke.audioLink!.samples, [10, 50]);
    expect((items[1] as XppStroke).audioLink, isNull);
    expect((items[2] as XppText).text, 'hi there');
    expect((items[3] as XppText).text, '');
    expect((items[4] as XppImage).data, [1, 2, 3]);
    expect((items[5] as XppTexImage).bottomRight, const Offset(10, 24));

    expect(file.recordings.keys, ['rec1']);
    expect(file.recordings['rec1']!.bytes, audioBytes);
    expect(file.flashcards.keys, ['card-1']);
    expect(file.flashcards['card-1']!.front.image, cropBytes);

    expect(
      file.importWarnings,
      containsAll([
        'Attributi non supportati in xournal',
        'Versione Xournal non supportata: 3',
        'Elemento non supportato: future-root',
        'Elemento della pagina non supportato: extra-page-child',
        'Contenuto del livello non supportato: unknown-item',
        'Audio recuperato solo parzialmente',
        'Flashcard recuperate solo parzialmente: salvare una copia',
      ]),
    );
  });

  test('parallel hash matches SHA-256 and invalid large files reject cleanly', () async {
    final rng = math.Random(7);
    final payload = Uint8List.fromList(
      List.generate(1200 * 1024, (_) => rng.nextInt(256)),
    );
    final xml =
        '<xournal fileversion="4">'
        '<pdf-attachment name="big.pdf">${base64Encode(payload)}</pdf-attachment>'
        '<page width="595" height="842"><background type="pdf" filename="big.pdf" pageno="1"/><layer/></page>'
        '</xournal>';
    final gz = _gzipXml(xml);
    expect(gz.length, greaterThanOrEqualTo(1024 * 1024));

    final file = await _open(gz, path: 'big.xopp');
    expect(file.originHash, sha256.convert(gz).toString());
    expect(file.pdfAttachments['big.pdf'], payload);

    // Corrupt large gzip must fail cleanly without unhandled async hash errors.
    final corrupt = Uint8List.fromList(gz);
    corrupt[corrupt.length - 4] ^= 0xff;
    await expectLater(
      () => _open(corrupt, path: 'corrupt.xopp'),
      throwsA(anything),
    );
  });

  test(
    '17 dicembre.xopp opens read-only with exact hash and numeric parity',
    () async {
      final fixture = File('17 dicembre.xopp');
      expect(fixture.existsSync(), isTrue);
      final raw = fixture.readAsBytesSync();
      final opened = await _open(raw, path: fixture.path);

      expect(opened.originHash, sha256.convert(raw).toString());
      expect(opened.pages, hasLength(6));
      expect(opened.importedPoints, 51716);
      expect(opened.importWarnings, isEmpty);

      // Verify every single coordinate & width token matches double.tryParse bit-for-bit.
      final xml = utf8.decode(GZipDecoder().decodeBytes(raw));
      final strokes = RegExp(
        r'<stroke\b[^>]*\swidth="([^"]+)"[^>]*>([^<]+)</stroke>',
      ).allMatches(xml);
      var checked = 0;
      for (final s in strokes) {
        for (final group in [s.group(1)!, s.group(2)!]) {
          for (final numMatch in RegExp(r'\S+').allMatches(group)) {
            final t = numMatch.group(0)!;
            final a = parseAsciiDouble(t, 0, t.length)!;
            final b = double.tryParse(t)!;
            expect(_doubleBits(a), _doubleBits(b), reason: 'token="$t"');
            checked++;
          }
        }
      }
      expect(checked, 152940);
    },
  );
}
