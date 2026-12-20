import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';
import 'package:xournalpp/widgets/note_tag_picker.dart';
import 'package:xournalpp/widgets/section_vine.dart';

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

Future<void> _pumpOpenPage(
  WidgetTester tester, {
  String language = 'it',
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
}) async {
  final theme = ThemeController();
  await theme.setLanguage(language);
  await tester.pumpWidget(
    ChangeNotifierProvider<ThemeController>.value(
      value: theme,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: ThemeData(brightness: brightness, useMaterial3: true),
          home: const OpenPage(restoreWorkspace: false),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  testWidgets(
    'archive confirms non-empty section, falls before vine reflow, keeps notes in Tutti, and restores from drawer',
    (tester) async {
      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Appunto 1',
            'path': '/a1.xopp',
            'tag': 'scuola',
            'modifiedAt': '2026-10-10T10:00:00Z',
          },
          {
            'name': 'Appunto 2',
            'path': '/a2.xopp',
            'tag': '  Scuola ',
            'modifiedAt': '2026-10-11T10:00:00Z',
          },
        ]),
        AutosaveStore.indexKey: jsonEncode([
          {
            'id': 'rec-1',
            'key': 'k-rec-1',
            'localId': 'loc-1',
            'title': 'Recupero',
            'path': 'blob:deadbeef',
            'time': 1700000000000,
          },
        ]),
      });

      await _pumpOpenPage(tester);

      // File counts passed to SectionVine are normalized case-insensitively.
      final vine = tester.widget<SectionVine>(find.byType(SectionVine));
      expect(vine.fileCounts['Scuola'], 2);
      expect(vine.fileCounts['Appunti'], 0);
      expect(vine.fileCounts['Lavoro'], 0);

      // Drawer contains Archive, Recovery copies, and App info.
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-archive')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer-recovery-copies')), findsOneWidget);
      expect(find.text('Info App'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Long press Scuola -> Archivia -> explicit confirmation with count.
      await tester.longPress(find.byKey(const ValueKey('vine-leaf-Scuola')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('section-action-archive')));
      await tester.pumpAndSettle();
      expect(find.text('Archiviare “Scuola”?'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('2 appunti'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('Tutti gli appunti'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Archivia'));
      await tester.pump();

      // During fall animation, Scuola is still in SectionVine.sections (no premature reflow).
      final fallingVine = tester.widget<SectionVine>(find.byType(SectionVine));
      expect(fallingVine.archivingSection, 'Scuola');
      expect(fallingVine.sections, contains('Scuola'));

      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.widget<SectionVine>(find.byType(SectionVine)).sections,
        contains('Scuola'),
      );

      // Finish leaf fall: now archived and removed from home vine.
      await tester.pump(FallingSectionLeaf.duration);
      await tester.pumpAndSettle();

      expect(await ArchivedSections.isArchived('Scuola'), isTrue);
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsNothing);
      expect(await RecentDocuments.list(), hasLength(2));

      // Creating a section with archived name is blocked (no invisible leaf).
      await tester.tap(find.byKey(const ValueKey('vine-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'scuola');
      await tester.tap(find.text('Crea'));
      await tester.pumpAndSettle();
      expect(
        find.text('“Scuola” è archiviata. Ripristinala dall’Archivio.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();

      // Notes remain accessible in Tutti gli appunti.
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      expect(find.text('Appunto 1'), findsOneWidget);
      expect(find.text('Appunto 2'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Open Archive from drawer, inspect notes, and restore Scuola.
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer-archive')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('archived-section-Scuola')), findsOneWidget);
      await tester.tap(find.text('Scuola'));
      await tester.pumpAndSettle();
      expect(find.text('Appunto 1'), findsOneWidget);
      expect(find.text('Appunto 2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('restore-section-Scuola')));
      await tester.pumpAndSettle();
      expect(await ArchivedSections.isArchived('Scuola'), isFalse);
      expect(find.byKey(const ValueKey('archive-empty-title')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reduced motion archives immediately and delete section removes only section while preserving files',
    (tester) async {
      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'File Lavoro',
            'path': '/lav.xopp',
            'tag': 'Lavoro',
            'modifiedAt': '2026-10-12T10:00:00Z',
          },
        ]),
      });

      await _pumpOpenPage(tester, disableAnimations: true);

      // Archive empty section Scuola with reduced motion: immediate removal.
      await tester.longPress(find.byKey(const ValueKey('vine-leaf-Scuola')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('section-action-archive')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsNothing);
      expect(await ArchivedSections.isArchived('Scuola'), isTrue);

      // Delete non-empty section Lavoro: confirms name + count + file stays in Tutti.
      await tester.longPress(find.byKey(const ValueKey('vine-leaf-Lavoro')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('section-action-delete')));
      await tester.pumpAndSettle();
      expect(find.text('Eliminare la sezione “Lavoro”?'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('1 appunto'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('Tutti gli appunti'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Elimina'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vine-leaf-Lavoro')), findsNothing);
      expect(await NoteTags.load(), isNot(contains('Lavoro')));
      expect(await RecentDocuments.list(), hasLength(1));

      // File remains visible in Tutti gli appunti.
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      expect(find.text('File Lavoro'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deleting Appunti and all sections never asserts in New Note or Change Tag and does not recreate Appunti',
    (tester) async {
      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Orfana',
            'path': '/orfana.xopp',
            'tag': 'Appunti',
            'modifiedAt': '2026-10-12T10:00:00Z',
          },
        ]),
      });

      await NoteTags.deleteSection('Appunti');
      await NoteTags.deleteSection('Scuola');
      await NoteTags.deleteSection('Lavoro');

      await _pumpOpenPage(tester);
      expect(tester.widget<SectionVine>(find.byType(SectionVine)).sections, isEmpty);

      // Go to Tutti gli appunti and open New Note dialog: must NOT assert or recreate Appunti.
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      expect(find.text('Orfana'), findsOneWidget);

      await tester.tap(find.text('Nuova nota'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final picker = tester.widget<NoteTagPicker>(find.byType(NoteTagPicker));
      expect(picker.tags, isEmpty);
      expect(picker.value, isNull);
      expect(find.text('Nessuna sezione disponibile'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();

      // Long press orphan note -> Cambia tag: must NOT assert or recreate Appunti.
      await tester.longPress(find.text('Orfana'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cambia tag'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Sezione attuale: Appunti (archiviata o rimossa)'), findsOneWidget);
      final saveButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Salva'),
      );
      expect(saveButton.onPressed, isNull);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();

      // Appunti must still be tombstoned (never silently recreated).
      expect(await NoteTags.load(), isEmpty);
      expect(await CriticalData.read(NoteTags.deletedKey), contains('appunti'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('English drawer labels render cleanly in dark theme', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    SharedPreferences.setMockInitialValues({'app_language': 'en'});
    await _pumpOpenPage(tester, language: 'en', brightness: Brightness.dark);

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('App info'), findsOneWidget);
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();
    expect(find.text('No archived sections'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
