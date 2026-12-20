import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/controllers/workspace_controller.dart';
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/canvas_toolbar.dart';
import 'package:xournalpp/widgets/document_navigator.dart';
import 'package:xournalpp/widgets/layers_panel.dart';
import 'package:xournalpp/widgets/unified_toolbar.dart';

class _AutosaveSpy extends CanvasController {
  _AutosaveSpy() : super(autosaveEnabled: false);

  int flushCalls = 0;

  @override
  Future<void> flushAutosave({bool compact = true}) async {
    flushCalls++;
  }
}

class _SpyWorkspace extends WorkspaceController {
  _SpyWorkspace(this.spy) : super(autosaveEnabled: false);

  final _AutosaveSpy spy;

  @override
  CanvasController get active => spy;

  @override
  void dispose() {
    spy.dispose();
    super.dispose();
  }
}

Future<void> _loadReviewFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())),
      );
    await loader.load();
  }

  await load('Inter', 'fonts/Inter/Inter-Variable.ttf');
  await load(
    'MaterialIcons',
    'build/unit_test_assets/fonts/MaterialIcons-Regular.otf',
  );
  await load(
    'FontAwesomeSolid',
    'build/unit_test_assets/packages/font_awesome_flutter/lib/fonts/Font-Awesome-7-Free-Solid-900.otf',
  );
  await load(
    'packages/font_awesome_flutter/FontAwesomeSolid',
    'build/unit_test_assets/packages/font_awesome_flutter/lib/fonts/Font-Awesome-7-Free-Solid-900.otf',
  );
}

