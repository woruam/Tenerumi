import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/recovery_copies_dialog.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final font in {
      'VT323': 'fonts/VT323/VT323-Regular.ttf',
      'Inter': 'fonts/Inter/Inter-Variable.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
    }.entries) {
      await (FontLoader(font.key)..addFont(rootBundle.load(font.value))).load();
    }
  });
}

void main() {
  group('Section note date parsing and sorting', () {
    test('handles ISO, timezone offsets, DateTime, legacy time, and missing dates', () {
      final t1 = DateTime.utc(2026, 10, 10, 11, 0); // newest (11:00Z)
      final t2 = DateTime.utc(2026, 10, 10, 10, 0); // 12:00+02:00 == 10:00Z
      final t3 = DateTime.utc(2026, 10, 9, 8, 0); // DateTime
      final t4 = DateTime.utc(2026, 10, 8, 8, 0); // legacy int time
      final t5 = DateTime.utc(2026, 10, 7, 8, 0); // legacy int modifiedAt

      final original = <Map<String, dynamic>>[
        {'name': 'Invalid', 'modifiedAt': 'not-a-date'},
        {'name': 'LegacyIntModified', 'modifiedAt': t5.millisecondsSinceEpoch},
        {'name': 'Missing'},
        {'name': 'OffsetEarlier', 'modifiedAt': '2026-10-10T12:00:00+02:00'},
        {'name': 'HugeEpoch', 'time': 999999999999999999},
        {'name': 'DateTimeObj', 'modifiedAt': t3},
        {'name': 'Empty', 'modifiedAt': '   '},
        {'name': 'NewestUtc', 'modifiedAt': t1.toIso8601String()},
        {'name': 'LegacyTime', 'time': t4.millisecondsSinceEpoch},
      ];
      final snapshot = List<Map<String, dynamic>>.of(original);

      final sorted = sortSectionNotesByModifiedDesc(original);

      expect(original, orderedEquals(snapshot));
      expect(sorted.map((e) => e['name']).toList(), [
        'NewestUtc',
        'OffsetEarlier',
        'DateTimeObj',
        'LegacyTime',
        'LegacyIntModified',
        'Invalid',
        'Missing',
        'HugeEpoch',
        'Empty',
      ]);
      expect(parseSectionNoteModifiedAt({'modifiedAt': '2026-10-10T12:00:00+02:00'}), t2);
      expect(formatSectionNoteShortDate({'time': t4.millisecondsSinceEpoch}), '08/10/2026');
      expect(formatSectionNoteShortDate({'modifiedAt': 'invalid'}), isNull);
    });

    test('preserves relative order for ties across more than 32 entries', () {
      final entries = <Map<String, dynamic>>[
        for (var i = 0; i < 40; i++)
          {
            'name': 'Undated $i',
            'path': '',
          },
        for (var i = 0; i < 40; i++)
          {
            'name': 'SameDate $i',
            'modifiedAt': '2026-05-01T12:00:00Z',
          },
      ];

      final sorted = sortSectionNotesByModifiedDesc(entries);

      expect(
        sorted.take(40).map((e) => e['name']).toList(),
        [for (var i = 0; i < 40; i++) 'SameDate $i'],
      );
      expect(
        sorted.skip(40).map((e) => e['name']).toList(),
        [for (var i = 0; i < 40; i++) 'Undated $i'],
      );
    });
  });

  testWidgets(
    'SectionNotesList renders newest first and re-sorts when legacy metadata loads',
    (tester) async {
      final entries = <Map<String, dynamic>>[
        {
          'name': 'Vecchia',
          'path': '/tmp/old.xopp',
          'tag': 'Appunti',
          'modifiedAt': '2026-01-01T10:00:00Z',
        },
        {
          'name': 'Senza data',
          'path': '/tmp/undated.xopp',
          'tag': 'Appunti',
        },
        {
          'name': 'Legacy poi nuova',
          'path': '/tmp/legacy.xopp',
          'tag': 'Appunti',
        },
        {
          'name': 'Media',
          'path': '/tmp/mid.xopp',
          'tag': 'Appunti',
          'modifiedAt': '2026-06-01T10:00:00Z',
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SectionNotesList(
              entries: entries,
              fallbackIcon: Icons.description,
              onTapEntry: (_) {},
              metadataLoader: (entry, stillVisible) async {
                if (entry['path'] == '/tmp/legacy.xopp') {
                  return {'modifiedAt': '2026-12-01T10:00:00Z'};
                }
                return null;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      double dy(String label) => tester.getTopLeft(find.text(label)).dy;

      expect(dy('Legacy poi nuova'), lessThan(dy('Media')));
      expect(dy('Media'), lessThan(dy('Vecchia')));
      expect(dy('Vecchia'), lessThan(dy('Senza data')));
      // Original input list must remain untouched.
      expect(entries.first['name'], 'Vecchia');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpenPage hides recovery banner in sections, sorts with search, preserves storage order, and supports dialog restore/delete',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      late Directory tempDir;
      late File recoveryFile;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('osi-sec-recovery-');
        recoveryFile = File('${tempDir.path}/recover.xopp');
        final doc = XppFile.empty(title: 'Copia recuperabile', tag: 'Scuola');
        await recoveryFile.writeAsBytes(await doc.toUint8ListAsync());
      });
      addTearDown(() async {
        await tester.runAsync(() => tempDir.delete(recursive: true));
      });

      final initialRecent = <Map<String, dynamic>>[
        {
          'name': 'Appunto vecchio',
          'path': '',
          'tag': 'Scuola',
          'modifiedAt': '2026-01-10T09:00:00Z',
        },
        {
          'name': 'Appunto senza data',
          'path': '',
          'tag': 'Scuola',
        },
        {
          'name': 'Appunto recente',
          'path': '',
          'tag': 'Scuola',
          'modifiedAt': '2026-12-10T09:00:00Z',
        },
        {
          'name': 'Appunto intermedio',
          'path': '',
          'tag': 'Scuola',
          'modifiedAt': '2026-06-10T09:00:00Z',
        },
      ];

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode(initialRecent),
        AutosaveStore.indexKey: jsonEncode([
          {
            'id': 'rec-1',
            'key': 'k-rec-1',
            'localId': 'loc-1',
            'title': 'Copia recuperabile',
            'path': recoveryFile.path,
            'time': DateTime.utc(2026, 12, 19, 10).millisecondsSinceEpoch,
          },
          {
            'id': 'rec-2',
            'key': 'k-rec-2',
            'localId': 'loc-2',
            'title': 'Copia da eliminare',
            'path': 'blob:deadbeef',
            'time': DateTime.utc(2026, 12, 18, 10).millisecondsSinceEpoch,
          },
        ]),
      });

      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => ThemeController(initialLanguage: 'it'),
          child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
            home: const OpenPage(restoreWorkspace: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Home drawer exposes the discrete recovery action.
      final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
      scaffoldState.openDrawer();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-recovery-copies')), findsOneWidget);
      Navigator.of(tester.element(find.byType(Drawer))).pop();
      await tester.pumpAndSettle();

      // Open section 'Tutti' via 'home-all-notes': banner is also hidden there.
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      expect(find.text('Copia recuperabile'), findsNothing);
      expect(find.text('Copia da eliminare'), findsNothing);
      expect(
        find.byKey(const ValueKey('section-recovery-copies')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Open section 'Scuola': persistent top recovery banner is gone.
      await tester.tap(find.byKey(const ValueKey('vine-leaf-Scuola')));
      await tester.pumpAndSettle();

      expect(find.text('Copia recuperabile'), findsNothing);
      expect(find.text('Copia da eliminare'), findsNothing);
      expect(
        find.byKey(const ValueKey('section-recovery-copies')),
        findsOneWidget,
      );

      double dy(String label) => tester.getTopLeft(find.text(label)).dy;
      expect(dy('Appunto recente'), lessThan(dy('Appunto intermedio')));
      expect(dy('Appunto intermedio'), lessThan(dy('Appunto vecchio')));
      expect(dy('Appunto vecchio'), lessThan(dy('Appunto senza data')));

      // Search preserves descending order with undated entries last.
      await tester.tap(find.byTooltip('Cerca tra gli appunti...'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Appunto');
      await tester.pumpAndSettle();
      expect(dy('Appunto recente'), lessThan(dy('Appunto intermedio')));
      expect(dy('Appunto intermedio'), lessThan(dy('Appunto vecchio')));
      expect(dy('Appunto vecchio'), lessThan(dy('Appunto senza data')));

      // Storage order in RecentDocuments must remain unchanged.
      final stored = await tester.runAsync(RecentDocuments.list);
      expect(
        stored!.map((e) => e['name']).toList(),
        initialRecent.map((e) => e['name']).toList(),
      );

      // Open the recovery dialog and test cancel + confirmed delete.
      await tester.tap(find.byKey(const ValueKey('section-recovery-copies')));
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryCopiesDialog), findsOneWidget);
      expect(find.text('Copia recuperabile'), findsOneWidget);
      expect(find.text('Copia da eliminare'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('delete-recovery-k-rec-2')));
      await tester.pumpAndSettle();
      expect(find.text('Elimina copia di recupero'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(find.text('Copia da eliminare'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('delete-recovery-k-rec-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Elimina'));
      await tester.pumpAndSettle();
      expect(find.text('Copia da eliminare'), findsNothing);
      expect(find.text('Copia recuperabile'), findsOneWidget);
      expect(
        (await tester.runAsync(AutosaveStore.list))!.map((e) => e['key']),
        ['k-rec-1'],
      );

      // Restore the remaining copy from the dialog.
      await tester.tap(find.text('Copia recuperabile'));
      for (var i = 0; i < 60 && find.byType(CanvasPage).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      expect(find.byType(CanvasPage), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
