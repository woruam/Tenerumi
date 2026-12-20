import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/layer_contents/XppText.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/compat/critical_backend_io.dart' as backend;
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/compat/internal_storage_io.dart' as storage;
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/note_audio.dart';
import 'package:xournalpp/src/note_flashcards.dart';
import 'package:xournalpp/src/recent_documents.dart';

class _TestDocs extends PathProviderPlatform {
  _TestDocs(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

Future<FilePickerCross> _unavailable(String? _) async =>
    throw StateError('Missing attachment');

XppFile _singleStrokeNote({String title = 'SingleStroke'}) {
  final file = XppFile.empty(title: title);
  file.pages!.first.layers!.first.content!.add(
    XppStrokePen(
      color: Colors.black,
      points: List.generate(
        20,
        (i) => XppStrokePoint(x: 50.0 + i * 4.0, y: 80.0 + i * 2.0, width: 2.5),
      ),
    ),
  );
  return file;
}

Future<Uint8List> _tinyPng() async {
  final recorder = ui.PictureRecorder();
  Canvas(
    recorder,
  ).drawRect(const Rect.fromLTWH(0, 0, 8, 8), Paint()..color = Colors.green);
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 8);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<Widget> _host() async =>
    const MaterialApp(home: Scaffold(body: SizedBox()));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CriticalData.inMemoryForTests = false;
  });

  tearDown(() async {
    await CriticalData.pendingGarbageCollection;
    CriticalData.resetTestQueue();
  });

  testWidgets('manual save writes a single commit file and clears recovery', (
    tester,
  ) async {
    final tmp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('save-single-commit-'),
    ))!;
    addTearDown(() => tmp.delete(recursive: true));
    final prev = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocs(tmp.path);
    addTearDown(() => PathProviderPlatform.instance = prev);

    await tester.pumpWidget(await _host());
    final context = tester.element(find.byType(SizedBox).first);

    await tester.runAsync(() async {
      // Seed realistic library metadata so commit writes are exercised.
      final seedPng = Uint8List(24 * 1024);
      final recents = <Map<String, dynamic>>[
        for (var i = 0; i < 20; i++)
          {
            'name': 'Note $i',
            'path': await storage.resolve('note_$i.xopp'),
            'id': 'doc-$i',
            'key': 'k-$i',
            'localId': 'l-$i',
            'favorite': false,
            'tag': 'Appunti',
            'preview': base64Encode(seedPng),
          },
      ];
      await CriticalData.write(PreferencesKeys.kRecentFiles, recents);

      final stateDir = Directory(await storage.resolve('state-v2'));
      int maxCommitGen() {
        var maxGen = 0;
        for (final f in stateDir.listSync().whereType<File>()) {
          if (!f.path.endsWith('.commit')) continue;
          final name = f.uri.pathSegments.last;
          final g = int.tryParse(name.split('-').first) ?? 0;
          if (g > maxGen) maxGen = g;
        }
        return maxGen;
      }

      final genBefore = maxCommitGen();
      final note = _singleStrokeNote(title: 'OneStroke');
      final ctrl = CanvasController(autosaveEnabled: false)
        ..init(note)
        ..hasUnsavedChanges = true;
      addTearDown(ctrl.dispose);

      expect(await ctrl.saveFile(context), isTrue);
      expect(ctrl.hasUnsavedChanges, isFalse);
      expect(ctrl.savingFile, isFalse);
      expect(ctrl.file!.sourcePath, isNotNull);
      expect(await File(ctrl.file!.sourcePath!).exists(), isTrue);

      // Single atomic commit covers both RecentDocuments update and recovery dismissal.
      final genAfter = maxCommitGen();
      expect(genAfter - genBefore, 1);

      final entries = await RecentDocuments.list();
      expect(entries.any((e) => e['path'] == ctrl.file!.sourcePath), isTrue);
      expect(await AutosaveStore.list(), isEmpty);

      // Reopen saved file and verify stroke roundtrip.
      final reopened = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: ctrl.file!.sourcePath!),
        null,
        _unavailable,
      );
      final stroke =
          reopened.pages!.single.layers!.single.content!.single as XppStroke;
      expect(stroke.points, hasLength(20));
      expect(stroke.points!.first.x, 50.0);
      expect(stroke.points!.last.y, 80.0 + 19 * 2.0);
    });
  });

  testWidgets('manual save failure still leaves durable staged recovery sidecar', (
    tester,
  ) async {
    final tmp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('save-sidecar-fail-'),
    ))!;
    addTearDown(() => tmp.delete(recursive: true));
    final prev = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocs(tmp.path);
    addTearDown(() => PathProviderPlatform.instance = prev);

    await tester.pumpWidget(await _host());
    final context = tester.element(find.byType(SizedBox).first);

    await tester.runAsync(() async {
      final blockedDir = Directory(await storage.resolve('blocked-target'));
      await blockedDir.create(recursive: true);

      // Save an unrelated older XOPP to verify reopening it stays intact too.
      final oldNote = _singleStrokeNote(title: 'OldNote');
      final oldBytes = oldNote.toUint8List()!;
      final oldPath = await FilePickerCross(
        oldBytes,
      ).saveToPath(path: 'old_note.xopp');

      final note = _singleStrokeNote(title: 'BlockedSave')
        ..sourcePath = blockedDir.path;
      final ctrl = CanvasController(autosaveEnabled: false)
        ..init(note)
        ..hasUnsavedChanges = true;
      addTearDown(ctrl.dispose);

      expect(await ctrl.saveFile(context), isFalse);
      expect(ctrl.hasUnsavedChanges, isTrue);
      expect(ctrl.savingFile, isFalse);

      // Wait for any scheduled background work, then simulate full app restart
      // with completely empty caches.
      await CriticalData.pendingGarbageCollection;
      CriticalData.resetTestQueue();

      // Even though commitIndex was skipped for the direct save, the durable
      // .recovery sidecar + .blob make the checkpoint visible after restart.
      final afterRestart = await AutosaveStore.list();
      expect(afterRestart, hasLength(1));
      final restoredAfterRestart = await AutosaveStore.restore(
        afterRestart.single,
      );
      final strokeAfterRestart =
          restoredAfterRestart.pages!.single.layers!.single.content!.single
              as XppStroke;
      expect(strokeAfterRestart.points, hasLength(20));

      // Trigger a new commit (unrelated recent save + metadata write), age all
      // state-v2 entries past the GC grace window, and force compaction.
      await RecentDocuments.save(oldNote, oldPath);
      await CriticalData.write('unrelated.key', 'new-commit');
      final stateDir = Directory(await storage.resolve('state-v2'));
      for (final file in stateDir.listSync().whereType<File>()) {
        await file.setLastModified(DateTime(2000));
      }
      await CriticalData.collectGarbage(force: true);

      // Simulate another restart with empty caches and confirm neither the
      // recovery sidecar nor its blob were lost after the new commit + GC.
      CriticalData.resetTestQueue();
      final afterCommitAndGc = await AutosaveStore.list();
      expect(afterCommitAndGc, hasLength(1));
      final restoredAfterGc = await AutosaveStore.restore(
        afterCommitAndGc.single,
      );
      final strokeAfterGc =
          restoredAfterGc.pages!.single.layers!.single.content!.single
              as XppStroke;
      expect(strokeAfterGc.points, hasLength(20));

      // Verify the old XOPP still reopens intact.
      final reopenedOld = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: oldPath),
        null,
        _unavailable,
      );
      final oldStroke =
          reopenedOld.pages!.single.layers!.single.content!.single as XppStroke;
      expect(oldStroke.points, hasLength(20));
    });
  });

  testWidgets('external conflict prevents overwrite during manual save', (
    tester,
  ) async {
    final tmp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('save-conflict-'),
    ))!;
    addTearDown(() => tmp.delete(recursive: true));
    final prev = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocs(tmp.path);
    addTearDown(() => PathProviderPlatform.instance = prev);

    await tester.pumpWidget(await _host());
    final context = tester.element(find.byType(SizedBox).first);

    await tester.runAsync(() async {
      final original = _singleStrokeNote(title: 'ConflictNote');
      final originalBytes = original.toUint8List()!;
      final path = await FilePickerCross(
        originalBytes,
      ).saveToPath(path: 'conflict.xopp');
      final opened = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: path),
        null,
        _unavailable,
      );

      // Simulate external modification after opening.
      final externalBytes = Uint8List.fromList([...originalBytes, 0, 0]);
      await File(path).writeAsBytes(externalBytes, flush: true);

      final ctrl = CanvasController(
        autosaveEnabled: false,
        documentExporter: (_) async => null, // user cancels save-as copy
      )
        ..init(opened)
        ..hasUnsavedChanges = true;
      addTearDown(ctrl.dispose);

      expect(await ctrl.saveFile(context), isFalse);
      expect(ctrl.file!.requiresSaveCopy, isTrue);
      // Conflicting external bytes must remain completely untouched.
      expect(await File(path).readAsBytes(), externalBytes);
      expect(ctrl.hasUnsavedChanges, isTrue);
    });
  });

  test('commit and recovery caches detect external corruption immediately', () async {
    await CriticalData.write('key', 'first');
    await CriticalData.write('key', 'second');
    // Populate cache via normal read.
    expect(await CriticalData.read('key'), 'second');

    final stateDir = Directory(await storage.resolve('state-v2'));
    final commits =
        stateDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.commit'))
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    await commits.first.writeAsString('{corrupted', flush: true);

    expect(await CriticalData.read('key'), 'first');
    expect(
      stateDir.listSync().where((e) => e.path.endsWith('.quarantine')),
      isNotEmpty,
    );

    // Stage and cache a valid recovery sidecar, then corrupt it on disk.
    final note = _singleStrokeNote(title: 'CacheCheck');
    await AutosaveStore.save(note, note.toUint8List()!);
    expect(await AutosaveStore.list(), hasLength(1));

    final recoveryFile = stateDir
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith('.recovery'));
    await recoveryFile.writeAsString('{bad', flush: true);

    final afterCorrupt = await CriticalData.stagedRecoveries();
    expect(afterCorrupt, isEmpty);
    expect(File('${recoveryFile.path}.quarantine').existsSync(), isTrue);
  });

  testWidgets('legacy v4 xopp with metadata, audio, cards, erasures, text, images, PDF roundtrips cleanly', (
    tester,
  ) async {
    final tmp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('save-legacy-rt-'),
    ))!;
    addTearDown(() => tmp.delete(recursive: true));
    final prev = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocs(tmp.path);
    addTearDown(() => PathProviderPlatform.instance = prev);

    await tester.pumpWidget(await _host());
    final context = tester.element(find.byType(SizedBox).first);

    await tester.runAsync(() async {
      final pngBytes = await _tinyPng();
      final pdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4\n%fake\n'));
      final audioBytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9]);
      final audioXml = NoteRecording('rec1', 1500, audioBytes)
          .toXml()
          .toXmlString();
      final cardXml = NoteFlashcard(
        id: 'card-1',
        front: FlashcardSide(text: 'Front & <ok>', page: 0, image: pngBytes),
        back: FlashcardSide(text: 'Back "ok"', page: 1),
      ).toXml().toXmlString();

      final erasureAttr = const StrokeErasure(
        Offset(10, 20),
        Offset(12, 22),
        4,
      ).encode();
      final legacyXml = '''<?xml version="1.0" standalone="no"?>
<xournal creator="Xournal++ 1.2.2" fileversion="4" osipp-tag="Fisica">
  <title>Xournal document</title>
  <preview>${base64Encode(pngBytes)}</preview>
  <pdf-attachment name="slides.pdf">${base64Encode(pdfBytes)}</pdf-attachment>
  $audioXml
  $cardXml
  <page width="595.28" height="841.89">
    <background type="solid" color="white" style="dotted"/>
    <layer name="Appunti" osipp-visible="true" osipp-locked="false">
      <stroke tool="pen" color="#112233ff" osipp-audio-id="rec1" osipp-audio-start="0" osipp-audio-end="500" osipp-audio-times="0 250 500" osipp-erasures="$erasureAttr" width="2.5 3.0 2.0">10 20 15 25 20 30</stroke>
      <stroke tool="highlighter" color="yellow" width="12 12">30 40 80 40</stroke>
      <text font="Sans" size="14" x="40" y="60" color="black">&amp;amp; &lt;ciao&gt; €</text>
      <image left="5" top="6" right="45" bottom="56">${base64Encode(pngBytes)}</image>
    </layer>
    <layer name="Nascosto" osipp-visible="false" osipp-locked="true"/>
  </page>
  <page width="595.28" height="841.89">
    <background type="pdf" domain="absolute" filename="slides.pdf" pageno="1"/>
    <layer name="PDF Layer">
      <stroke tool="pen" color="red" osipp-shape="true" osipp-smooth="true" osipp-width="diameter" width="2 2">0 0 100 100</stroke>
    </layer>
  </page>
</xournal>''';

      final gz = Uint8List.fromList(GZipEncoder().encodeBytes(utf8.encode(legacyXml)));
      final path = await FilePickerCross(gz).saveToPath(path: 'legacy.xopp');
      final opened = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: path),
        null,
        _unavailable,
      );
      expect(
        opened.requiresSaveCopy,
        isFalse,
        reason: opened.importWarnings.join(', '),
      );

      // Add one stroke and save through CanvasController.saveFile.
      opened.pages!.first.layers!.first.content!.add(
        XppStrokePen(
          color: Colors.blue,
          points: [
            XppStrokePoint(x: 100, y: 100, width: 2.5),
            XppStrokePoint(x: 150, y: 120, width: 2.5),
          ],
        ),
      );
      final ctrl = CanvasController(autosaveEnabled: false)
        ..init(opened)
        ..hasUnsavedChanges = true;
      addTearDown(ctrl.dispose);

      expect(await ctrl.saveFile(context), isTrue);

      final savedBytes = await File(path).readAsBytes();
      final savedHash = sha256.convert(savedBytes).toString();
      expect(ctrl.file!.originHash, savedHash);

      // Reopen saved file and check full compatibility.
      final reopened = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: path),
        null,
        _unavailable,
      );
      expect(reopened.tag, 'Fisica');
      expect(reopened.pdfAttachments['slides.pdf'], pdfBytes);
      expect(reopened.recordings['rec1']?.durationMs, 1500);
      expect(reopened.recordings['rec1']?.bytes, audioBytes);
      expect(reopened.flashcards['card-1']?.front.text, 'Front & <ok>');
      expect(reopened.flashcards['card-1']?.front.image, pngBytes);
      expect(reopened.flashcards['card-1']?.back.text, 'Back "ok"');
      expect(reopened.pages, hasLength(2));
      expect(reopened.pages!.first.background, isA<XppBackgroundSolidDot>());
      expect(reopened.pages!.first.layers, hasLength(2));
      expect(reopened.pages!.first.layers![1].visible, isFalse);
      expect(reopened.pages!.first.layers![1].locked, isTrue);

      final c = reopened.pages!.first.layers!.first.content!;
      expect(c, hasLength(5));
      final s0 = c[0] as XppStroke;
      expect(s0.audioLink?.recordingId, 'rec1');
      expect(s0.audioLink?.samples, [0, 250, 500]);
      expect(s0.erasures, hasLength(1));
      final s1 = c[1] as XppStroke;
      expect(s1.tool, XppStrokeTool.HIGHLIGHTER);
      final txt = c[2] as XppText;
      expect(txt.text, '&amp; <ciao> €');
      final img = c[3] as XppImage;
      expect(img.data, pngBytes);
      final sAdded = c[4] as XppStroke;
      expect(sAdded.points, hasLength(2));

      expect(reopened.pages![1].background, isA<XppBackgroundPdf>());
      final p2s =
          reopened.pages![1].layers!.single.content!.single as XppStroke;
      expect(p2s.isShape, isTrue);
      expect(p2s.smooth, isTrue);
      expect(p2s.widthIsDiameter, isTrue);
    });
  });

  testWidgets('real repository xopp opens, resaves copy in temp dir, and reopens identically', (
    tester,
  ) async {
    final sample = File('17 dicembre.xopp');
    if (!sample.existsSync()) return;

    final tmp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('save-real-copy-'),
    ))!;
    addTearDown(() => tmp.delete(recursive: true));
    final prev = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocs(tmp.path);
    addTearDown(() => PathProviderPlatform.instance = prev);

    await tester.pumpWidget(await _host());
    final context = tester.element(find.byType(SizedBox).first);

    await tester.runAsync(() async {
      final copyPath = '${tmp.path}${Platform.pathSeparator}copy.xopp';
      await sample.copy(copyPath);
      final original = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: copyPath),
        null,
        _unavailable,
      );
      final originalPages = original.pages!.length;
      final originalItems = original.pages!
          .expand((p) => p.layers ?? [])
          .expand((l) => l.content ?? [])
          .length;

      final ctrl = CanvasController(autosaveEnabled: false)
        ..init(original)
        ..hasUnsavedChanges = true;
      addTearDown(ctrl.dispose);

      expect(await ctrl.saveFile(context), isTrue);

      final reopened = await XppFile.fromFilePickerCross(
        await FilePickerCross.fromInternalPath(path: copyPath),
        null,
        _unavailable,
      );
      expect(reopened.pages, hasLength(originalPages));
      final reopenedItems = reopened.pages!
          .expand((p) => p.layers ?? [])
          .expand((l) => l.content ?? [])
          .length;
      expect(reopenedItems, originalItems);
      expect(
        reopened.pdfAttachments.length,
        original.pdfAttachments.length,
      );
      expect(reopened.recordings.length, original.recordings.length);
      expect(reopened.flashcards.length, original.flashcards.length);
    });
  });

  test(
    'collectGarbage never leaks _collecting in memory mode and scheduleGarbageCollection runs across short sessions',
    () async {
      // 1. In-memory mode must never leave _collecting stuck true.
      CriticalData.inMemoryForTests = true;
      CriticalData.resetTestQueue();
      await CriticalData.collectGarbage(force: true);
      expect(CriticalData.debugIsCollecting, isFalse);
      CriticalData.scheduleGarbageCollection();
      expect(CriticalData.debugIsCollecting, isFalse);
      expect(CriticalData.pendingGarbageCollection, isNull);

      // 2. Repeated short IO sessions must still collect aged orphans.
      CriticalData.inMemoryForTests = false;
      CriticalData.resetTestQueue();
      final stateDir = Directory(await storage.resolve('state-v2'));
      final orphanHash = await CriticalData.putBlob(
        Uint8List.fromList([42, 43, 44]),
      );
      final orphanFile = File('${stateDir.path}/$orphanHash.blob');
      expect(orphanFile.existsSync(), isTrue);
      await orphanFile.setLastModified(DateTime(2000));

      // First session: no gc.stamp yet -> scheduled GC collects aged orphan.
      CriticalData.scheduleGarbageCollection();
      expect(CriticalData.pendingGarbageCollection, isNotNull);
      await CriticalData.pendingGarbageCollection;
      expect(CriticalData.debugIsCollecting, isFalse);
      expect(orphanFile.existsSync(), isFalse);
      expect(File('${stateDir.path}/gc.stamp').existsSync(), isTrue);

      // Restart with empty caches and a recent gc.stamp -> should skip GC.
      CriticalData.resetTestQueue();
      final freshOrphanHash = await CriticalData.putBlob(
        Uint8List.fromList([50, 51, 52]),
      );
      final freshOrphanFile = File('${stateDir.path}/$freshOrphanHash.blob');
      await freshOrphanFile.setLastModified(DateTime(2000));
      CriticalData.scheduleGarbageCollection();
      await CriticalData.pendingGarbageCollection;
      expect(freshOrphanFile.existsSync(), isTrue);

      // Restart after >30s since last persisted GC -> should collect again.
      CriticalData.resetTestQueue();
      await backend.writeGcTimestamp(
        DateTime.now().subtract(const Duration(seconds: 60)),
      );
      CriticalData.scheduleGarbageCollection();
      await CriticalData.pendingGarbageCollection;
      expect(CriticalData.debugIsCollecting, isFalse);
      expect(freshOrphanFile.existsSync(), isFalse);
    },
  );

  test('recovery sidecar cache is bounded in count and bytes (LRU)', () async {
    CriticalData.resetTestQueue();
    final preview90k = base64Encode(Uint8List(68 * 1024));
    for (var i = 0; i < 40; i++) {
      await CriticalData.stageRecovery({
        'id': 'doc-$i',
        'key': 'local-bounded-$i',
        'localId': 'local-bounded-$i',
        'title': 'Note $i',
        'path': 'blob:${'0' * 64}',
        'token': 'tok-$i',
        'time': 1000 + i,
        'generation': i + 1,
        'preview': preview90k,
      });
    }

    // 40 × ~90 KiB = ~3.6 MiB > 2 MiB byte cap and 40 > 32 entry cap.
    expect(backend.debugCachedRecoveryCount, lessThanOrEqualTo(32));
    expect(
      backend.debugCachedRecoveryBytes,
      lessThanOrEqualTo(2 * 1024 * 1024),
    );

    // Every sidecar remains readable on disk even when evicted from RAM.
    final all = await CriticalData.stagedRecoveries();
    expect(all, hasLength(40));
    expect(backend.debugCachedRecoveryCount, lessThanOrEqualTo(32));
    expect(
      backend.debugCachedRecoveryBytes,
      lessThanOrEqualTo(2 * 1024 * 1024),
    );

    CriticalData.resetTestQueue();
    expect(backend.debugCachedRecoveryCount, 0);
    expect(backend.debugCachedRecoveryBytes, 0);
  });
}
