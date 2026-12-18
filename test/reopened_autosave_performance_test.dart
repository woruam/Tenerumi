import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/src/compat/internal_storage_io.dart' as storage;
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/recovery_journal.dart';

Future<FilePickerCross> _unavailable(String? _) async =>
    throw StateError('Missing');

class _PreviewSpy extends CanvasController {
  int previews = 0;
  @override
  Future<Uint8List> buildPreviewBytes([XppFile? snapshot]) async {
    previews++;
    return Uint8List(0);
  }
}

Future<Map<String, int>> measure(Future<void> Function() action) async {
  final watch = Stopwatch()..start();
  var last = 0, maximumGap = 0, ticks = 0;
  final heartbeat = Timer.periodic(const Duration(milliseconds: 4), (_) {
    final now = watch.elapsedMicroseconds;
    final gap = now - last;
    if (gap > maximumGap) maximumGap = gap;
    last = now;
    ticks++;
  });
  try {
    await action();
    final finalGap = watch.elapsedMicroseconds - last;
    if (finalGap > maximumGap) maximumGap = finalGap;
    return {
      'elapsedUs': watch.elapsedMicroseconds,
      'maxEventGapUs': maximumGap,
      'ticks': ticks,
    };
  } finally {
    heartbeat.cancel();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CriticalData.inMemoryForTests = false;
  });
  for (final (strokes, points) in [(200, 1000), (1, 200000)]) {
    test(
      'cold reopened journal responsiveness $strokes strokes x $points points',
      () async {
        final file = XppFile.empty(title: 'Dense note');
        file.pages!.first.layers!.first.content!.addAll(
          List.generate(
            strokes,
            (stroke) => XppStrokePen(
              color: Colors.black,
              points: List.generate(
                points,
                (index) => XppStrokePoint(
                  x: (index % 500).toDouble(),
                  y: (stroke % 700).toDouble(),
                  width: 2,
                ),
              ),
            ),
          ),
        );
        final results = <String, Object>{
          'strokes': strokes,
          'pointsPerStroke': points,
        };
        final initialWrites = RecoveryJournal.writtenFragments;
        final initialReuses = RecoveryJournal.reusedFragments;
        final initialOffloads = RecoveryJournal.offloadedStrokeFragments;
        results['cold'] = await measure(
          () async => RecoveryJournal.write(file.snapshot()),
        );
        expect(RecoveryJournal.writtenFragments - initialWrites, strokes);
        results['warm'] = await measure(
          () async => RecoveryJournal.write(file.snapshot()),
        );
        expect(RecoveryJournal.reusedFragments - initialReuses, strokes);
        final bytes = await file.toUint8ListAsync();
        final reopened = await XppFile.fromFilePickerCross(
          FilePickerCross(bytes),
          null,
          _unavailable,
        );
        results['reopened'] = await measure(
          () async => RecoveryJournal.write(reopened.snapshot()),
        );
        expect(RecoveryJournal.writtenFragments - initialWrites, strokes * 2);
        expect(
          RecoveryJournal.offloadedStrokeFragments - initialOffloads,
          points >= 4096 ? strokes * 2 : 0,
        );
        results['snapshot'] = await measure(() async {
          reopened.snapshot();
        });
        results['serializeCompact'] = await measure(() async {
          await reopened.toUint8ListAsync();
        });
        // Host event-loop diagnostic, not an Android frame-time claim.
        print('AUTOSAVE_MEASUREMENT ${jsonEncode(results)}');
        expect(reopened.pages!.first.layers!.first.content, hasLength(strokes));
      },
    );
  }

  test(
    'scheduled compact waits for pointer idle; journal deadline remains',
    () async {
      CriticalData.inMemoryForTests = true;
      final ctrl = _PreviewSpy()..init(XppFile.empty());
      ctrl.hasUnsavedChanges = true;
      ctrl.beginInput(1);
      // Native serialization and the queue must share the real async zone.
      await Future<void>.delayed(const Duration(milliseconds: 10100));
      await ctrl.flushAutosave(compact: false);
      expect(ctrl.previews, 0);
      expect((await AutosaveStore.list()).single['format'], 'journal');
      ctrl.endInput(1);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      ctrl.beginInput(2);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(ctrl.previews, 0);
      ctrl.endInput(2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await ctrl.flushAutosave(compact: false);
      expect(ctrl.previews, 1);
      ctrl.dispose();
    },
  );

  test(
    'queued scheduled compact rechecks input when prior journal finishes',
    () async {
      CriticalData.inMemoryForTests = true;
      final ctrl = _PreviewSpy()..init(XppFile.empty());
      final release = Completer<void>(), started = Completer<void>();
      final lease = CriticalData.blobTransaction(() {
        started.complete();
        return release.future;
      });
      await started.future;
      ctrl.hasUnsavedChanges = true;
      final pendingJournal = ctrl.flushAutosave(compact: false);
      // The deadline dispatches a compact request behind the blocked journal.
      await Future<void>.delayed(const Duration(milliseconds: 10100));
      ctrl.beginInput(1);
      release.complete();
      await lease;
      await pendingJournal;
      await ctrl.flushAutosave(compact: false);
      expect(ctrl.previews, 0);
      expect((await AutosaveStore.list()).single['format'], 'journal');
      ctrl.endInput(1);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await ctrl.flushAutosave(compact: false);
      expect(ctrl.previews, 1);
      expect((await AutosaveStore.list()).single['format'], isNot('journal'));
      ctrl.dispose();
    },
  );

  test('offloaded dense fragment remains byte-identical and cached after metadata edits', () async {
    final stroke = XppStrokePen(
      color: Colors.red,
      points: List.generate(
        8192,
        (i) => XppStrokePoint(
          x: (i % 500).toDouble(),
          y: 30,
          width: 1 + (i % 3).toDouble(),
        ),
      ),
    )..erasures = [const StrokeErasure(Offset(10, 30), Offset(20, 30), 2)];
    final file = XppFile.empty()
      ..pages!.first.layers!.first.content!.add(stroke);
    final expected = utf8.encode(stroke.toXmlElement().toXmlString());
    final manifestHash = await RecoveryJournal.write(file.snapshot());
    final manifest = jsonDecode(
      utf8.decode(await CriticalData.getBlob(manifestHash)),
    ) as Map;
    final fragmentHash =
        manifest['pages'][0]['layers'][0]['content'][0] as String;
    expect(await CriticalData.getBlob(fragmentHash), expected);
    final offloads = RecoveryJournal.offloadedStrokeFragments;
    file.title = 'Changed title';
    await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.offloadedStrokeFragments, offloads);
    final saved = await RecoveryJournal.read(manifestHash);
    final restored =
        saved.pages!.first.layers!.first.content!.single as XppStroke;
    expect(restored.points, hasLength(8192));
    expect(
      restored.erasures.map((cut) => cut.encode()),
      stroke.erasures.map((cut) => cut.encode()),
    );
    expect(restored.color!.toARGB32(), stroke.color!.toARGB32());
    expect(restored.points!.last.x, stroke.points!.last.x);
    expect(restored.points!.last.width, stroke.points!.last.width);
  });

  test('explicit compact flush during active input still secures complete document', () async {
    final ctrl = _PreviewSpy()..init(XppFile.empty(title: 'Active save'));
    ctrl.file!.pages!.first.layers!.first.content!.add(
      XppStrokePen(
        color: Colors.black,
        points: [XppStrokePoint(x: 10, y: 10, width: 2)],
      ),
    );
    ctrl.hasUnsavedChanges = true;
    ctrl.beginInput(1);
    await ctrl.flushAutosave();
    expect(ctrl.autosaveError, isNull);
    final entry = (await AutosaveStore.list()).single;
    expect(entry['format'], isNot('journal'));
    final saved = await XppFile.fromFilePickerCross(
      FilePickerCross(await AutosaveStore.readBytes(entry)),
      null,
      _unavailable,
    );
    expect(saved.pages!.first.layers!.first.content, hasLength(1));
    ctrl.endInput(1);
    ctrl.dispose();
  });

  test('missing cached stroke blob is regenerated in place with metadata and order intact', () async {
    final strokes = List.generate(
      20,
      (i) =>
          XppStrokePen(
              color: i == 17 ? Colors.red : Colors.blue,
              points: [
                XppStrokePoint(
                  x: i.toDouble(),
                  y: (i * 5).toDouble(),
                  width: 2,
                ),
                XppStrokePoint(
                  x: (i + 10).toDouble(),
                  y: (i * 5).toDouble(),
                  width: 3,
                ),
              ],
            )
            ..erasures = i == 17
                ? [const StrokeErasure(Offset(17, 85), Offset(22, 85), 2)]
                : const <StrokeErasure>[],
    );
    final file = XppFile.empty(title: 'Missing blob')
      ..pages!.first.layers!.first.content!.addAll(strokes);
    final firstManifest = await RecoveryJournal.write(file.snapshot());
    final firstJson = jsonDecode(
      utf8.decode(await CriticalData.getBlob(firstManifest)),
    ) as Map;
    final firstHashes = (firstJson['pages'][0]['layers'][0]['content'] as List)
        .cast<String>();
    final rootPath = await storage.resolve('state-v2');
    final missingFile = File('$rootPath/${firstHashes[17]}.blob');
    expect(await missingFile.exists(), isTrue);
    await missingFile.delete();
    expect(await missingFile.exists(), isFalse);

    final writesBefore = RecoveryJournal.writtenFragments;
    final reusesBefore = RecoveryJournal.reusedFragments;
    final secondManifest = await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.writtenFragments - writesBefore, 1);
    expect(RecoveryJournal.reusedFragments - reusesBefore, 19);
    expect(await missingFile.exists(), isTrue);

    final restored = (await RecoveryJournal.read(secondManifest))
        .pages!
        .first
        .layers!
        .first
        .content!
        .cast<XppStroke>();
    expect(restored, hasLength(20));
    for (var i = 0; i < 20; i++) {
      expect(restored[i].color!.toARGB32(), strokes[i].color!.toARGB32());
      expect(restored[i].points!.first.x, strokes[i].points!.first.x);
      expect(restored[i].points!.first.y, strokes[i].points!.first.y);
      expect(restored[i].points!.last.width, strokes[i].points!.last.width);
      expect(
        restored[i].erasures.map((cut) => cut.encode()),
        strokes[i].erasures.map((cut) => cut.encode()),
      );
    }
  });

  test('duplicate cached stroke hashes are regenerated once and recovered in order', () async {
    final points = [
      XppStrokePoint(x: 4, y: 8, width: 2),
      XppStrokePoint(x: 14, y: 18, width: 3),
    ];
    final cut = const StrokeErasure(Offset(4, 8), Offset(9, 13), 2);
    final dupA = XppStrokePen(color: Colors.green, points: points)
      ..erasures = [cut];
    final dupB = XppStrokePen(color: Colors.green, points: List.of(points))
      ..erasures = [cut];
    final other = XppStrokePen(
      color: Colors.black,
      points: [XppStrokePoint(x: 30, y: 40, width: 2)],
    );
    final file = XppFile.empty(title: 'Duplicate hashes')
      ..pages!.first.layers!.first.content!.addAll([dupA, dupB, other]);

    final firstManifest = await RecoveryJournal.write(file.snapshot());
    final firstHashes =
        ((jsonDecode(utf8.decode(await CriticalData.getBlob(firstManifest)))
                    as Map)['pages'][0]['layers'][0]['content']
                as List)
            .cast<String>();
    expect(firstHashes[0], firstHashes[1]);
    expect(firstHashes[2], isNot(firstHashes[0]));

    final warmWrites = RecoveryJournal.writtenFragments;
    final warmReuses = RecoveryJournal.reusedFragments;
    await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.writtenFragments - warmWrites, 0);
    expect(RecoveryJournal.reusedFragments - warmReuses, 3);

    final rootPath = await storage.resolve('state-v2');
    final sharedBlob = File('$rootPath/${firstHashes[0]}.blob');
    expect(await sharedBlob.exists(), isTrue);
    await sharedBlob.delete();
    expect(await sharedBlob.exists(), isFalse);

    final regenWrites = RecoveryJournal.writtenFragments;
    final regenReuses = RecoveryJournal.reusedFragments;
    final regeneratedManifest = await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.writtenFragments - regenWrites, 1);
    expect(RecoveryJournal.reusedFragments - regenReuses, 2);
    expect(await sharedBlob.exists(), isTrue);

    final regeneratedHashes =
        ((jsonDecode(
                  utf8.decode(await CriticalData.getBlob(regeneratedManifest)),
                ) as Map)['pages'][0]['layers'][0]['content']
                as List)
            .cast<String>();
    expect(regeneratedHashes, firstHashes);

    final restored = (await RecoveryJournal.read(regeneratedManifest))
        .pages!
        .first
        .layers!
        .first
        .content!
        .cast<XppStroke>();
    expect(restored, hasLength(3));
    expect(restored[0].color!.toARGB32(), dupA.color!.toARGB32());
    expect(restored[1].color!.toARGB32(), dupB.color!.toARGB32());
    expect(restored[2].color!.toARGB32(), other.color!.toARGB32());
    expect(
      restored[0].erasures.map((c) => c.encode()),
      dupA.erasures.map((c) => c.encode()),
    );
    expect(
      restored[1].erasures.map((c) => c.encode()),
      dupB.erasures.map((c) => c.encode()),
    );
    expect(restored[2].points!.first.x, 30);
  });

  test('saveWithHash matches FilePickerCross contentHash before and after recovery', () async {
    final stroke = XppStrokePen(
      color: Colors.teal,
      points: [
        XppStrokePoint(x: 12, y: 24, width: 2),
        XppStrokePoint(x: 36, y: 48, width: 3),
      ],
    );
    final file = XppFile.empty(title: 'Save hash check')
      ..pages!.first.layers!.first.content!.add(stroke);
    final bytes = await file.toUint8ListAsync();
    final expectedHash = FilePickerCross(bytes).contentHash;

    final savedHash = await AutosaveStore.saveWithHash(file, bytes);
    expect(savedHash, expectedHash);

    final entry = (await AutosaveStore.list()).firstWhere(
      (e) => e['key'] == file.recoveryKey,
    );
    expect(entry['hash'], savedHash);

    final recoveredBytes = await AutosaveStore.readBytes(entry);
    expect(FilePickerCross(recoveredBytes).contentHash, savedHash);

    final restored = await AutosaveStore.restore(entry);
    expect(restored.recovered, isTrue);
    expect(restored.pages!.first.layers!.first.content, hasLength(1));
  });

  test('300 duplicate strokes sharing points cross batch boundary with one write per pass', () async {
    final sharedPoints = [
      XppStrokePoint(x: 41, y: 82, width: 2),
      XppStrokePoint(x: 51, y: 92, width: 3),
    ];
    const cut = StrokeErasure(Offset(41, 82), Offset(46, 87), 2);
    final original = XppStrokePen(color: Colors.purple, points: sharedPoints)
      ..erasures = [cut];
    final strokes = List.generate(300, (_) => original.copyWithSharedPoints());
    for (final stroke in strokes) {
      expect(stroke.points, same(original.points));
    }
    final file = XppFile.empty(title: 'Duplicate batch boundary')
      ..pages!.first.layers!.first.content!.addAll(strokes);

    final firstWrites = RecoveryJournal.writtenFragments;
    final firstReuses = RecoveryJournal.reusedFragments;
    final firstManifest = await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.writtenFragments - firstWrites, 1);
    expect(RecoveryJournal.reusedFragments - firstReuses, 299);

    final firstHashes =
        ((jsonDecode(utf8.decode(await CriticalData.getBlob(firstManifest)))
                    as Map)['pages'][0]['layers'][0]['content']
                as List)
            .cast<String>();
    expect(firstHashes, hasLength(300));
    final expectedHash = firstHashes.first;
    expect(firstHashes.every((h) => h == expectedHash), isTrue);

    final rootPath = await storage.resolve('state-v2');
    final sharedBlob = File('$rootPath/$expectedHash.blob');
    expect(await sharedBlob.exists(), isTrue);
    await sharedBlob.delete();
    expect(await sharedBlob.exists(), isFalse);

    final secondWrites = RecoveryJournal.writtenFragments;
    final secondReuses = RecoveryJournal.reusedFragments;
    final secondManifest = await RecoveryJournal.write(file.snapshot());
    expect(RecoveryJournal.writtenFragments - secondWrites, 1);
    expect(RecoveryJournal.reusedFragments - secondReuses, 299);
    expect(await sharedBlob.exists(), isTrue);

    final secondHashes =
        ((jsonDecode(utf8.decode(await CriticalData.getBlob(secondManifest)))
                    as Map)['pages'][0]['layers'][0]['content']
                as List)
            .cast<String>();
    expect(secondHashes, firstHashes);

    final restored = (await RecoveryJournal.read(secondManifest))
        .pages!
        .first
        .layers!
        .first
        .content!
        .cast<XppStroke>();
    expect(restored, hasLength(300));
    expect(restored.first.color!.toARGB32(), Colors.purple.toARGB32());
    expect(restored.last.color!.toARGB32(), Colors.purple.toARGB32());
    expect(restored.last.erasures.map((c) => c.encode()), [cut.encode()]);
  });
}
