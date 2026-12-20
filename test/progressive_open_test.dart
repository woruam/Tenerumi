import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/document_limits.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/src/workspace_session.dart';
import 'package:xournalpp/src/xpp_base64_extract.dart';
import 'package:xournalpp/widgets/PointerListener.dart';
import 'package:xournalpp/widgets/progressive_document_page.dart';

import 'document_storage_test.dart' show TestDocumentsProvider;

Uint8List _gzipXml(String xml) =>
    Uint8List.fromList(GZipEncoder().encode(utf8.encode(xml)));

Widget _localizedApp({required ThemeController theme, required Widget home}) {
  return ChangeNotifierProvider<ThemeController>.value(
    value: theme,
    child: MaterialApp(
      locale: const Locale('it'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('decodeStrictBase64Slice', () {
    test('matches base64Decode across paddings and outer whitespace', () {
      final rng = math.Random(123);
      for (final length in [0, 1, 2, 3, 4, 17, 100, 1025]) {
        final raw = Uint8List.fromList(
          List.generate(length, (_) => rng.nextInt(256)),
        );
        final encoded = ' \t\r\n${base64Encode(raw)} \n ';
        final bytes = Uint8List.fromList(utf8.encode(encoded));
        final decoded = decodeStrictBase64Slice(bytes, 0, bytes.length);
        expect(decoded, raw, reason: 'length=$length');
      }
    });

    test(
      'rejects invalid chars, interior whitespace, bad length and pad bits',
      () {
        for (final invalid in [
          'AQID!',
          'AQ ID',
          'AQ\nID',
          'AQI',
          'AQ<D',
          'AQ&D',
          'AQ=D',
          'AB==', // non-zero trailing pad bits for 2-pad
          'AAB=', // non-zero trailing pad bits for 1-pad
          'A===',
          '====',
        ]) {
          final bytes = Uint8List.fromList(utf8.encode(invalid));
          expect(
            decodeStrictBase64Slice(bytes, 0, bytes.length),
            isNull,
            reason: 'invalid="$invalid"',
          );
        }
      },
    );
  });

  group('tryExtractLargeBase64FromXml', () {
    test('extracts large pdf-attachment, osipp-audio and image preserving exact quotas', () async {
      final rng = math.Random(99);
      final pdf = Uint8List.fromList(
        List.generate(180 * 1024, (_) => rng.nextInt(256)),
      );
      final audio = Uint8List.fromList(
        List.generate(60 * 1024, (_) => rng.nextInt(256)),
      );
      final image = Uint8List.fromList(
        List.generate(60 * 1024, (_) => rng.nextInt(256)),
      );

      final xml =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<xournal fileversion="4">'
          '<title>T</title>'
          '<pdf-attachment name="slides.pdf">${base64Encode(pdf)}</pdf-attachment>'
          '<osipp-audio id="rec1" duration-ms="2000">${base64Encode(audio)}</osipp-audio>'
          '<page width="595" height="842">'
          '<background type="pdf" filename="slides.pdf" pageno="1"/>'
          '<layer>'
          '<image left="0" top="0" right="10" bottom="10">${base64Encode(image)}</image>'
          '</layer>'
          '</page>'
          '</xournal>';
      final gz = _gzipXml(xml);
      final rawXmlBytes = Uint8List.fromList(utf8.encode(xml));
      final budget = DocumentImportBudget(DocumentLimits.standard);
      final extracted = tryExtractLargeBase64FromXml(
        rawXmlBytes,
        DocumentLimits.standard,
        budget,
      );
      expect(extracted, isNotNull);
      expect(extracted!.pdfAttachments[0], pdf);
      expect(extracted.audioEntries[0]?.bytes, audio);
      expect(extracted.images[0], image);
      expect(extracted.strippedXmlBytes.length, lessThan(2048));

      final opened = await XppFile.fromFilePickerCross(
        FilePickerCross(gz, path: 'mixed.xopp'),
        null,
        (_) async => throw StateError('No external callbacks'),
      );
      expect(opened.originHash, sha256.convert(gz).toString());
      expect(opened.pdfAttachments['slides.pdf'], pdf);
      expect(opened.recordings['rec1']?.bytes, audio);
      final imgItem =
          opened.pages!.single.layers!.single.content!.single as XppImage;
      expect(imgItem.data, image);
      expect(opened.importedXmlBytes, rawXmlBytes.length);
      expect(
        opened.importedMediaBytes,
        pdf.length + audio.length + image.length,
      );
      expect(opened.importWarnings, isEmpty);

      // Verify SWAR '<' scanner across unaligned Uint8List.sublistView offsets.
      final padded = Uint8List(rawXmlBytes.length + 7);
      for (var shift = 1; shift <= 3; shift++) {
        padded.setRange(shift, shift + rawXmlBytes.length, rawXmlBytes);
        final view = Uint8List.sublistView(
          padded,
          shift,
          shift + rawXmlBytes.length,
        );
        final unaligned = tryExtractLargeBase64FromXml(
          view,
          DocumentLimits.standard,
          DocumentImportBudget(DocumentLimits.standard),
        );
        expect(unaligned, isNotNull, reason: 'shift=$shift');
        expect(unaligned!.pdfAttachments[0], pdf, reason: 'shift=$shift');
        expect(unaligned.images[0], image, reason: 'shift=$shift');
      }
    });

    test('bails out cleanly for DOCTYPE, comments, CDATA, corrupt pdf/image and preserves optional audio warnings', () async {
      final bigValid = base64Encode(
        Uint8List.fromList(List.filled(140 * 1024, 7)),
      );
      final bigInvalid = '!' * (40 * 1024);
      final limits = DocumentLimits.standard;

      // DOCTYPE must bail out and still be rejected by validatedEvents.
      final doctypeXml =
          '<!DOCTYPE xournal><xournal fileversion="4">'
          '<pdf-attachment name="a.pdf">$bigValid</pdf-attachment>'
          '<page width="100" height="100"><layer/></page></xournal>';
      expect(
        tryExtractLargeBase64FromXml(
          Uint8List.fromList(utf8.encode(doctypeXml)),
          limits,
          DocumentImportBudget(limits),
        ),
        isNull,
      );
      await expectLater(
        () => XppFile.fromFilePickerCross(
          FilePickerCross(_gzipXml(doctypeXml)),
          null,
          (_) async => throw StateError('no'),
        ),
        throwsFormatException,
      );

      // Comments / CDATA bail out cleanly.
      final commentXml =
          '<xournal fileversion="4"><!-- comment -->'
          '<pdf-attachment name="a.pdf">$bigValid</pdf-attachment>'
          '<page width="100" height="100"><layer/></page></xournal>';
      expect(
        tryExtractLargeBase64FromXml(
          Uint8List.fromList(utf8.encode(commentXml)),
          limits,
          DocumentImportBudget(limits),
        ),
        isNull,
      );

      // Corrupt large pdf-attachment must still throw FormatException.
      final badPdfXml =
          '<xournal fileversion="4">'
          '<pdf-attachment name="a.pdf">$bigValid</pdf-attachment>'
          '<pdf-attachment name="b.pdf">$bigInvalid</pdf-attachment>'
          '<page width="100" height="100"><layer/></page></xournal>';
      await expectLater(
        () => XppFile.fromFilePickerCross(
          FilePickerCross(_gzipXml(badPdfXml)),
          null,
          (_) async => throw StateError('no'),
        ),
        throwsFormatException,
      );

      // Corrupt optional large osipp-audio must still emit partial-audio warning
      // without losing the document or its valid PDF attachment.
      final badAudioXml =
          '<xournal fileversion="4">'
          '<pdf-attachment name="a.pdf">$bigValid</pdf-attachment>'
          '<osipp-audio id="bad" duration-ms="1000">$bigInvalid</osipp-audio>'
          '<page width="100" height="100"><layer/></page></xournal>';
      final recovered = await XppFile.fromFilePickerCross(
        FilePickerCross(_gzipXml(badAudioXml)),
        null,
        (_) async => throw StateError('no'),
      );
      expect(recovered.pdfAttachments['a.pdf'], hasLength(140 * 1024));
      expect(recovered.recordings, isEmpty);
      expect(
        recovered.importWarnings,
        contains('Audio recuperato solo parzialmente'),
      );

      // Duplicate pdf-attachment names must still throw even when extracted.
      final dupXml =
          '<xournal fileversion="4">'
          '<pdf-attachment name="dup.pdf">$bigValid</pdf-attachment>'
          '<pdf-attachment name="dup.pdf">$bigValid</pdf-attachment>'
          '<page width="100" height="100"><layer/></page></xournal>';
      await expectLater(
        () => XppFile.fromFilePickerCross(
          FilePickerCross(_gzipXml(dupXml)),
          null,
          (_) async => throw StateError('no'),
        ),
        throwsFormatException,
      );
    });

    test('namespaced pdf-attachment does not shift ordinal of plain pdf-attachment', () async {
      final pdfBytes = Uint8List.fromList(List.filled(140 * 1024, 3));
      final xml =
          '<xournal fileversion="4">'
          '<ns:pdf-attachment name="ignored.pdf">${base64Encode(Uint8List(4))}</ns:pdf-attachment>'
          '<pdf-attachment name="real.pdf">${base64Encode(pdfBytes)}</pdf-attachment>'
          '<page width="100" height="100"><background type="pdf" filename="real.pdf" pageno="1"/><layer/></page>'
          '</xournal>';
      expect(
        tryExtractLargeBase64FromXml(
          Uint8List.fromList(utf8.encode(xml)),
          DocumentLimits.standard,
          DocumentImportBudget(DocumentLimits.standard),
        ),
        isNull,
      );
      final opened = await XppFile.fromFilePickerCross(
        FilePickerCross(_gzipXml(xml)),
        null,
        (_) async => throw StateError('no'),
      );
      expect(opened.pdfAttachments['real.pdf'], pdfBytes);
    });

    test('namespaced page or layer bails out cleanly with exact image parity', () async {
      final img1 = Uint8List.fromList(List.filled(60 * 1024, 11));
      final img2 = Uint8List.fromList(List.filled(60 * 1024, 22));
      final xml =
          '<xournal fileversion="4">'
          '<ns:page width="200" height="300"><ns:layer>'
          '<image left="0" top="0" right="10" bottom="10">${base64Encode(img1)}</image>'
          '</ns:layer></ns:page>'
          '<page width="200" height="300"><layer>'
          '<image left="0" top="0" right="10" bottom="10">${base64Encode(img2)}</image>'
          '</layer></page>'
          '</xournal>';
      expect(
        tryExtractLargeBase64FromXml(
          Uint8List.fromList(utf8.encode(xml)),
          DocumentLimits.standard,
          DocumentImportBudget(DocumentLimits.standard),
        ),
        isNull,
      );
      final opened = await XppFile.fromFilePickerCross(
        FilePickerCross(_gzipXml(xml)),
        null,
        (_) async => throw StateError('no'),
      );
      expect(opened.pages, hasLength(2));
      expect(
        (opened.pages![0].layers!.single.content!.single as XppImage).data,
        img1,
      );
      expect(
        (opened.pages![1].layers!.single.content!.single as XppImage).data,
        img2,
      );
    });
  });

  group('FilePickerCross.fromInternalPathWithHash', () {
    test('uses readWithHash on Android and skips recomputing digest', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('online.xournal.mobile/documents');
      const uri = 'content://provider/doc/hashed.xopp';
      final note = XppFile.empty(title: 'Hash nativo');
      final bytes = await note.toUint8ListAsync();
      final digest = sha256.convert(bytes).toString();
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'readWithHash') {
              return {'bytes': bytes, 'hash': digest};
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final picked = await FilePickerCross.fromInternalPathWithHash(path: uri);
      expect(calls, ['readWithHash']);
      expect(picked.precomputedHash, digest);
      expect(await picked.contentHashAsync(), digest);

      final parsed = await XppFile.fromFilePickerCross(
        picked,
        null,
        (_) async => throw StateError('no'),
      );
      expect(parsed.originHash, digest);
    });

    test('falls back cleanly to read when readWithHash returns invalid shape or MissingPluginException', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('online.xournal.mobile/documents');
      const uri = 'content://provider/doc/fallback.xopp';
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final calls = <String>[];

      // Case 1: malformed hash
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'readWithHash') {
              return {'bytes': bytes, 'hash': 'not-a-sha256'};
            }
            if (call.method == 'read') return bytes;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      var picked = await FilePickerCross.fromInternalPathWithHash(path: uri);
      expect(calls, ['readWithHash', 'read']);
      expect(picked.precomputedHash, isNull);
      expect(picked.toUint8List(), bytes);

      // Case 2: MissingPluginException
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'readWithHash') {
              throw MissingPluginException('readWithHash not available');
            }
            if (call.method == 'read') return bytes;
            return null;
          });
      picked = await FilePickerCross.fromInternalPathWithHash(path: uri);
      expect(calls, ['readWithHash', 'read']);
      expect(picked.precomputedHash, isNull);
    });

    test('uses readLocalWithHash for Android private notes and falls back to Dart IO', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('online.xournal.mobile/documents');
      const localPath =
          '/data/user/0/online.xournal.mobile/app_flutter/xournalpp/motori.xopp';
      final note = XppFile.empty(title: 'Motori');
      final bytes = await note.toUint8ListAsync();
      final digest = sha256.convert(bytes).toString();
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'readLocalWithHash') {
              expect(call.arguments['path'], localPath);
              return {'bytes': bytes, 'hash': digest};
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final picked = await FilePickerCross.fromInternalPathWithHash(
        path: localPath,
      );
      expect(calls, ['readLocalWithHash']);
      expect(picked.path, localPath);
      expect(picked.precomputedHash, digest);
      expect(picked.toUint8List(), bytes);

      // Non-private paths must never invoke readLocalWithHash.
      calls.clear();
      final dir = await Directory.systemTemp.createTemp('osi-non-priv-');
      addTearDown(() => dir.delete(recursive: true));
      final extPath = '${dir.path}/ext.xopp';
      await File(extPath).writeAsBytes(bytes);
      final externalPicked = await FilePickerCross.fromInternalPathWithHash(
        path: extPath,
      );
      expect(calls, isEmpty);
      expect(externalPicked.precomputedHash, isNull);
      expect(externalPicked.toUint8List(), bytes);

      // When native readLocalWithHash returns null, fall back to Dart readFile
      // (without throwing an unexpected error).
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      await expectLater(
        FilePickerCross.fromInternalPathWithHash(path: localPath),
        throwsA(isA<PathNotFoundException>()),
      );
      expect(calls, ['readLocalWithHash']);
    });
  });

  group('XppFile.openProgressive', () {
    test('emits real page 1 preview and returns exact parity with fromFilePickerCross', () async {
      final raw = File('17 dicembre.xopp').readAsBytesSync();
      final picker = FilePickerCross(raw, path: '17 dicembre.xopp');

      final expected = await XppFile.fromFilePickerCross(
        picker,
        null,
        (_) async => throw StateError('no'),
      );
      final handle = XppFile.openProgressive(picker);
      final preview = await handle.preview;
      final actual = await handle.complete;

      expect(preview, isNotNull);
      expect(preview!.title, '17 dicembre');
      expect(preview.page.layers, isNotEmpty);
      expect(
        preview.page.layers!.first.content!.length,
        expected.pages!.first.layers!.first.content!.length,
      );

      expect(actual.originHash, expected.originHash);
      expect(actual.pages!.length, expected.pages!.length);
      expect(actual.importedPoints, expected.importedPoints);
      expect(actual.importedNodes, expected.importedNodes);
      expect(actual.importedXmlBytes, expected.importedXmlBytes);
      expect(actual.importWarnings, expected.importWarnings);
    });

    test('preserves PDF attachment without double-transferring it in done message', () async {
      final pdf = Uint8List.fromList(List.generate(300 * 1024, (i) => i % 251));
      final strokePts = List.generate(
        400,
        (i) => '${i * 0.5} ${i * 0.25}',
      ).join(' ');
      final page =
          '<page width="595" height="842">'
          '<background type="pdf" filename="slides.pdf" pageno="1"/>'
          '<layer><stroke tool="pen" color="#000000ff" width="2">$strokePts</stroke></layer>'
          '</page>';
      final xml =
          '<xournal fileversion="4">'
          '<pdf-attachment name="slides.pdf">${base64Encode(pdf)}</pdf-attachment>'
          '${List.filled(14, page).join()}'
          '</xournal>';
      final gz = _gzipXml(xml);
      final handle = XppFile.openProgressive(
        FilePickerCross(gz, path: 'slides.xopp'),
      );
      final preview = await handle.preview;
      final complete = await handle.complete;

      expect(preview, isNotNull);
      expect(preview!.attachments['slides.pdf'], pdf);
      expect(complete.pdfAttachments['slides.pdf'], pdf);
      expect(complete.pages, hasLength(14));
      final bg = complete.pages!.first.background as XppBackgroundPdf;
      final fetched = await bg.onUnavailable('slides.pdf');
      expect(fetched.toUint8List(), pdf);
    });

    test('waits for full parse when legacy PDF attachment appears after page 1', () async {
      final pdf = Uint8List.fromList(List.filled(300 * 1024, 5));
      final xml =
          '<xournal fileversion="4">'
          '<page width="595" height="842"><background type="pdf" filename="late.pdf" pageno="1"/><layer/></page>'
          '<page width="595" height="842"><background type="pdf" filename="late.pdf" pageno="1"/><layer/></page>'
          '<pdf-attachment name="late.pdf">${base64Encode(pdf)}</pdf-attachment>'
          '</xournal>';
      final handle = XppFile.openProgressive(
        FilePickerCross(_gzipXml(xml), path: 'legacy.xopp'),
      );
      expect(await handle.preview, isNull);
      final complete = await handle.complete;
      expect(complete.pdfAttachments['late.pdf'], pdf);
    });

    test('rejects late corruption on page 2 cleanly after emitting preview', () async {
      final padStroke = List.generate(
        30000,
        (i) => '${i * 0.01} ${i * 0.02}',
      ).join(' ');
      final xml =
          '<xournal fileversion="4">'
          '<page width="595" height="842"><background type="solid" style="plain" color="#ffffffff"/>'
          '<layer><stroke tool="pen" color="#000000ff" width="2">$padStroke</stroke></layer></page>'
          '<page width="595" height="842"><layer><stroke tool="pen" color="#000000ff" width="2">1 2 3</stroke></layer></page>'
          '</xournal>';
      final handle = XppFile.openProgressive(
        FilePickerCross(_gzipXml(xml), path: 'corrupt_late.xopp'),
      );
      final preview = await handle.preview;
      expect(preview, isNotNull);
      await expectLater(handle.complete, throwsFormatException);
    });

    test('rejects corrupt gzip trailer cleanly', () async {
      final gz = Uint8List.fromList(File('17 dicembre.xopp').readAsBytesSync());
      gz[gz.length - 2] ^= 0xff;
      final handle = XppFile.openProgressive(
        FilePickerCross(gz, path: 'bad_crc.xopp'),
      );
      expect(await handle.preview, isNull);
      await expectLater(handle.complete, throwsA(anything));
    });

    test('cancel aborts cleanly without leaking errors', () async {
      final raw = File('17 dicembre.xopp').readAsBytesSync();
      final handle = XppFile.openProgressive(
        FilePickerCross(raw, path: 'cancel.xopp'),
      );
      handle.cancel();
      expect(handle.isCancelled, isTrue);
      expect(await handle.preview, isNull);
      await expectLater(
        handle.complete,
        throwsA(isA<ProgressiveOpenCancelledException>()),
      );
      // Idempotent second cancel.
      handle.cancel();
    });
  });

  group('ProgressiveDocumentPage & OpenPage safety', () {
    testWidgets(
      'ProgressiveDocumentPage is strictly read-only with no PointerListener or editing/save controls',
      (tester) async {
        final raw = File('17 dicembre.xopp').readAsBytesSync();
        final preview = (await tester.runAsync(() async {
          final handle = XppFile.openProgressive(
            FilePickerCross(raw, path: '17 dicembre.xopp'),
          );
          final first = await handle.preview;
          await handle.complete;
          return first;
        }))!;

        var cancelled = false;
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: ProgressiveDocumentPage(
              preview: preview,
              onCancel: () => cancelled = true,
            ),
          ),
        );
        await tester.pump();

        expect(find.text('17 dicembre'), findsOneWidget);
        expect(find.byType(PointerListener), findsNothing);
        expect(find.byType(WorkspacePage), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back_outlined));
        await tester.pump();
        expect(cancelled, isTrue);
      },
    );

    testWidgets(
      'ProgressiveDocumentPage matches WorkspacePage page geometry with zero vertical shift',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final file = XppFile.empty(title: 'Geometria');
        final preview = XppPagePreview(
          page: file.pages!.single,
          title: 'Geometria',
        );
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: ProgressiveDocumentPage(preview: preview, onCancel: () {}),
          ),
        );
        await tester.pump();
        final previewCardRect = tester.getRect(
          find.byKey(const ValueKey('progressive-preview-page-card')),
        );

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: WorkspacePage(initialFile: file, autosaveEnabled: false),
          ),
        );
        await tester.pumpAndSettle();
        final workspaceCardRect = tester.getRect(find.byType(Card).first);

        expect(previewCardRect.top, closeTo(workspaceCardRect.top, 0.01));
        expect(previewCardRect.left, closeTo(workspaceCardRect.left, 0.01));
        expect(previewCardRect.width, closeTo(workspaceCardRect.width, 0.01));
        expect(previewCardRect.height, closeTo(workspaceCardRect.height, 0.01));
      },
    );

    testWidgets(
      'buildFastDocumentRoute with instantEnter enters immediately and preserves reverse fade',
      (tester) async {
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);
        late PageRoute<void> pushedRoute;

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    pushedRoute = buildFastDocumentRoute<void>(
                      context: context,
                      instantEnter: true,
                      builder: (_) =>
                          const Scaffold(body: Text('Anteprima istantanea')),
                    );
                    Navigator.of(context).push<void>(pushedRoute);
                  },
                  child: const Text('Apri'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Apri'));
        await tester.pump();

        expect(pushedRoute.transitionDuration, Duration.zero);
        expect(
          pushedRoute.reverseTransitionDuration,
          const Duration(milliseconds: 80),
        );
        expect(find.text('Anteprima istantanea'), findsOneWidget);
        final enterFade = tester.widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('Anteprima istantanea'),
                matching: find.byType(FadeTransition),
              )
              .first,
        );
        expect(enterFade.opacity.value, 1.0);

        Navigator.of(tester.element(find.text('Anteprima istantanea'))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final exitFade = tester.widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('Anteprima istantanea'),
                matching: find.byType(FadeTransition),
              )
              .first,
        );
        expect(exitFade.opacity.value, greaterThan(0.0));
        expect(exitFade.opacity.value, lessThan(1.0));
        await tester.pumpAndSettle();
        expect(find.text('Anteprima istantanea'), findsNothing);
      },
    );

    testWidgets(
      'OpenPage replaces partial preview cleanly and never writes recents/session/autosave on late failure',
      (tester) async {
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('osi-prog-open-'),
        ))!;
        final prevProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
        addTearDown(() async {
          PathProviderPlatform.instance = prevProvider;
          await tester.runAsync(() => dir.delete(recursive: true));
        });

        final padStroke = List.generate(
          30000,
          (i) => '${i * 0.01} ${i * 0.02}',
        ).join(' ');
        final corruptXml =
            '<xournal fileversion="4">'
            '<page width="595" height="842"><background type="solid" style="plain" color="#ffffffff"/>'
            '<layer><stroke tool="pen" color="#000000ff" width="2">$padStroke</stroke></layer></page>'
            '<page width="595" height="842"><layer><stroke tool="pen" color="#000000ff" width="2">1 2 3</stroke></layer></page>'
            '</xournal>';
        final badPath = '${dir.path}/corrupt_late.xopp';
        await tester.runAsync(
          () => File(badPath).writeAsBytes(_gzipXml(corruptXml)),
        );

        final initialRecents = [
          {
            'name': 'Late Corrupt',
            'path': badPath,
            'tag': 'Appunti',
            'preview': '',
          },
        ];
        SharedPreferences.setMockInitialValues({
          'app_language': 'it',
          PreferencesKeys.kRecentFiles: jsonEncode(initialRecents),
        });

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-all-notes')));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Late Corrupt'));
        await tester.pump();
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find.byType(SnackBar).evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();

        expect(find.byType(WorkspacePage), findsNothing);
        expect(find.byType(ProgressiveDocumentPage), findsNothing);
        expect(find.byType(OpenPage), findsOneWidget);
        expect(find.text('Errore nella lettura del file.'), findsOneWidget);
        expect(await tester.runAsync(() => WorkspaceSession.restore()), isNull);
        expect(await tester.runAsync(() => AutosaveStore.list()), isEmpty);
        final recents = await tester.runAsync(() => RecentDocuments.list());
        expect(recents, hasLength(1));
        expect(recents!.single['path'], badPath);
      },
    );
  });

  test('benchmark: precomputedHash + byte-level base64 + progressive page 1', () async {
    final raw17 = File('17 dicembre.xopp').readAsBytesSync();
    final xml17 = utf8.decode(gzip.decode(raw17));
    final pageRegex = RegExp(r'<page\b[\s\S]*?</page>');
    final pagesXml = pageRegex
        .allMatches(xml17)
        .map((m) => m.group(0)!)
        .toList();
    final rng = math.Random(42);
    final pdf20 = Uint8List.fromList(
      List.generate(20 * 1024 * 1024, (_) => rng.nextInt(256)),
    );
    final xmlPdf =
        '<xournal fileversion="4"><title>Motori</title><preview/>'
        '<pdf-attachment name="slides.pdf">${base64Encode(pdf20)}</pdf-attachment>'
        '${List.generate(14, (i) => pagesXml[i % pagesXml.length]).join()}'
        '</xournal>';
    final gzPdf = Uint8List.fromList(gzip.encode(utf8.encode(xmlPdf)));
    final digest = sha256.convert(gzPdf).toString();

    final sw = Stopwatch()..start();
    final fullNoHint = await XppFile.fromFilePickerCross(
      FilePickerCross(gzPdf, path: 'motori_20mb.xopp'),
      null,
      (_) async => throw StateError('no'),
    );
    final tNoHint = sw.elapsedMicroseconds / 1000;

    sw.reset();
    final fullWithHash = await XppFile.fromFilePickerCross(
      FilePickerCross(gzPdf, path: 'motori_20mb.xopp', precomputedHash: digest),
      null,
      (_) async => throw StateError('no'),
    );
    final tWithHash = sw.elapsedMicroseconds / 1000;

    sw.reset();
    final prog = XppFile.openProgressive(
      FilePickerCross(gzPdf, path: 'motori_20mb.xopp', precomputedHash: digest),
    );
    final preview = await prog.preview;
    final tPreview = sw.elapsedMicroseconds / 1000;
    final progComplete = await prog.complete;
    final tProgComplete = sw.elapsedMicroseconds / 1000;

    // 14-page ink-only (no PDF)
    final xmlInk14 =
        '<xournal fileversion="4"><title>MotoriInk</title><preview/>'
        '${List.generate(14, (i) => pagesXml[i % pagesXml.length]).join()}'
        '</xournal>';
    final gzInk14 = Uint8List.fromList(gzip.encode(utf8.encode(xmlInk14)));
    sw.reset();
    final inkProg = XppFile.openProgressive(
      FilePickerCross(gzInk14, path: 'motori_ink.xopp'),
    );
    final inkPreview = await inkProg.preview;
    final tInkPreview = sw.elapsedMicroseconds / 1000;
    final inkComplete = await inkProg.complete;
    final tInkComplete = sw.elapsedMicroseconds / 1000;

    // Emit readable benchmark metrics.
    // ignore: avoid_print
    print(
      'BENCH 20MB+14p: noHint=${tNoHint.toStringAsFixed(1)}ms, '
      'withHash=${tWithHash.toStringAsFixed(1)}ms, '
      'progPreview=${tPreview.toStringAsFixed(1)}ms, '
      'progComplete=${tProgComplete.toStringAsFixed(1)}ms | '
      'INK14: preview=${tInkPreview.toStringAsFixed(1)}ms, '
      'complete=${tInkComplete.toStringAsFixed(1)}ms',
    );

    expect(preview, isNotNull);
    expect(inkPreview, isNotNull);
    expect(fullWithHash.originHash, fullNoHint.originHash);
    expect(progComplete.originHash, fullNoHint.originHash);
    expect(progComplete.importedPoints, fullNoHint.importedPoints);
    expect(inkComplete.pages, hasLength(14));
  });

  test('openProgressive with emitPreview: false skips preview while returning complete document', () async {
    final raw17 = File('17 dicembre.xopp').readAsBytesSync();
    final xml17 = utf8.decode(gzip.decode(raw17));
    final pageRegex = RegExp(r'<page\b[\s\S]*?</page>');
    final pagesXml = pageRegex
        .allMatches(xml17)
        .map((m) => m.group(0)!)
        .toList();
    final bigXml =
        '<xournal fileversion="4"><title>NoPreview</title><preview/>'
        '${List.generate(6, (i) => pagesXml[i % pagesXml.length]).join()}'
        '</xournal>';
    expect(utf8.encode(bigXml).length, greaterThan(256 * 1024));
    final gz = Uint8List.fromList(gzip.encode(utf8.encode(bigXml)));

    final handle = XppFile.openProgressive(
      FilePickerCross(gz, path: 'no_preview.xopp'),
      emitPreview: false,
    );
    expect(await handle.preview, isNull);
    final complete = await handle.complete;
    expect(complete.pages, hasLength(6));
    expect(complete.importedPoints, greaterThan(0));
  });
}
