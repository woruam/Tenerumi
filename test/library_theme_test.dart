import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/main.dart';
import 'package:xournalpp/src/globals.dart';

void main() {
  testWidgets('home and filtered notes follow system brightness in place', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'app_language': 'it',
      PreferencesKeys.kRecentFiles: jsonEncode([
        {'name': 'Fisica', 'path': '/fisica.xopp', 'tag': 'Scuola'},
        {'name': 'Riunione', 'path': '/riunione.xopp', 'tag': 'Lavoro'},
      ]),
    });
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(const XournalppMobile());
    await tester.pumpAndSettle();

    Brightness background() {
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      final theme = Theme.of(tester.element(find.byType(Scaffold)));
      return ThemeData.estimateBrightnessForColor(
        scaffold.backgroundColor ?? theme.scaffoldBackgroundColor,
      );
    }

    expect(background(), Brightness.light);
    platform.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(background(), Brightness.dark);
    await tester.tap(find.byKey(const ValueKey('vine-leaf-Scuola')));
    await tester.pumpAndSettle();
    expect(background(), Brightness.dark);
    expect(find.text('Fisica'), findsOneWidget);
    expect(find.byType(FilterChip), findsNothing);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(background(), Brightness.light);
    expect(find.text('Fisica'), findsOneWidget);
    expect(find.text('Riunione'), findsNothing);
    expect(find.text('Lavoro'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
