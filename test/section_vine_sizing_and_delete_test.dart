import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';
import 'package:xournalpp/widgets/section_vine.dart';

void main() {
  group('NoteTags.deleteSection', () {
    setUp(() {
      CriticalData.inMemoryForTests = true;
      CriticalData.warnings.clear();
      SharedPreferences.setMockInitialValues({'app_language': 'it'});
    });

    tearDown(() {
      CriticalData.inMemoryForTests = false;
      CriticalData.resetTestQueue();
    });

    test(
      'deletes custom and default sections without resurrecting from defaults or RecentDocuments',
      () async {
        // Seed notes belonging to both a custom and a default section.
        final initialEntries = [
          {
            'name': 'Lezione 1',
            'path': '/notes/lezione1.xopp',
            'tag': 'Scuola',
            'favorite': false,
          },
          {
            'name': 'Appunto Fisico',
            'path': '/notes/fisica.xopp',
            'tag': 'Fisica',
            'favorite': true,
          },
          {
            'name': 'Promemoria',
            'path': '/notes/memo.xopp',
            'tag': 'Appunti',
            'favorite': false,
          },
        ];
        await CriticalData.write(PreferencesKeys.kRecentFiles, initialEntries);
        await NoteTags.create('Fisica');
        expect(await NoteTags.load(), [...NoteTags.defaults, 'Fisica']);

        // Delete a custom section with notes (different case + whitespace).
        await NoteTags.deleteSection('  fisica  ');
        expect(await NoteTags.load(), NoteTags.defaults);

        // Delete a default section with notes.
        await NoteTags.deleteSection('SCUOLA');
        expect(await NoteTags.load(), ['Appunti', 'Lavoro']);

        // Deleting is idempotent and does not duplicate tombstones.
        await NoteTags.deleteSection('Scuola');
        expect(
          await CriticalData.read(NoteTags.deletedKey),
          equals(['fisica', 'scuola']),
        );

        // RecentDocuments entries (and their stored tags) are preserved untouched.
        final savedEntries = await RecentDocuments.list();
        expect(savedEntries, hasLength(3));
        expect(
          savedEntries.firstWhere((e) => e['path'] == '/notes/fisica.xopp')['tag'],
          'Fisica',
        );
        expect(
          savedEntries.firstWhere((e) => e['path'] == '/notes/lezione1.xopp')['tag'],
          'Scuola',
        );
        expect(
          savedEntries.firstWhere((e) => e['path'] == '/notes/memo.xopp')['tag'],
          'Appunti',
        );

        // Orphan resolution maps deleted tags to 'Appunti' while it still exists.
        final activeTags = await NoteTags.load();
        expect(NoteTags.resolveOrphanTag('Fisica', activeTags), 'Appunti');
        expect(NoteTags.resolveOrphanTag('Scuola', activeTags), 'Appunti');
        expect(NoteTags.resolveOrphanTag('lavoro', activeTags), 'Lavoro');
      },
    );

    test(
      'deleting all sections including Appunti leaves empty catalog and keeps all notes',
      () async {
        await CriticalData.write(PreferencesKeys.kRecentFiles, [
          {'name': 'Nota A', 'path': '/notes/a.xopp', 'tag': 'Appunti'},
          {'name': 'Nota B', 'path': '/notes/b.xopp', 'tag': 'Scuola'},
          {'name': 'Nota C', 'path': '/notes/c.xopp', 'tag': 'Lavoro'},
          {'name': 'Nota D', 'path': '/notes/d.xopp', 'tag': 'Custom'},
        ]);
        await NoteTags.create('Custom');

        for (final name in ['Appunti', 'Scuola', 'Lavoro', 'Custom']) {
          await NoteTags.deleteSection(name);
        }

        final remaining = await NoteTags.load();
        expect(remaining, isEmpty);

        // All note records remain untouched and resolvable as null (Tutti only).
        final entries = await RecentDocuments.list();
        expect(entries, hasLength(4));
        for (final entry in entries) {
          expect(
            NoteTags.resolveOrphanTag(entry['tag'] as String?, remaining),
            isNull,
          );
        }
      },
    );

    test('recreating a deleted custom or default section clears its tombstone', () async {
      await NoteTags.create('Università');
      await NoteTags.deleteSection('Università');
      await NoteTags.deleteSection('Scuola');
      await NoteTags.deleteSection('Appunti');

      expect(await NoteTags.load(), ['Lavoro']);

      // Recreate default with different casing -> restores canonical default.
      expect(await NoteTags.create('  scuola '), 'Scuola');
      expect(await NoteTags.create('appunti'), 'Appunti');
      // Recreate custom section.
      expect(await NoteTags.create('Università'), 'Università');

      final loaded = await NoteTags.load();
      expect(loaded, containsAll(['Appunti', 'Scuola', 'Lavoro', 'Università']));
      expect(loaded.where((t) => t.toLowerCase() == 'scuola'), hasLength(1));
      expect(loaded.where((t) => t.toLowerCase() == 'appunti'), hasLength(1));
      expect(loaded.where((t) => t.toLowerCase() == 'università'), hasLength(1));
      expect(await CriticalData.read(NoteTags.deletedKey), isEmpty);
    });

    test('rejects invalid section names for deletion', () async {
      for (final invalid in ['', '   ', 'Tutti', 'tutti', '  TUTTI  ']) {
        await expectLater(
          NoteTags.deleteSection(invalid),
          throwsFormatException,
        );
      }
    });

    test('recovers cleanly from corrupted catalog and tombstone metadata', () async {
      await CriticalData.write(PreferencesKeys.kNoteTags, {
        'bad': 'not a list',
      });
      await CriticalData.write(NoteTags.deletedKey, [
        '  Scuola ',
        123,
        null,
        'SCUOLA',
        'tutti',
        '',
      ]);

      await NoteTags.deleteSection('Lavoro');
      expect(await NoteTags.load(), ['Appunti']);
      expect(
        await CriticalData.read(NoteTags.deletedKey),
        equals(['scuola', 'lavoro']),
      );
      expect(CriticalData.warnings, isNotEmpty);

      // Recreating after corruption cleanup works normally.
      expect(await NoteTags.create('Progetti'), 'Progetti');
      expect(await NoteTags.load(), ['Appunti', 'Progetti']);
    });

    test('concurrent delete and create serialize safely without resurrecting deleted tags', () async {
      await NoteTags.create('TempA');
      await NoteTags.create('TempB');

      await Future.wait([
        NoteTags.deleteSection('TempA'),
        NoteTags.create('TempC'),
      ]);

      final tags = await NoteTags.load();
      expect(tags, isNot(contains('TempA')));
      expect(tags, containsAll(['TempB', 'TempC']));
      expect(
        jsonDecode(jsonEncode(await CriticalData.read(NoteTags.deletedKey))),
        contains('tempa'),
      );
    });

    test('respects legacy SharedPreferences tags without resurrecting deleted ones', () async {
      SharedPreferences.setMockInitialValues({
        PreferencesKeys.kNoteTags: ['Storico', 'DaEliminare'],
      });
      await NoteTags.deleteSection('DaEliminare');
      expect(await NoteTags.load(), [...NoteTags.defaults, 'Storico']);
    });
  });

  group('SectionVine leaf sizing, cache invalidation, long press and falling', () {
    test('leaf size factor is moderate, monotonic and strictly saturating', () {
      expect(debugSectionVineLeafSizeFactor(-5), 1.0);
      expect(debugSectionVineLeafSizeFactor(0), 1.0);

      final counts = [0, 1, 2, 5, 10, 25, 50, 100, 1000, 100000];
      double prev = 0.0;
      for (final c in counts) {
        final f = debugSectionVineLeafSizeFactor(c);
        expect(f, greaterThan(prev), reason: 'factor should grow at count=$c');
        expect(f, lessThan(1.22), reason: 'factor must saturate below 1.22');
        prev = f;
      }
      // Saturation check: huge jump from 100 -> 100000 causes only tiny growth.
      expect(
        debugSectionVineLeafSizeFactor(100000) -
            debugSectionVineLeafSizeFactor(100),
        lessThan(0.05),
      );
    });

    test('leaves and tendrils stay non-overlapping and in bounds under varied fileCounts', () {
      const counts = <int>[1, 2, 3, 5, 6, 8, 12];
      const sizes = <Size>[
        Size(320, 640),
        Size(380, 800),
        Size(448, 480),
        Size(640, 800),
      ];

      for (final count in counts) {
        final patterns = <List<int>>[
          List<int>.filled(count, 0),
          List<int>.filled(count, 1000),
          List<int>.generate(count, (i) => const [0, 2, 10, 50, 500][i % 5]),
        ];
        for (final size in sizes) {
          for (final fileCounts in patterns) {
            final label =
                'count=$count size=${size.width}x${size.height} counts=$fileCounts';
            final report = debugInspectSectionVineGeometry(
              count: count,
              viewportSize: size,
              fileCounts: fileCounts,
            );
            expect(report.leafOverlaps, 0, reason: 'leaf overlap ($label)');
            expect(
              report.leafOutOfBounds,
              isFalse,
              reason: 'leaf out of bounds ($label)',
            );
            expect(
              report.overlapsLeaf,
              0,
              reason: 'tendril under leaf ($label)',
            );
            expect(
              report.overlapsAddButton,
              isFalse,
              reason: 'tendril overlaps add button ($label)',
            );
            expect(
              report.outOfBounds,
              isFalse,
              reason: 'tendril out of bounds ($label)',
            );
            if (report.tendrilCount > 0) {
              expect(
                report.minLeafClearance,
                greaterThanOrEqualTo(4.5),
                reason: 'tendril too close to leaf ($label)',
              );
            }
          }
        }
      }
    });

    testWidgets(
      'renders leaves scaled by fileCounts without shrinking label font readability',
      (tester) async {
        tester.view.physicalSize = const Size(448, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SectionVine(
                sections: const ['Vuota', 'Media', 'Piena'],
                fileCounts: const {'Vuota': 0, 'Media': 3, 'Piena': 40},
                onAdd: () {},
                onSelect: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final emptySize = tester.getSize(
          find.byKey(const ValueKey('vine-leaf-Vuota')),
        );
        final mediumSize = tester.getSize(
          find.byKey(const ValueKey('vine-leaf-Media')),
        );
        final fullSize = tester.getSize(
          find.byKey(const ValueKey('vine-leaf-Piena')),
        );

        expect(mediumSize.width, greaterThan(emptySize.width));
        expect(fullSize.width, greaterThan(mediumSize.width));
        expect(fullSize.height, greaterThan(mediumSize.height));

        // Font size stays readable and never shrinks relative to baseline 12.5.
        for (final name in ['Vuota', 'Media', 'Piena']) {
          final text = tester.widget<Text>(
            find.descendant(
              of: find.byKey(ValueKey('vine-leaf-$name')),
              matching: find.text(name),
            ),
          );
          expect(text.style?.fontSize, greaterThanOrEqualTo(12.5));
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'invalidates layout cache when displayed fileCounts change, including in-place mutation',
      (tester) async {
        tester.view.physicalSize = const Size(448, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final counts = <String, int>{'Appunti': 0, 'Scuola': 2};

        Widget buildVine(Map<String, int> map) => MaterialApp(
          home: Scaffold(
            body: SectionVine(
              sections: const ['Appunti', 'Scuola'],
              fileCounts: map,
              onAdd: () {},
              onSelect: (_) {},
            ),
          ),
        );

        Element vineElement() => tester.element(find.byType(SectionVine));

        await tester.pumpWidget(buildVine(counts));
        await tester.pumpAndSettle();
        expect(debugSectionVineLayoutComputeCount(vineElement()), 1);
        final layout1 = debugSectionVineLastLayout(vineElement());

        // New map with identical effective values + unrelated key -> reuse cache.
        await tester.pumpWidget(
          buildVine({'Appunti': 0, 'Scuola': 2, 'Altra': 99}),
        );
        await tester.pumpAndSettle();
        expect(debugSectionVineLayoutComputeCount(vineElement()), 1);
        expect(
          identical(debugSectionVineLastLayout(vineElement()), layout1),
          isTrue,
        );

        // Displayed section count changes -> invalidate and recompute.
        await tester.pumpWidget(buildVine({'Appunti': 10, 'Scuola': 2}));
        await tester.pumpAndSettle();
        expect(debugSectionVineLayoutComputeCount(vineElement()), 2);
        final layout2 = debugSectionVineLastLayout(vineElement());
        expect(identical(layout2, layout1), isFalse);

        // In-place map mutation on displayed section -> still invalidates cache.
        final sharedMap = <String, int>{'Appunti': 10, 'Scuola': 2};
        await tester.pumpWidget(buildVine(sharedMap));
        await tester.pumpAndSettle();
        expect(debugSectionVineLayoutComputeCount(vineElement()), 2);

        sharedMap['Appunti'] = 30;
        await tester.pumpWidget(buildVine(sharedMap));
        await tester.pumpAndSettle();
        expect(debugSectionVineLayoutComputeCount(vineElement()), 3);
      },
    );

    testWidgets(
      'supports long press callback and wraps every leaf in FallingSectionLeaf',
      (tester) async {
        tester.view.physicalSize = const Size(448, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? selected;
        String? longPressed;
        var animationEndCount = 0;

        Widget buildVine({String? archiving}) => MaterialApp(
          home: Scaffold(
            body: SectionVine(
              sections: const ['Appunti', 'Scuola'],
              archivingSection: archiving,
              onArchiveAnimationEnd: () => animationEndCount++,
              onSectionLongPress: (name) => longPressed = name,
              onAdd: () {},
              onSelect: (name) => selected = name,
            ),
          ),
        );

        await tester.pumpWidget(buildVine());
        await tester.pumpAndSettle();

        // Both leaves are wrapped inside FallingSectionLeaf with expected keys.
        final fallAppunti = find.byKey(const ValueKey('fall-Appunti'));
        final fallScuola = find.byKey(const ValueKey('fall-Scuola'));
        expect(fallAppunti, findsOneWidget);
        expect(fallScuola, findsOneWidget);
        expect(
          tester.widget<FallingSectionLeaf>(fallAppunti).falling,
          isFalse,
        );
        expect(
          tester.widget<FallingSectionLeaf>(fallScuola).falling,
          isFalse,
        );
        // FallingSectionLeaf sits inside Positioned and wraps the leaf name.
        expect(
          find.ancestor(
            of: fallAppunti,
            matching: find.byType(Positioned),
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: fallAppunti,
            matching: find.text('Appunti'),
          ),
          findsOneWidget,
        );

        // Tap still invokes onSelect.
        await tester.tap(find.byKey(const ValueKey('vine-leaf-Appunti')));
        expect(selected, 'Appunti');

        // Long press invokes onSectionLongPress.
        await tester.longPress(find.byKey(const ValueKey('vine-leaf-Scuola')));
        expect(longPressed, 'Scuola');

        // Setting archivingSection triggers only that leaf's fall animation.
        await tester.pumpWidget(buildVine(archiving: 'Appunti'));
        await tester.pump();
        expect(
          tester.widget<FallingSectionLeaf>(fallAppunti).falling,
          isTrue,
        );
        expect(
          tester.widget<FallingSectionLeaf>(fallScuola).falling,
          isFalse,
        );
        await tester.pumpAndSettle();
        expect(animationEndCount, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
