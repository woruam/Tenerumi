import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/widgets/archived_sections_page.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/note_tag_picker.dart';

Widget _wrap({
  required Widget child,
  Locale locale = const Locale('it'),
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
}) {
  final palette = BotanicalPalette.forBrightness(brightness);
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: palette.toThemeData(),
      home: child,
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  group('ArchivedSections persistence', () {
    test('archives and restores case-insensitively without touching tags/files', () async {
      await CriticalData.write(PreferencesKeys.kNoteTags, ['Università']);
      await CriticalData.write(PreferencesKeys.kRecentFiles, [
        {'name': 'Nota 1', 'path': '/n1.xopp', 'tag': 'Università'},
      ]);

      expect(await ArchivedSections.load(), isEmpty);
      expect(await ArchivedSections.archive('  Università   '), 'Università');
      expect(await ArchivedSections.archive('università'), 'Università');
      expect(await ArchivedSections.isArchived('UNIVERSITÀ'), isTrue);
      expect(await ArchivedSections.load(), ['Università']);

      // Separate from active tags and recent files.
      expect(
        await CriticalData.read(PreferencesKeys.kNoteTags),
        ['Università'],
      );
      expect(
        await CriticalData.read(PreferencesKeys.kRecentFiles),
        hasLength(1),
      );

      // Invalid names rejected.
      for (final invalid in ['', ' ', 'Tutti', 'tutti', 'x' * 41]) {
        await expectLater(
          ArchivedSections.archive(invalid),
          throwsFormatException,
        );
      }

      expect(await ArchivedSections.restore('UNIVERSITÀ'), isTrue);
      expect(await ArchivedSections.restore('università'), isFalse);
      expect(await ArchivedSections.load(), isEmpty);
    });

    test('quarantines malformed archive data and preserves valid entries', () async {
      await CriticalData.write(
        ArchivedSections.storageKey,
        ['Valida', 42, 'valida', 'Tutti', '  '],
      );
      expect(await ArchivedSections.load(), ['Valida']);
      expect(
        jsonDecode(jsonEncode(await CriticalData.read(ArchivedSections.storageKey))),
        ['Valida'],
      );
    });
  });

  group('NoteTagPicker safety', () {
    testWidgets('does not assert when value is not in tags or tags is empty', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          child: Scaffold(
            body: NoteTagPicker(
              tags: const ['Scuola', 'Scuola', 'Lavoro'],
              value: 'Appunti', // deleted / missing
              hintText: 'Seleziona una sezione',
              helperText: 'Sezione attuale: Appunti (archiviata o rimossa)',
              onChanged: (_) {},
              onCreate: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Sezione attuale: Appunti (archiviata o rimossa)'), findsOneWidget);
      expect(find.text('Crea tag'), findsOneWidget);

      await tester.pumpWidget(
        _wrap(
          locale: const Locale('en'),
          child: Scaffold(
            body: NoteTagPicker(
              tags: const [],
              value: 'Appunti',
              onChanged: (_) {},
              onCreate: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('No sections available'), findsOneWidget);
      expect(find.text('Crea tag'), findsOneWidget);
    });

    testWidgets('create dialog blocks archived and duplicate sections and allows restore', (
      tester,
    ) async {
      String? dialogResult;
      String? restoredName;

      await tester.pumpWidget(
        _wrap(
          child: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showCreateNoteTagDialog(
                    context,
                    isSection: true,
                    existingSections: const ['Lavoro'],
                    archivedSections: const ['Fisica'],
                    onRestoreArchived: (name) async {
                      restoredName = name;
                      return name;
                    },
                    onCreateTag: (name) async => name,
                  );
                },
                child: const Text('Apri'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Apri'));
      await tester.pumpAndSettle();

      // Duplicate active section.
      await tester.enterText(find.byType(TextField), 'lavoro');
      await tester.tap(find.text('Crea'));
      await tester.pumpAndSettle();
      expect(find.text('Esiste già una sezione con questo nome.'), findsOneWidget);
      expect(dialogResult, isNull);

      // Archived section blocks invisible creation and offers restore.
      await tester.enterText(find.byType(TextField), 'fisica');
      await tester.tap(find.text('Crea'));
      await tester.pumpAndSettle();
      expect(
        find.text('“Fisica” è archiviata. Ripristinala dall’Archivio.'),
        findsOneWidget,
      );
      expect(dialogResult, isNull);

      await tester.tap(find.byKey(const ValueKey('create-tag-restore-archived')));
      await tester.pumpAndSettle();
      expect(restoredName, 'Fisica');
      expect(dialogResult, 'Fisica');
    });
  });

  group('ArchivedSectionsPage', () {
    testWidgets('shows localized empty states in IT/EN and light/dark themes', (
      tester,
    ) async {
      for (final locale in const [Locale('it'), Locale('en')]) {
        for (final brightness in const [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            _wrap(
              locale: locale,
              brightness: brightness,
              child: ArchivedSectionsPage(
                archivedSections: const [],
                recentFiles: const [],
                fallbackIcon: Icons.description_outlined,
                onRestoreSection: (_) async {},
                onDeleteSection: (_, _) async => true,
                onOpenNote: (_) async {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.text(
              locale.languageCode == 'it'
                  ? 'Nessuna sezione archiviata'
                  : 'No archived sections',
            ),
            findsOneWidget,
          );
        }
      }
    });

    testWidgets(
      'expands section, opens notes, handles restore double-tap, error, delete and reduced motion',
      (tester) async {
        final opened = <String>[];
        var restoreCalls = 0;
        var shouldFailRestore = true;
        final restoreCompleter = Completer<void>();

        await tester.pumpWidget(
          _wrap(
            disableAnimations: true,
            brightness: Brightness.dark,
            child: ArchivedSectionsPage(
              archivedSections: const ['Università', 'Vuota'],
              recentFiles: const [
                {
                  'name': 'Analisi 1',
                  'path': '/a1.xopp',
                  'tag': 'università',
                  'modifiedAt': '2026-10-10T10:00:00Z',
                },
                {
                  'name': 'Algebra',
                  'path': '/alg.xopp',
                  'tag': '  Università ',
                  'modifiedAt': '2026-10-12T10:00:00Z',
                },
              ],
              fallbackIcon: Icons.description_outlined,
              onRestoreSection: (name) async {
                restoreCalls++;
                if (shouldFailRestore) {
                  throw StateError('disk error');
                }
                await restoreCompleter.future;
              },
              onDeleteSection: (name, count) async {
                expect(name, 'Vuota');
                expect(count, 0);
                return true;
              },
              onOpenNote: (entry) async {
                opened.add(entry['name'] as String);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('2 appunti'), findsOneWidget);
        expect(find.text('0 appunti'), findsOneWidget);

        // Expand Università and open a note.
        await tester.tap(find.text('Università'));
        await tester.pumpAndSettle();
        expect(find.text('Algebra'), findsOneWidget);
        expect(find.text('Analisi 1'), findsOneWidget);
        await tester.tap(find.text('Algebra'));
        await tester.pumpAndSettle();
        expect(opened, ['Algebra']);

        // Failed restore keeps section visible and shows localized snackbar.
        await tester.tap(find.byKey(const ValueKey('restore-section-Università')));
        await tester.pumpAndSettle();
        expect(find.text('Impossibile ripristinare la sezione'), findsOneWidget);
        expect(find.byKey(const ValueKey('archived-section-Università')), findsOneWidget);

        // Successful restore is double-tap protected while in flight.
        shouldFailRestore = false;
        await tester.tap(find.byKey(const ValueKey('restore-section-Università')));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('restore-section-Università')),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(restoreCalls, 2);
        restoreCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('archived-section-Università')), findsNothing);

        // Delete empty archived section.
        await tester.tap(find.byKey(const ValueKey('delete-archived-section-Vuota')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('archive-empty-title')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
