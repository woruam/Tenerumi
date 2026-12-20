import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';
import 'package:xournalpp/widgets/section_vine.dart';

class _ThrowingPathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      throw StateError('Simulated storage failure');
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw StateError('Simulated storage failure');
  @override
  Future<String?> getTemporaryPath() async =>
      throw StateError('Simulated storage failure');
}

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
  bool disableAnimations = false,
  bool wrapInRoute = false,
}) async {
  final theme = ThemeController();
  await theme.setLanguage('it');
  final Widget home = wrapInRoute
      ? Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const ValueKey('push-open-page'),
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => const OpenPage(restoreWorkspace: false),
                    ),
                  );
                },
                child: const Text('Apri'),
              ),
            ),
          ),
        )
      : const OpenPage(restoreWorkspace: false);

  await tester.pumpWidget(
    ChangeNotifierProvider<ThemeController>.value(
      value: theme,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: MaterialApp(
          locale: const Locale('it'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: ThemeData(brightness: Brightness.light, useMaterial3: true),
          home: home,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (wrapInRoute) {
    await tester.tap(find.byKey(const ValueKey('push-open-page')));
    await tester.pumpAndSettle();
  }
}

Future<void> _triggerSectionAction(
  WidgetTester tester,
  String sectionName, {
  required String actionKey,
  bool expectConfirmDialog = false,
  String? confirmButtonText,
  bool isCancelButton = false,
}) async {
  await tester.longPress(find.byKey(ValueKey<String>('vine-leaf-$sectionName')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey<String>(actionKey)));
  if (expectConfirmDialog) {
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    final buttonFinder = isCancelButton
        ? find.widgetWithText(TextButton, confirmButtonText!)
        : find.widgetWithText(FilledButton, confirmButtonText!);
    await tester.tap(buttonFinder);
  }
  await tester.pump();
  await tester.pump();
}

Future<void> _expectFallBeforeReflow(
  WidgetTester tester,
  String sectionName, {
  required Offset initialCenter,
  required bool expectArchive,
  bool checkReentrancy = false,
}) async {
  final fallFinder = find.byKey(ValueKey<String>('fall-$sectionName'));
  final leafFinder = find.byKey(ValueKey<String>('vine-leaf-$sectionName'));

  // Immediately after triggering removal, vine keeps the leaf for the fall.
  final startVine = tester.widget<SectionVine>(find.byType(SectionVine));
  expect(
    startVine.archivingSection,
    sectionName,
    reason: '$sectionName should start falling via archivingSection',
  );
  expect(
    startVine.sections,
    contains(sectionName),
    reason: '$sectionName must stay in sections during fall (no premature reflow)',
  );
  expect(fallFinder, findsOneWidget);
  expect(
    tester.widget<FallingSectionLeaf>(fallFinder).falling,
    isTrue,
    reason: 'FallingSectionLeaf($sectionName) should be falling=true',
  );

  // Mid-fall: leaf visibly moves downward and stays in sections.
  await tester.pump(const Duration(milliseconds: 360));
  final midVine = tester.widget<SectionVine>(find.byType(SectionVine));
  expect(
    midVine.sections,
    contains(sectionName),
    reason: '$sectionName must still be in sections at 360ms',
  );
  final midCenter = tester.getCenter(leafFinder);
  expect(
    midCenter.dy,
    greaterThan(initialCenter.dy + 2.0),
    reason: '$sectionName should visually drop downward during fall',
  );

  if (checkReentrancy) {
    // Tapping the falling leaf or "+ Nuova sezione" during fall must be ignored.
    await tester.tap(leafFinder, warnIfMissed: false);
    await tester.tap(find.byKey(const ValueKey('vine-add')), warnIfMissed: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('section-action-archive')), findsNothing);
    expect(find.byKey(const ValueKey('section-action-delete')), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    // Still mid-fall on the target leaf (no premature removal).
    expect(
      tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
      sectionName,
    );
  }

  // Late-fall: leaf fades before disappearing.
  await tester.pump(const Duration(milliseconds: 300));
  final opacity = tester.widget<Opacity>(
    find
        .ancestor(
          of: leafFinder,
          matching: find.byType(Opacity),
        )
        .first,
  );
  expect(
    opacity.opacity,
    lessThan(1.0),
    reason: '$sectionName should fade out before disappearing',
  );

  // Complete animation and settle.
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pumpAndSettle();

  expect(
    find.byKey(ValueKey<String>('vine-leaf-$sectionName')),
    findsNothing,
    reason: '$sectionName leaf should be gone after fall finishes',
  );
  expect(
    tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
    isNull,
    reason: 'archivingSection must reset to null after $sectionName completes',
  );
  if (expectArchive) {
    expect(await ArchivedSections.isArchived(sectionName), isTrue);
  } else {
    expect(await NoteTags.load(), isNot(contains(sectionName)));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  testWidgets('3 consecutive archives all animate fall before reflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    SharedPreferences.setMockInitialValues({
      'app_language': 'it',
      PreferencesKeys.kRecentFiles: jsonEncode([
        {
          'name': 'Nota Scuola',
          'path': '/scuola.xopp',
          'tag': 'Scuola',
          'modifiedAt': '2026-10-10T10:00:00Z',
        },
      ]),
    });

    await _pumpOpenPage(tester);

    // 1. Archive empty leaf Appunti
    final appuntiCenter = tester.getCenter(
      find.byKey(const ValueKey('vine-leaf-Appunti')),
    );
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-archive',
    );
    await _expectFallBeforeReflow(
      tester,
      'Appunti',
      initialCenter: appuntiCenter,
      expectArchive: true,
      checkReentrancy: true,
    );

    // 2. Archive non-empty leaf Scuola (with confirm dialog)
    final scuolaCenter = tester.getCenter(
      find.byKey(const ValueKey('vine-leaf-Scuola')),
    );
    await _triggerSectionAction(
      tester,
      'Scuola',
      actionKey: 'section-action-archive',
      expectConfirmDialog: true,
      confirmButtonText: 'Archivia',
    );
    await _expectFallBeforeReflow(
      tester,
      'Scuola',
      initialCenter: scuolaCenter,
      expectArchive: true,
    );

    // 3. Archive empty leaf Lavoro
    final lavoroCenter = tester.getCenter(
      find.byKey(const ValueKey('vine-leaf-Lavoro')),
    );
    await _triggerSectionAction(
      tester,
      'Lavoro',
      actionKey: 'section-action-archive',
    );
    await _expectFallBeforeReflow(
      tester,
      'Lavoro',
      initialCenter: lavoroCenter,
      expectArchive: true,
    );

    expect(await ArchivedSections.load(), ['Appunti', 'Scuola', 'Lavoro']);
    expect(await RecentDocuments.list(), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('3 consecutive deletes all animate fall before reflow and keep notes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    SharedPreferences.setMockInitialValues({
      'app_language': 'it',
      PreferencesKeys.kRecentFiles: jsonEncode([
        {
          'name': 'Nota Scuola',
          'path': '/scuola.xopp',
          'tag': 'Scuola',
          'modifiedAt': '2026-10-10T10:00:00Z',
        },
      ]),
    });

    await _pumpOpenPage(tester);

    for (final name in ['Appunti', 'Scuola', 'Lavoro']) {
      final center = tester.getCenter(
        find.byKey(ValueKey<String>('vine-leaf-$name')),
      );
      await _triggerSectionAction(
        tester,
        name,
        actionKey: 'section-action-delete',
        expectConfirmDialog: true,
        confirmButtonText: 'Elimina',
      );
      await _expectFallBeforeReflow(
        tester,
        name,
        initialCenter: center,
        expectArchive: false,
        checkReentrancy: name == 'Appunti',
      );
    }

    expect(await NoteTags.load(), isEmpty);
    final deletedKeys = await CriticalData.read(NoteTags.deletedKey) as List;
    expect(deletedKeys, ['appunti', 'scuola', 'lavoro']);
    expect(await RecentDocuments.list(), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('mixed archive -> delete -> archive all animate fall before reflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    SharedPreferences.setMockInitialValues({
      'app_language': 'it',
      PreferencesKeys.kRecentFiles: jsonEncode([
        {
          'name': 'Nota Lavoro',
          'path': '/lavoro.xopp',
          'tag': 'Lavoro',
          'modifiedAt': '2026-10-12T10:00:00Z',
        },
      ]),
    });

    await _pumpOpenPage(tester);

    // 1. Archive empty Appunti
    final c1 = tester.getCenter(find.byKey(const ValueKey('vine-leaf-Appunti')));
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-archive',
    );
    await _expectFallBeforeReflow(
      tester,
      'Appunti',
      initialCenter: c1,
      expectArchive: true,
    );

    // 2. Delete empty Scuola
    final c2 = tester.getCenter(find.byKey(const ValueKey('vine-leaf-Scuola')));
    await _triggerSectionAction(
      tester,
      'Scuola',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    await _expectFallBeforeReflow(
      tester,
      'Scuola',
      initialCenter: c2,
      expectArchive: false,
    );

    // 3. Archive non-empty Lavoro
    final c3 = tester.getCenter(find.byKey(const ValueKey('vine-leaf-Lavoro')));
    await _triggerSectionAction(
      tester,
      'Lavoro',
      actionKey: 'section-action-archive',
      expectConfirmDialog: true,
      confirmButtonText: 'Archivia',
    );
    await _expectFallBeforeReflow(
      tester,
      'Lavoro',
      initialCenter: c3,
      expectArchive: true,
    );

    expect(await ArchivedSections.load(), ['Appunti', 'Lavoro']);
    expect(await NoteTags.load(), isNot(contains('Scuola')));
    expect(await RecentDocuments.list(), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling confirm dialog leaves leaf intact and next removal animates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    SharedPreferences.setMockInitialValues({
      'app_language': 'it',
      PreferencesKeys.kRecentFiles: jsonEncode([
        {
          'name': 'Nota Scuola',
          'path': '/scuola.xopp',
          'tag': 'Scuola',
          'modifiedAt': '2026-10-10T10:00:00Z',
        },
      ]),
    });

    await _pumpOpenPage(tester);

    // Cancel delete confirmation on empty Appunti.
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Annulla',
      isCancelButton: true,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
    expect(await NoteTags.load(), contains('Appunti'));

    // Cancel archive confirmation on non-empty Scuola.
    await _triggerSectionAction(
      tester,
      'Scuola',
      actionKey: 'section-action-archive',
      expectConfirmDialog: true,
      confirmButtonText: 'Annulla',
      isCancelButton: true,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsOneWidget);
    expect(await ArchivedSections.isArchived('Scuola'), isFalse);

    // Now confirm delete on Appunti and confirm it still animates.
    final center = tester.getCenter(
      find.byKey(const ValueKey('vine-leaf-Appunti')),
    );
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    await _expectFallBeforeReflow(
      tester,
      'Appunti',
      initialCenter: center,
      expectArchive: false,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion archives and deletes immediately without fall delay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    await _pumpOpenPage(tester, disableAnimations: true);

    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-archive',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsNothing);
    expect(await ArchivedSections.isArchived('Appunti'), isTrue);

    await _triggerSectionAction(
      tester,
      'Scuola',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsNothing);
    expect(await NoteTags.load(), isNot(contains('Scuola')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('back pop during fall persists confirmed delete once without errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    await _pumpOpenPage(tester, wrapInRoute: true);

    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    expect(
      tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
      'Appunti',
    );

    await tester.pump(const Duration(milliseconds: 200));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(await NoteTags.load(), isNot(contains('Appunti')));
    final deletedKeys = await CriticalData.read(NoteTags.deletedKey) as List;
    expect(deletedKeys.where((e) => e == 'appunti'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('storage error rolls back falling leaf and keeps subsequent removals animating', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    await _pumpOpenPage(tester);

    final originalProvider = PathProviderPlatform.instance;
    final appuntiCenter = tester.getCenter(
      find.byKey(const ValueKey('vine-leaf-Appunti')),
    );

    // 1. Archive fails during commit -> leaf stays visible and resets.
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-archive',
    );
    PathProviderPlatform.instance = _ThrowingPathProvider();
    try {
      await tester.pump(FallingSectionLeaf.duration);
      await tester.pumpAndSettle();
    } finally {
      PathProviderPlatform.instance = originalProvider;
    }

    expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
    expect(
      tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
      isNull,
    );
    expect(await ArchivedSections.isArchived('Appunti'), isFalse);

    // 2. Delete fails during commit -> leaf stays visible and resets.
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    PathProviderPlatform.instance = _ThrowingPathProvider();
    try {
      await tester.pump(FallingSectionLeaf.duration);
      await tester.pumpAndSettle();
    } finally {
      PathProviderPlatform.instance = originalProvider;
    }

    expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
    expect(
      tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
      isNull,
    );
    expect(await NoteTags.load(), contains('Appunti'));

    // 3. Subsequent retry succeeds with full fall animation.
    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-archive',
    );
    await _expectFallBeforeReflow(
      tester,
      'Appunti',
      initialCenter: appuntiCenter,
      expectArchive: true,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('safety timer commits once even if animation callback never fires', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _loadFonts(tester);

    final theme = ThemeController();
    await theme.setLanguage('it');
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeController>.value(
        value: theme,
        child: const MaterialApp(
          locale: Locale('it'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: TickerMode(
            enabled: false,
            child: OpenPage(restoreWorkspace: false),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    await _triggerSectionAction(
      tester,
      'Appunti',
      actionKey: 'section-action-delete',
      expectConfirmDialog: true,
      confirmButtonText: 'Elimina',
    );
    expect(
      tester.widget<SectionVine>(find.byType(SectionVine)).archivingSection,
      'Appunti',
    );

    // Wait past FallingSectionLeaf.duration + safety margin (350ms).
    await tester.pump(
      FallingSectionLeaf.duration + const Duration(milliseconds: 450),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsNothing);
    final deletedKeys = await CriticalData.read(NoteTags.deletedKey) as List;
    expect(deletedKeys.where((e) => e == 'appunti'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('FallingSectionLeaf with reduced motion calls onEnd post-frame, not during build', (
    tester,
  ) async {
    var endCalls = 0;
    var duringBuild = false;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                duringBuild = true;
                final widget = FallingSectionLeaf(
                  falling: true,
                  onEnd: () {
                    expect(duringBuild, isFalse);
                    endCalls++;
                  },
                  child: const SizedBox(width: 80, height: 60),
                );
                duringBuild = false;
                return widget;
              },
            ),
          ),
        ),
      ),
    );
    // Still check that onEnd wasn't invoked before post-frame completed.
    expect(endCalls, 1);
    await tester.pump(const Duration(milliseconds: 200));
    expect(endCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
