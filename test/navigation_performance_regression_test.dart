import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/controllers/workspace_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/compat/audio_platform_stub.dart'
    if (dart.library.io) 'package:xournalpp/src/compat/audio_platform_io.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/workspace_session.dart';
import 'package:xournalpp/widgets/botanical_note_opening_overlay.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';

import 'document_storage_test.dart' show TestDocumentsProvider;

Widget _localizedApp({
  required ThemeController theme,
  required Widget home,
  NavigatorObserver? observer,
}) {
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
      navigatorObservers: observer == null ? const [] : [observer],
      home: home,
    ),
  );
}

class _PendingPicker extends FilePickerPlatform {
  Completer<PlatformFile?>? pending;
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => (pending ??= Completer<PlatformFile?>()).future;
}

class _CountingPopObserver extends NavigatorObserver {
  int pops = 0;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pops++;
    super.didPop(route, previousRoute);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  testWidgets(
    'clean single-tab WorkspacePage enables PopScope.canPop and clears session on system back',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('osi-nav-clean-'),
      ))!;
      final prevProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevProvider;
        await tester.runAsync(() => dir.delete(recursive: true));
      });

      final file = XppFile.empty(title: 'Pulita');
      await tester.runAsync(
        () => WorkspaceSession.save({
          'tabs': [
            {'id': file.documentId, 'title': file.title, 'blank': true},
          ],
          'primary': 0,
        }),
      );

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        _localizedApp(
          theme: theme,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => WorkspacePage(
                      initialFile: file,
                      autosaveEnabled: false,
                    ),
                  ),
                ),
                child: const Text('Apri'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Apri'));
      await tester.pumpAndSettle();

      final popScope = tester.widget<PopScope>(
        find.descendant(
          of: find.byType(WorkspacePage),
          matching: find.byWidgetPredicate((w) => w is PopScope),
        ),
      );
      expect(popScope.canPop, isTrue);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(WorkspacePage), findsNothing);
      final restored = await tester.runAsync(() => WorkspaceSession.restore());
      expect(restored, isNull);
    },
  );

  testWidgets(
    'WorkspacePage disables PopScope.canPop for dirty, saving, error, recovered, audio and multi-tab states',
    (tester) async {
      debugAudioPlatformAvailableOverride = true;
      addTearDown(() => debugAudioPlatformAvailableOverride = null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('online.xournal.mobile/audio'),
            (call) async {
              if (call.method == 'start') return null;
              if (call.method == 'stop') {
                return {
                  'bytes': Uint8List.fromList([1, 2, 3]),
                  'duration': 500,
                  'cleanup': false,
                };
              }
              return null;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('online.xournal.mobile/audio'),
              null,
            );
      });

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        _localizedApp(
          theme: theme,
          home: WorkspacePage(
            initialFile: XppFile.empty(title: 'Singola'),
            autosaveEnabled: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      bool currentCanPop() => tester
          .widget<PopScope>(
            find.descendant(
              of: find.byType(WorkspacePage),
              matching: find.byWidgetPredicate((w) => w is PopScope),
            ),
          )
          .canPop;

      final ws = tester
          .element(find.byType(CanvasPage))
          .read<WorkspaceController>();
      final ctrl = ws.active;

      expect(currentCanPop(), isTrue);

      // Direct dirty mutation without notifyListeners must still lock pop.
      ctrl.hasUnsavedChanges = true;
      await tester.pump();
      expect(currentCanPop(), isFalse);

      ctrl.hasUnsavedChanges = false;
      await tester.pump();
      expect(currentCanPop(), isTrue);

      // Active saving blocks pop.
      ctrl.savingFile = true;
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isFalse);

      ctrl.savingFile = false;
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isTrue);

      // Active autosaving blocks pop.
      ctrl.autosaving = true;
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isFalse);

      ctrl.autosaving = false;
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isTrue);

      // Autosave error blocks pop.
      ctrl.autosaveError = 'disk full';
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isFalse);

      ctrl.autosaveError = null;
      ctrl.notifyListeners();
      await tester.pump();
      expect(currentCanPop(), isTrue);

      // Active audio recording blocks pop.
      await ctrl.audio.start();
      await tester.pump();
      expect(currentCanPop(), isFalse);
      await ctrl.audio.stop();
      ctrl.hasUnsavedChanges = false;
      await tester.pump();
      expect(currentCanPop(), isTrue);

      // Multiple clean tabs still block immediate pop.
      final second = XppFile.empty(title: 'Seconda');
      ws.addDocument(second);
      await tester.pump();
      expect(currentCanPop(), isFalse);

      // Direct removal of the second tab safely detaches listeners and restores canPop.
      ws.removeDocument(second);
      await tester.pump();
      expect(currentCanPop(), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'back arrow pops clean WorkspacePage immediately without double pop on rapid taps',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('osi-nav-arrow-'),
      ))!;
      final prevProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevProvider;
        await tester.runAsync(() => dir.delete(recursive: true));
      });

      final observer = _CountingPopObserver();
      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        _localizedApp(
          theme: theme,
          observer: observer,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => WorkspacePage(
                      initialFile: XppFile.empty(title: 'Freccia'),
                      autosaveEnabled: false,
                    ),
                  ),
                ),
                child: const Text('Apri'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Apri'));
      await tester.pumpAndSettle();

      final backButton = find.byIcon(Icons.arrow_back_outlined);
      await tester.tap(backButton);
      await tester.tap(backButton, warnIfMissed: false);
      // Do not wait for extra external frames; pop starts immediately.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(observer.pops, 1);
      expect(find.text('Apri'), findsOneWidget);
      expect(find.byType(WorkspacePage), findsNothing);
      expect(await tester.runAsync(() => WorkspaceSession.restore()), isNull);
    },
  );

  testWidgets(
    'dirty single-tab note protects Cancel and pops cleanly after Discard',
    (tester) async {
      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        _localizedApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => WorkspacePage(
                      initialFile: XppFile.empty(title: 'Sporca'),
                      autosaveEnabled: false,
                    ),
                  ),
                ),
                child: const Text('Apri'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Apri'));
      await tester.pumpAndSettle();

      final ctrl = tester
          .element(find.byType(CanvasPage))
          .read<WorkspaceController>()
          .active;
      ctrl.hasUnsavedChanges = true;
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Modifiche non salvate'), findsOneWidget);

      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Modifiche non salvate'), findsOneWidget);

      await tester.tap(find.text('Chiudi senza salvare'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsNothing);
    },
  );

  testWidgets(
    'OpenPage pauses metadata loading while opening and guards double taps',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('osi-open-guard-'),
      ))!;
      final prevProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevProvider;
        await tester.runAsync(() => dir.delete(recursive: true));
      });

      final filePath = '${dir.path}/grande.xopp';
      final note = XppFile.empty(title: 'Nota grande')..tag = 'Appunti';
      await tester.runAsync(
        () async => File(filePath).writeAsBytes(await note.toUint8ListAsync()),
      );

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Nota grande',
            'path': filePath,
            'tag': 'Appunti',
            'preview': '',
          },
        ]),
      });

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();

      // Double tap rapidly on the note row before parsing completes.
      await tester.tap(find.text('Nota grande'));
      await tester.pump();
      // Immediate visual feedback appears on the tapped row and botanical overlay while opening.
      expect(
        find.descendant(
          of: find.byType(SectionNotesList),
          matching: find.byKey(
            const ValueKey('section-note-opening-indicator'),
          ),
        ),
        findsOneWidget,
      );
      expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BotanicalNoteOpeningOverlay),
          matching: find.text('Nota grande'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(SectionNotesList),
          matching: find.text('Nota grande'),
        ),
        warnIfMissed: false,
      );

      // Let the isolate finish parsing and simulated frames advance.
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(WorkspacePage).evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      // Only one WorkspacePage route must be pushed.
      expect(find.byType(WorkspacePage), findsOneWidget);

      // Pop back once and verify we land straight on OpenPage (no duplicate route).
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsNothing);
      expect(find.byType(OpenPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SectionNotesList pauses metadata loading when metadataActiveListenable is false and resumes when true',
    (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);
      final calls = <String>[];
      final entry = <String, dynamic>{
        'name': 'Lezione',
        'path': '/tmp/lezione.xopp',
        'tag': 'Appunti',
        'preview': '',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SectionNotesList(
              entries: [entry],
              fallbackIcon: Icons.description,
              metadataActiveListenable: active,
              onTapEntry: (_) {},
              metadataLoader: (e, stillVisible) async {
                calls.add(e['path'] as String);
                return {'modifiedAt': '2026-10-08T10:00:00Z'};
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      active.value = true;
      await tester.pumpAndSettle();
      expect(calls, ['/tmp/lezione.xopp']);
    },
  );

  testWidgets(
    'SectionNotesList preserves row State when a unique-path entry moves index',
    (tester) async {
      final a = <String, dynamic>{
        'name': 'Prima',
        'path': '/tmp/a.xopp',
        'tag': 'Appunti',
        'preview': '',
        'modifiedAt': '2026-10-08T10:00:00Z',
      };
      final b = <String, dynamic>{
        'name': 'Seconda',
        'path': '/tmp/b.xopp',
        'tag': 'Appunti',
        'preview': '',
        'modifiedAt': '2026-10-08T10:05:00Z',
      };
      var loads = 0;

      Future<Map<String, dynamic>?> loader(
        Map<String, dynamic> e,
        bool Function() stillVisible,
      ) async {
        loads++;
        return null;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SectionNotesList(
              entries: [a, b],
              fallbackIcon: Icons.description,
              metadataLoader: loader,
              onTapEntry: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final loadsBefore = loads;
      final elementBefore = tester.element(find.text('Prima'));

      // Reorder list as RecentDocuments.save does when moving a saved note to the end.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SectionNotesList(
              entries: [b, a],
              fallbackIcon: Icons.description,
              metadataLoader: loader,
              onTapEntry: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final elementAfter = tester.element(find.text('Prima'));

      expect(loads, loadsBefore);
      expect(elementAfter, same(elementBefore));
    },
  );

  testWidgets(
    'OpenPage reactivates metadata when workspace completes even if a dialog covers home',
    (tester) async {
      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {'name': 'Vuota', 'path': '', 'tag': 'Appunti', 'preview': ''},
        ]),
      });

      await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();

      final metadataActive = tester
          .widget<SectionNotesList>(find.byType(SectionNotesList))
          .metadataActiveListenable!;
      expect(metadataActive.value, isTrue);

      await tester.tap(find.text('Vuota'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsOneWidget);
      expect(metadataActive.value, isFalse);

      // Push a dialog directly on top of the workspace's navigator, then remove
      // the workspace route so OpenPage is NOT isCurrent when completed fires.
      final openContext = tester.element(
        find.byType(OpenPage, skipOffstage: false),
      );
      final navigator = Navigator.of(openContext);
      final workspaceRoute = ModalRoute.of(
        tester.element(find.byType(WorkspacePage)),
      )!;
      unawaited(
        showDialog<void>(
          context: openContext,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Dialogo sopra home'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Chiudi'),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      navigator.removeRoute(workspaceRoute);
      await tester.pumpAndSettle();

      expect(find.text('Dialogo sopra home'), findsOneWidget);
      expect(metadataActive.value, isTrue);

      await tester.tap(find.text('Chiudi'));
      await tester.pumpAndSettle();
      expect(find.byType(OpenPage), findsOneWidget);
      expect(metadataActive.value, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpenPage keeps metadata paused if a new open is pending when previous workspace completes',
    (tester) async {
      final previousPicker = FilePickerPlatform.instance;
      final picker = _PendingPicker();
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      final theme = ThemeController(initialLanguage: 'it');
      addTearDown(theme.dispose);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {'name': 'Vuota', 'path': '', 'tag': 'Appunti', 'preview': ''},
        ]),
      });

      await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();

      final metadataActive = tester
          .widget<SectionNotesList>(find.byType(SectionNotesList))
          .metadataActiveListenable!;

      await tester.tap(find.text('Vuota'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacePage), findsOneWidget);
      expect(metadataActive.value, isFalse);

      // Start popping the workspace route, and before its reverse transition
      // completes, trigger a new device-file open on OpenPage.
      final openContext = tester.element(
        find.byType(OpenPage, skipOffstage: false),
      );
      final workspaceRoute = ModalRoute.of(
        tester.element(find.byType(WorkspacePage)),
      )!;
      Navigator.of(openContext).pop();
      await tester.pump();
      expect(workspaceRoute.isCurrent, isFalse);

      // Tap Open file on the underlying OpenPage while the route is still animating.
      final openFileBtn = find.byKey(
        const ValueKey('home-open-file'),
        skipOffstage: false,
      );
      tester.widget<ButtonStyleButton>(openFileBtn).onPressed!.call();
      await tester.pump();

      // Finish the reverse transition of the previous workspace route.
      await tester.pump(const Duration(milliseconds: 500));
      // Metadata must stay paused while the new open is still pending.
      expect(metadataActive.value, isFalse);

      // Cancel the pending open: metadata resumes cleanly and refreshes.
      picker.pending!.complete(null);
      await tester.pumpAndSettle();
      expect(metadataActive.value, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
