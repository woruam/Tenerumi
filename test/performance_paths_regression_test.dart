import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/compat/pdf_staging_io.dart' as pdf_stage;
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/document_export.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/recent_documents.dart';

import 'document_storage_test.dart' show TestDocumentsProvider;

class _CountingSnapshotXppFile extends XppFile {
  _CountingSnapshotXppFile({
    required super.title,
    super.pages,
    super.sourcePath,
    super.originHash,
  });

  int snapshotCalls = 0;

  @override
  XppFile snapshot() {
    snapshotCalls++;
    return super.snapshot();
  }
}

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

  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  testWidgets(
    'OpenPage opens content URI directly without redundant exists check',
    (tester) async {
      const channel = MethodChannel('online.xournal.mobile/documents');
      const uri = 'content://provider/doc/note.xopp';
      final note = XppFile.empty(title: 'Nota remota')..tag = 'Appunti';
      final noteBytes = (await tester.runAsync(() => note.toUint8ListAsync()))!;
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        if (call.method == 'read') return noteBytes;
        if (call.method == 'exists') return true;
        if (call.method == 'lastModified') return null;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Nota remota',
            'path': uri,
            'tag': 'Appunti',
            'preview': 'valid-skip',
            'modifiedAt': '2026-12-19T10:00:00Z',
          },
        ]),
      });

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      calls.clear();

      await tester.tap(find.text('Nota remota'));
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.byType(WorkspacePage).evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      expect(find.byType(WorkspacePage), findsOneWidget);
      expect(calls, contains('read'));
      expect(calls, isNot(contains('exists')));
    },
  );

  testWidgets(
    'OpenPage still reports physicalFileNotFound when content URI is missing',
    (tester) async {
      const channel = MethodChannel('online.xournal.mobile/documents');
      const uri = 'content://provider/doc/missing.xopp';
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        if (call.method == 'read') {
          throw PlatformException(code: 'document_access', message: 'Missing');
        }
        if (call.method == 'exists') return false;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Mancante',
            'path': uri,
            'tag': 'Appunti',
            'modifiedAt': '2026-12-19T10:00:00Z',
          },
        ]),
      });

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mancante'));
      await tester.pumpAndSettle();

      expect(find.byType(WorkspacePage), findsNothing);
      expect(find.text('Impossibile trovare il file fisico!'), findsOneWidget);
      expect(calls, containsAllInOrder(['read', 'exists']));
    },
  );

  test(
    'ASCII and Unicode whitespace token scanning match RegExp semantics',
    () async {
      const xml =
          '<xournal fileversion="4"><page width="100" height="100">'
          '<background type="solid" style="plain" color="white"/><layer>'
          '<stroke tool="pen" color="#000000ff" width="2\u00a03\t4">'
          ' 1\t2\n3\r\n4\u00a05  6 </stroke>'
          '</layer></page></xournal>';
      final parsed = await XppFile.fromFilePickerCross(
        FilePickerCross(
          Uint8List.fromList(GZipEncoder().encode(utf8.encode(xml))),
        ),
        null,
        (_) async => throw StateError('missing'),
      );
      final stroke =
          parsed.pages!.single.layers!.single.content!.single as XppStroke;
      expect(stroke.points!.map((p) => p.width), [2, 3, 4]);
      expect(stroke.points!.map((p) => (p.x, p.y)), [(1, 2), (3, 4), (5, 6)]);

      // Non-whitespace ASCII control characters must NOT be split as spaces.
      const invalidCtrlXml =
          '<xournal fileversion="4"><page width="100" height="100">'
          '<background type="solid" style="plain" color="white"/><layer>'
          '<stroke tool="pen" color="#000000ff" width="2">1\x1f2 3 4</stroke>'
          '</layer></page></xournal>';
      await expectLater(
        XppFile.fromFilePickerCross(
          FilePickerCross(
            Uint8List.fromList(
              GZipEncoder().encode(utf8.encode(invalidCtrlXml)),
            ),
          ),
          null,
          (_) async => throw StateError('missing'),
        ),
        throwsFormatException,
      );
    },
  );

  test('hasDocumentPreview fast-rejects empty and transparent placeholder', () {
    expect(hasDocumentPreview(null), isFalse);
    expect(hasDocumentPreview(''), isFalse);
    expect(hasDocumentPreview(base64Encode(kTransparentImage)), isFalse);
  });

  testWidgets(
    'clean save fast path skips snapshot and redundant exists checks',
    (tester) async {
      const channel = MethodChannel('online.xournal.mobile/documents');
      const uri = 'content://provider/doc/clean.xopp';
      final base = XppFile.empty(title: 'Pulita');
      final bytes = (await tester.runAsync(() => base.toUint8ListAsync()))!;
      final hash = sha256.convert(bytes).toString();
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        if (call.method == 'exists') return true;
        if (call.method == 'hash') return hash;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      final doc = _CountingSnapshotXppFile(
        title: 'Pulita',
        pages: base.pages,
        sourcePath: uri,
        originHash: hash,
      );
      final ctrl = CanvasController(autosaveEnabled: false)..init(doc);
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      final context = tester.element(find.byType(SizedBox).first);

      final ok = await tester.runAsync(() => ctrl.saveFile(context));
      expect(ok, isTrue);
      expect(doc.snapshotCalls, 0);
      expect(calls, ['exists', 'hash']);
    },
  );

  testWidgets(
    'clean save falls back to snapshot and resaves when local file was deleted',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('osipp-clean-missing-'),
      ))!;
      final prevProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevProvider;
        await tester.runAsync(() => dir.delete(recursive: true));
      });

      final path = '${dir.path}/deleted.xopp';
      final base = XppFile.empty(title: 'Eliminata');
      final bytes = (await tester.runAsync(() => base.toUint8ListAsync()))!;
      final doc = _CountingSnapshotXppFile(
        title: 'Eliminata',
        pages: base.pages,
        sourcePath: path,
        originHash: sha256.convert(bytes).toString(),
      );
      final ctrl = CanvasController(autosaveEnabled: false)..init(doc);
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      final context = tester.element(find.byType(SizedBox).first);

      final ok = await tester.runAsync(() => ctrl.saveFile(context));
      expect(ok, isTrue);
      expect(doc.snapshotCalls, 1);
      expect(await tester.runAsync(() => File(path).exists()), isTrue);
    },
  );

  test(
    'AutosaveStore.checkpointBytesWithHash returns verified hash for xopp blob',
    () async {
      final dir = await Directory.systemTemp.createTemp('osipp-ckpt-hash-');
      final prevProvider = PathProviderPlatform.instance;
      final prevInMemory = CriticalData.inMemoryForTests;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      CriticalData.inMemoryForTests = true;
      CriticalData.resetTestQueue();
      AutosaveStore.resetTestQueue();
      try {
        final file = XppFile.empty(title: 'Checkpoint')
          ..modifiedAt = DateTime.utc(2026, 12, 19, 12, 0, 0);
        final bytes = await file.toUint8ListAsync();
        final savedHash = await AutosaveStore.saveWithHash(file, bytes);
        final loaded = await AutosaveStore.checkpointBytesWithHash(
          file.recoveryKey,
          file.modifiedAt,
        );
        expect(loaded, isNotNull);
        expect(loaded!.bytes, bytes);
        expect(loaded.hash, savedHash);
      } finally {
        CriticalData.inMemoryForTests = prevInMemory;
        PathProviderPlatform.instance = prevProvider;
        await dir.delete(recursive: true);
      }
    },
  );

  test('binary OSP1 PDF staging round-trips Float64List, validates corruption and enforces quota', () async {
    final dir = await Directory.systemTemp.createTemp('osipp-osp1-');
    final prevProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
    try {
      final session = await pdf_stage.createPdfStagingSession();
      final png = Uint8List.fromList([
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
        1,
        2,
        3,
      ]);
      final key = sha256.convert(png).toString();
      final ink = Float64List.fromList([1.5, 2.5, 3.0, 4.5, 5.5, 3.0]);
      final cuts = Float64List.fromList([2.0, 3.0, 4.0, 5.0, 1.25]);
      final emptyInk = Float64List(0);
      final emptyCuts = Float64List(0);
      // Large stroke payload (> 256 KiB batch size) exercises multi-batch
      // asynchronous writes cleanly.
      final bigInk = Float64List(40000 * 3);
      for (var i = 0; i < bigInk.length; i++) {
        bigInk[i] = i * 0.25;
      }
      final entry = await pdf_stage.stagePdfPage(session.root, 0, {
        'width': 100.0,
        'height': 200.0,
        'parts': [
          <String, Object>{'png': png, 'imageKey': key},
          <String, Object>{
            'ink': ink,
            'cuts': cuts,
            'color': 0xff000000,
            'opacity': 1.0,
          },
          <String, Object>{
            'ink': emptyInk,
            'cuts': emptyCuts,
            'color': 0xff000000,
            'opacity': 1.0,
          },
          <String, Object>{
            'ink': bigInk,
            'cuts': emptyCuts,
            'color': 0xff000000,
            'opacity': 1.0,
          },
        ],
      }, session: session);
      final decoded = pdf_stage.readPdfPage(entry);
      final parts = decoded['parts'] as List<Map<String, Object>>;
      expect(parts[0]['imageKey'], key);
      expect(parts[1]['ink'], ink);
      expect(parts[1]['cuts'], cuts);
      expect(parts[2]['ink'], emptyInk);
      expect(parts[2]['cuts'], emptyCuts);
      expect(parts[3]['ink'], bigInk);
      expect(parts[3]['cuts'], emptyCuts);

      // Corrupt magic must be rejected.
      final badFile = File('${session.root}/bad.bin');
      await badFile.writeAsBytes(Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 0]));
      expect(
        () => pdf_stage.readPdfPage({'path': badFile.path}),
        throwsFormatException,
      );

      // Quota enforcement must throw when exceeding 1 GiB.
      final full = pdf_stage.PdfStagingSession(
        session.root,
        1024 * 1024 * 1024,
      );
      expect(() => full.reserve(1), throwsStateError);

      await pdf_stage.disposePdfStaging(session.root);
    } finally {
      PathProviderPlatform.instance = prevProvider;
      await dir.delete(recursive: true);
    }
  });

  test('PDF export emits vector round-cap strokes for uniform ink and fill for variable ink', () async {
    final file = XppFile.empty(title: 'Vector Ink');
    final layer = file.pages!.first.layers!.first;
    layer.content!.addAll([
      // Uniform pen stroke
      XppStrokePen(
        color: Colors.black,
        points: [
          XppStrokePoint(x: 10, y: 10, width: 2),
          XppStrokePoint(x: 60, y: 10, width: 2),
          XppStrokePoint(x: 60, y: 40, width: 2),
        ],
      ),
      // Single-point dot
      XppStrokePen(
        color: Colors.red,
        points: [XppStrokePoint(x: 20, y: 50, width: 2)],
      ),
      // Variable-pressure stroke
      XppStrokePen(
        color: Colors.blue,
        points: [
          XppStrokePoint(x: 10, y: 70, width: 1),
          XppStrokePoint(x: 80, y: 70, width: 6),
        ],
      ),
      // Uniform highlighter with overlapping erasure
      XppStrokeHighlight(
          color: Colors.yellow,
          points: [
            XppStrokePoint(x: 10, y: 90, width: 12),
            XppStrokePoint(x: 90, y: 90, width: 12),
          ],
        )
        ..erasures = [
          StrokeErasure(const Offset(40, 85), const Offset(50, 95), 5),
        ],
    ]);

    final dir = await Directory.systemTemp.createTemp('osipp-pdf-ink-');
    final prevProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
    try {
      final bytes = await buildNotesPdf(
        file,
        loadBackground: (_, _, _) async => null,
      );
      expect(latin1.decode(bytes), startsWith('%PDF-'));
      // Decompress PDF content streams to verify vector operators.
      final text = latin1.decode(bytes);
      expect(text, isNot(contains('/Subtype /Image')));
      final streamMatches = RegExp(r'stream\r?\n([\s\S]*?)\r?\nendstream')
          .allMatches(text);
      final buffer = StringBuffer();
      for (final match in streamMatches) {
        final raw = Uint8List.fromList(latin1.encode(match.group(1)!));
        try {
          buffer.writeln(latin1.decode(ZLibDecoder().decodeBytes(raw)));
        } catch (_) {
          buffer.writeln(match.group(1)!);
        }
      }
      final content = buffer.toString();
      expect(content, contains('1 J')); // round line cap
      expect(content, contains('1 j')); // round line join
      expect(content, contains(' S ')); // uniform stroked path
      expect(content, contains(' f ')); // variable-pressure / dot fill
      expect(content, contains('W* n')); // erasure clip
    } finally {
      PathProviderPlatform.instance = prevProvider;
      await dir.delete(recursive: true);
    }
  });
}
