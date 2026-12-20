import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';

Widget _buildTestApp({
  required GlobalKey<ScaffoldMessengerState> messengerKey,
  required GlobalKey<NavigatorState> navigatorKey,
  required Widget home,
  bool accessibleNavigation = false,
}) {
  return MaterialApp(
    navigatorKey: navigatorKey,
    scaffoldMessengerKey: messengerKey,
    navigatorObservers: [AppSnackBarObserver(messengerKey)],
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        accessibleNavigation: accessibleNavigation,
      ),
      child: child ?? const SizedBox.shrink(),
    ),
    home: home,
  );
}

void main() {
  test('resolveAppSnackBarDuration handles defaults and accessibility', () {
    expect(resolveAppSnackBarDuration(), kAppSnackBarDuration);
    expect(
      resolveAppSnackBarDuration(hasAction: true),
      kAppSnackBarActionDuration,
    );
    expect(
      resolveAppSnackBarDuration(isError: true),
      kAppSnackBarErrorDuration,
    );
    expect(
      resolveAppSnackBarDuration(accessibleNavigation: true),
      kAppSnackBarAccessibleDuration,
    );
    expect(
      resolveAppSnackBarDuration(hasAction: true, accessibleNavigation: true),
      kAppSnackBarAccessibleDuration,
    );
    expect(
      resolveAppSnackBarDuration(isError: true, accessibleNavigation: true),
      kAppSnackBarAccessibleErrorDuration,
    );
    expect(
      resolveAppSnackBarDuration(
        duration: const Duration(seconds: 2),
        isError: true,
        accessibleNavigation: true,
      ),
      const Duration(seconds: 2),
    );
  });

  testWidgets('standard SnackBar auto-dismisses after default duration', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    showAppSnackBar(pageContext, content: const Text('Nota eliminata'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Nota eliminata'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);

    await tester.pump(kAppSnackBarDuration + const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('SnackBar with action auto-dismisses instead of persisting', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;
    var restored = 0;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    showAppSnackBar(
      pageContext,
      content: const Text('Sezione archiviata'),
      action: SnackBarAction(
        label: 'Ripristina',
        onPressed: () => restored++,
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.persist, isFalse);
    expect(bar.duration, kAppSnackBarActionDuration);
    expect(find.text('Ripristina'), findsOneWidget);

    // Still visible after 4s (standard timeout), gone after 5s action timeout.
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(restored, 0);
  });

  testWidgets('SnackBar action callback still fires when tapped before timeout',
      (tester) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;
    var undoCount = 0;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    showAppSnackBar(
      pageContext,
      content: const Text('Foglio ridimensionato'),
      action: SnackBarAction(
        label: 'Annulla',
        onPressed: () => undoCount++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    expect(undoCount, 1);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('error SnackBar stays longer and still auto-dismisses', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    showAppSnackBar(
      pageContext,
      content: const Text('Errore salvataggio'),
      isError: true,
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.persist, isFalse);
    expect(bar.duration, kAppSnackBarErrorDuration);

    await tester.pump(kAppSnackBarDuration);
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('accessible navigation extends timeout and still auto-dismisses',
      (tester) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        accessibleNavigation: true,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    showAppSnackBar(
      pageContext,
      content: const Text('Sezione archiviata'),
      action: SnackBarAction(
        label: 'Annulla',
        onPressed: () {},
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.persist, isFalse);
    expect(bar.duration, kAppSnackBarAccessibleDuration);

    await tester.pump(kAppSnackBarActionDuration);
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
    'multiple consecutive SnackBars replace immediately with zero backlog',
    (tester) async {
      final messengerKey = GlobalKey<ScaffoldMessengerState>();
      final navigatorKey = GlobalKey<NavigatorState>();
      late BuildContext pageContext;

      await tester.pumpWidget(
        _buildTestApp(
          messengerKey: messengerKey,
          navigatorKey: navigatorKey,
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Text('Home');
              },
            ),
          ),
        ),
      );

      // Same-turn consecutive calls.
      showAppSnackBar(pageContext, content: const Text('Primo'));
      showAppSnackBar(pageContext, content: const Text('Secondo'));
      showAppSnackBar(
        pageContext,
        content: const Text('Terzo'),
        action: SnackBarAction(label: 'Annulla', onPressed: () {}),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Primo'), findsNothing);
      expect(find.text('Secondo'), findsNothing);
      expect(find.text('Terzo'), findsOneWidget);

      // Replace an already-visible SnackBar with a newer one.
      showAppSnackBar(pageContext, content: const Text('Quarto'));
      await tester.pump();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Terzo'), findsNothing);
      expect(find.text('Quarto'), findsOneWidget);

      // Dismissing the active SnackBar leaves nothing behind.
      messengerKey.currentState!.removeCurrentSnackBar();
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets('raw queued backlog is cleared before showing latest SnackBar', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    final messenger = ScaffoldMessenger.of(pageContext);
    messenger.showSnackBar(const SnackBar(content: Text('Vecchio 1')));
    messenger.showSnackBar(const SnackBar(content: Text('Vecchio 2')));
    await tester.pumpAndSettle();

    showAppSnackBar(pageContext, content: const Text('Nuovo'));
    await tester.pumpAndSettle();
    expect(find.text('Nuovo'), findsOneWidget);
    expect(find.text('Vecchio 1'), findsNothing);
    expect(find.text('Vecchio 2'), findsNothing);

    messenger.removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('navigation clears SnackBars on PageRoute changes but not dialogs',
      (tester) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    // Push a dialog -> SnackBar stays visible.
    showAppSnackBar(pageContext, content: const Text('Visibile'));
    await tester.pumpAndSettle();
    expect(find.text('Visibile'), findsOneWidget);

    showDialog<void>(
      context: pageContext,
      builder: (dialogContext) => const AlertDialog(title: Text('Dialog')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Dialog'), findsOneWidget);
    expect(find.text('Visibile'), findsOneWidget);

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Visibile'), findsOneWidget);

    // Push a PageRoute -> clears active & queued SnackBars.
    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Sezione')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sezione'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // Show on section page, then pop back to home -> cleared.
    showAppSnackBar(
      navigatorKey.currentContext!,
      content: const Text('Messaggio sezione'),
      action: SnackBarAction(label: 'Annulla', onPressed: () {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('Messaggio sezione'), findsOneWidget);

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('progress SnackBar persists until closed and handle is safe', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    late BuildContext pageContext;

    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: messengerKey,
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const Text('Home');
            },
          ),
        ),
      ),
    );

    final handle = showAppProgressSnackBar(
      pageContext,
      content: const Text('Caricamento file...'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Caricamento file...'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isTrue);

    // Remains visible past normal auto-dismiss durations.
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(find.text('Caricamento file...'), findsOneWidget);

    // Closing the active handle removes it cleanly.
    handle.close();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    // If replaced by a newer SnackBar, closing the stale handle is a safe no-op.
    final staleHandle = showAppProgressSnackBar(
      pageContext,
      content: const Text('Operazione in corso...'),
    );
    await tester.pumpAndSettle();
    showAppSnackBar(pageContext, content: const Text('Errore improvviso'));
    await tester.pumpAndSettle();
    expect(find.text('Errore improvviso'), findsOneWidget);

    staleHandle.close();
    await tester.pumpAndSettle();
    expect(find.text('Errore improvviso'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'OpenPage clears SnackBars on home <-> section, Tutti, and search transitions',
    (tester) async {
      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Appunto 1',
            'path': '/a1.xopp',
            'tag': 'Scuola',
            'modifiedAt': '2026-10-10T10:00:00Z',
          },
        ]),
      });

      final messengerKey = GlobalKey<ScaffoldMessengerState>();
      final theme = ThemeController();
      await theme.setLanguage('it');
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ThemeController>.value(
          value: theme,
          child: MaterialApp(
            scaffoldMessengerKey: messengerKey,
            locale: const Locale('it'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const OpenPage(restoreWorkspace: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> showHomeOrPageSnack(String label) async {
        showAppSnackBarWithMessenger(
          messengerKey.currentState,
          content: Text(label),
          action: SnackBarAction(label: 'Annulla', onPressed: () {}),
        );
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
      }

      // Home -> Section leaf (_openSection('Scuola'))
      await showHomeOrPageSnack('Avviso home 1');
      await tester.tap(find.text('Scuola'));
      await tester.pumpAndSettle();
      expect(find.text('Appunto 1'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Section -> Home (_returnToHome)
      await showHomeOrPageSnack('Avviso sezione');
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-all-notes')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Home -> Tutti (_openSection('Tutti'))
      await showHomeOrPageSnack('Avviso home 2');
      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();
      expect(find.text('Appunto 1'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Tutti -> Home (_returnToHome)
      await showHomeOrPageSnack('Avviso tutti');
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-all-notes')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Home -> Search (setState view switch)
      await showHomeOrPageSnack('Avviso home 3');
      await tester.tap(find.byTooltip('Cerca tra gli appunti...'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Search opened from home -> close (_returnToHome)
      await showHomeOrPageSnack('Avviso ricerca');
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-all-notes')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