Future<void> _saveScreenshot(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.5);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final dir = Directory('build');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('build/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'vertical three-dot menu groups layers, autosave, and document settings with state and accessibility',
    (tester) async {
      final spy = _AutosaveSpy()
        ..init(XppFile.empty(title: 'Note'))
        ..lastAutosave = DateTime(2026, 12, 20, 9, 5);
      final ws = _SpyWorkspace(spy);
      final theme = ThemeController();
      var layersOpened = 0;
      addTearDown(ws.dispose);
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeController>.value(value: theme),
            ChangeNotifierProvider<WorkspaceController>.value(value: ws),
          ],
          child: MaterialApp(
            home: Scaffold(
              appBar: UnifiedToolbar(
                onOpenFile: () {},
                onNavigationTap: () => layersOpened++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final menuBtn = find.byKey(const ValueKey('document-settings'));
      expect(menuBtn, findsOneWidget);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);
      expect(find.byKey(const ValueKey('layers-manager')), findsNothing);
      expect(find.byIcon(Icons.cloud_done_outlined), findsNothing);
      expect(find.byIcon(Icons.settings_outlined), findsNothing);
      expect(
        find.byKey(const ValueKey('document-menu-status-dot')),
        findsNothing,
      );
      expect(tester.getSize(menuBtn).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(menuBtn).height, greaterThanOrEqualTo(48));

      // Healthy autosave -> open menu, verify grouped items and status text.
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('layers-manager')), findsOneWidget);
      expect(find.byKey(const ValueKey('autosave-status')), findsOneWidget);
      expect(find.text('Livelli'), findsOneWidget);
      expect(find.text('Autosalvataggio'), findsOneWidget);
      expect(
        find.text('Copia di recupero aggiornata alle 09:05'),
        findsOneWidget,
      );
      for (final label in [
        'Menù circolare della penna',
        'Espandi pagina (destra / basso)',
        'Cerca sul Web / Browser',
        'Elimina pagina corrente',
        'Salva',
        'Salva come XOPP',
        'Esporta PDF',
        'Apri file',
      ]) {
        expect(find.text(label), findsOneWidget);
      }

      // Tap Livelli inside dropdown.
      await tester.tap(find.byKey(const ValueKey('layers-manager')));
      await tester.pumpAndSettle();
      expect(layersOpened, 1);

      // Tap Autosalvataggio inside dropdown -> flushes and shows SnackBar.
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autosave-status')));
      await tester.pumpAndSettle();
      expect(spy.flushCalls, 1);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.textContaining('Autosalvataggio attivo.'),
        findsOneWidget,
      );
      ScaffoldMessenger.of(tester.element(menuBtn)).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      // Syncing state exposes status dot + tooltip.
      spy.autosaving = true;
      spy.notifyListeners();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('document-menu-status-dot')),
        findsOneWidget,
      );
      expect(
        find.byTooltip('Altre azioni · Autosalvataggio in corso'),
        findsOneWidget,
      );
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      expect(find.text('Autosalvataggio in corso…'), findsOneWidget);
      await tester.tapAt(const Offset(10, 400));
      await tester.pumpAndSettle();

      // Error state exposes red status dot + tooltip + error SnackBar.
      spy.autosaving = false;
      spy.autosaveError = 'Disco pieno';
      spy.notifyListeners();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('document-menu-status-dot')),
        findsOneWidget,
      );
      expect(
        find.byTooltip('Altre azioni · Autosalvataggio fallito'),
        findsOneWidget,
      );
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      expect(
        find.text('Autosalvataggio fallito: Disco pieno'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('autosave-status')));
      await tester.pumpAndSettle();
      expect(spy.flushCalls, 2);
      expect(
        find.text('Autosalvataggio non riuscito: Disco pieno'),
        findsOneWidget,
      );

      // Saving disables Livelli inside the menu.
      spy.autosaveError = null;
      spy.savingFile = true;
      spy.notifyListeners();
      await tester.pump();
      await tester.tap(menuBtn);
      await tester.pump(const Duration(milliseconds: 300));
      final layersItem = tester.widget<PopupMenuItem<String>>(
        find.byKey(const ValueKey('layers-manager')),
      );
      expect(layersItem.enabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'layers menu item falls back to LayersPanel when onNavigationTap is null',
    (tester) async {
      final spy = _AutosaveSpy()..init(XppFile.empty(title: 'Sheet'));
      final ws = _SpyWorkspace(spy);
      final theme = ThemeController();
      addTearDown(ws.dispose);
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeController>.value(value: theme),
            ChangeNotifierProvider<WorkspaceController>.value(value: ws),
          ],
          child: const MaterialApp(home: Scaffold(appBar: UnifiedToolbar())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('document-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('layers-manager')));
      await tester.pumpAndSettle();
      expect(find.byType(LayersPanel), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'floating tab bar and toolbar islands have strictly uniform margins and touch targets',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = ThemeController();
      final doc = XppFile.empty(title: 'Analisi I');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ThemeController>.value(
          value: theme,
          child: MaterialApp(
            home: WorkspacePage(initialFile: doc, autosaveEnabled: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Floating tab bar equal margins on all 4 sides.
      final areaRect = tester.getRect(
        find.byKey(const ValueKey('workspace-tab-bar-area')),
      );
      final pillRect = tester.getRect(
        find.byKey(const ValueKey('workspace-floating-tab-bar')),
      );
      expect(pillRect.top - areaRect.top, closeTo(8.0, 0.01));
      expect(areaRect.bottom - pillRect.bottom, closeTo(8.0, 0.01));
      expect(pillRect.left - areaRect.left, closeTo(8.0, 0.01));
      expect(areaRect.right - pillRect.right, closeTo(8.0, 0.01));
      expect(pillRect.height, closeTo(48.0, 0.01));
      expect(areaRect.height, closeTo(WorkspacePage.tabRowHeight, 0.01));

      // Toolbar islands uniform outer margins and gaps.
      final barRect = tester.getRect(find.byType(CanvasToolbar));
      final historyRect = tester.getRect(
        find.byKey(const ValueKey('toolbar-island-history')),
      );
      final inkRect = tester.getRect(
        find.byKey(const ValueKey('toolbar-island-ink')),
      );
      final pageRect = tester.getRect(
        find.byKey(const ValueKey('toolbar-island-page')),
      );
      expect(barRect.height, closeTo(CanvasToolbar.toolbarHeight, 0.01));
      for (final rect in [historyRect, inkRect, pageRect]) {
        expect(rect.top - barRect.top, closeTo(8.0, 0.01));
        expect(barRect.bottom - rect.bottom, closeTo(8.0, 0.01));
        expect(rect.height, closeTo(48.0, 0.01));
      }
      expect(historyRect.left - barRect.left, closeTo(8.0, 0.01));
      expect(inkRect.left - historyRect.right, closeTo(8.0, 0.01));
      expect(pageRect.left - inkRect.right, closeTo(8.0, 0.01));

      // Right action aligns on the same 8dp right gridline as floating tab bar.
      final menuRect = tester.getRect(
        find.byKey(const ValueKey('document-settings')),
      );
      expect(barRect.right - menuRect.right, closeTo(8.0, 0.01));
      expect(menuRect.top - barRect.top, closeTo(8.0, 0.01));
      expect(barRect.bottom - menuRect.bottom, closeTo(8.0, 0.01));

      // Every IconButton in toolbar and tab bar has >= 48x48 touch target.
      for (final tooltip in [
        'Penna',
        'Evidenziatore',
        'Forme Geometriche',
        'Gomma',
        'Lazo',
        'Mano (Modalità Sicura)',
        'Annulla',
        'Ripristina',
        'Importa PDF',
        'Torna alla libreria',
        'Dividi Schermo',
        'Nuova scheda',
      ]) {
        final buttonFinder = find.ancestor(
          of: find.byTooltip(tooltip),
          matching: find.byType(IconButton),
        );
        final targetFinder = buttonFinder.evaluate().isNotEmpty
            ? buttonFinder.first
            : find.byTooltip(tooltip);
        final size = tester.getSize(targetFinder);
        expect(
          size.width,
          greaterThanOrEqualTo(48.0),
          reason: '$tooltip width was ${size.width}',
        );
        expect(
          size.height,
          greaterThanOrEqualTo(48.0),
          reason: '$tooltip height was ${size.height}',
        );
      }

      // Opening DocumentNavigator via menu places it flush below the tab bar area.
      await tester.tap(find.byKey(const ValueKey('document-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('layers-manager')));
      await tester.pumpAndSettle();
      final navRect = tester.getRect(find.byType(DocumentNavigator));
      expect(navRect.top, closeTo(areaRect.bottom, 0.01));

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'floating tab bar respects landscape safe area and renders cleanly on narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = ThemeController();
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ThemeController>.value(
          value: theme,
          child: MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 780),
                padding: EdgeInsets.only(top: 24, left: 20, right: 12),
              ),
              child: WorkspacePage(
                initialFile: XppFile.empty(title: 'Appunto molto lungo di prova'),
                autosaveEnabled: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final areaRect = tester.getRect(
        find.byKey(const ValueKey('workspace-tab-bar-area')),
      );
      final pillRect = tester.getRect(
        find.byKey(const ValueKey('workspace-floating-tab-bar')),
      );
      expect(pillRect.left - areaRect.left, closeTo(20.0, 0.01));
      expect(areaRect.right - pillRect.right, closeTo(12.0, 0.01));
      expect(pillRect.top - areaRect.top, closeTo(8.0, 0.01));
      expect(areaRect.bottom - pillRect.bottom, closeTo(8.0, 0.01));
      expect(find.byKey(const ValueKey('document-settings')), findsOneWidget);
      final scrollRect = tester.getRect(
        find.byKey(const ValueKey('toolbar-scroll-area')),
      );
      final menuRect = tester.getRect(
        find.byKey(const ValueKey('document-settings')),
      );
      expect(menuRect.left - scrollRect.right, closeTo(8.0, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'generates synthetic review screenshots for light, dark, pureBlack, menu, phone, and split',
    (tester) async {
      await _loadReviewFonts();
      final platform = tester.platformDispatcher;
      addTearDown(platform.clearPlatformBrightnessTestValue);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> captureScenario({
        required String name,
        required Size size,
        required Brightness brightness,
        bool pureBlack = false,
        bool openMenu = false,
        bool enableSplit = false,
        bool autosaveError = false,
      }) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        platform.platformBrightnessTestValue = brightness;
        final theme = ThemeController();
        await theme.setPureBlack(pureBlack);
        final key = GlobalKey();
        final file = XppFile.empty(title: 'Botanica');
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: ChangeNotifierProvider<ThemeController>.value(
              value: theme,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                home: WorkspacePage(initialFile: file, autosaveEnabled: false),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final ws = tester
            .element(find.byType(CanvasPage))
            .read<WorkspaceController>();
        if (enableSplit) {
          ws.addDocument(XppFile.empty(title: 'Schemi'));
          ws.toggleSplit();
          await tester.pumpAndSettle();
        }
        if (autosaveError) {
          ws.active.autosaveError = 'Spazio esaurito';
          ws.active.notifyListeners();
          await tester.pumpAndSettle();
        }
        if (openMenu) {
          await tester.tap(find.byKey(const ValueKey('document-settings')));
          await tester.pumpAndSettle();
        }
        final pillColor =
            (tester
                        .widget<DecoratedBox>(
                          find.byKey(
                            const ValueKey('workspace-floating-tab-bar'),
                          ),
                        )
                        .decoration
                    as BoxDecoration)
                .color;
        final expectedPalette = BotanicalPalette.forBrightness(brightness);
        expect(
          pillColor,
          pureBlack ? expectedPalette.surface : expectedPalette.surfaceRaised,
        );
        await _saveScreenshot(tester, key, name);
        await tester.pumpWidget(const SizedBox());
        theme.dispose();
      }

      await captureScenario(
        name: 'canvas-light-tablet',
        size: const Size(1024, 680),
        brightness: Brightness.light,
      );
      await captureScenario(
        name: 'canvas-dark-tablet',
        size: const Size(1024, 680),
        brightness: Brightness.dark,
      );
      await captureScenario(
        name: 'canvas-light-menu-open',
        size: const Size(1024, 680),
        brightness: Brightness.light,
        openMenu: true,
        autosaveError: true,
      );
      await captureScenario(
        name: 'canvas-dark-phone',
        size: const Size(380, 780),
        brightness: Brightness.dark,
      );
      await captureScenario(
        name: 'canvas-light-split',
        size: const Size(1024, 680),
        brightness: Brightness.light,
        enableSplit: true,
      );
      await captureScenario(
        name: 'canvas-dark-pureblack',
        size: const Size(1024, 680),
        brightness: Brightness.dark,
        pureBlack: true,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
