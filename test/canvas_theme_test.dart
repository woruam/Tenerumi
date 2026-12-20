import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/controllers/workspace_controller.dart';
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppFile.dart';

void main() {
  testWidgets('changing workspace brightness preserves paper and pen state', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    final file = XppFile.empty();
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ThemeController(),
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: WorkspacePage(initialFile: file, autosaveEnabled: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final page = find.byType(CanvasPage);
    final settings = find.byKey(const ValueKey('document-settings'));
    final canvas = tester.element(page).read<WorkspaceController>().active;
    canvas.penColor = Colors.purple;
    canvas.penWidth = 4.5;
    final tools = Map.of(canvas.toolData);
    final paper = file.pages!.first.background!.toXmlElement().toXmlString();
    final dirty = canvas.hasUnsavedChanges;
    for (final mode in [Brightness.light, Brightness.dark, Brightness.light]) {
      platform.platformBrightnessTestValue = mode;
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(settings)).brightness, mode);
      expect(
        tester.element(page).read<WorkspaceController>().active,
        same(canvas),
      );
      expect(canvas.file, same(file));
      expect(file.pages!.first.background!.toXmlElement().toXmlString(), paper);
      expect(canvas.penColor, Colors.purple);
      expect(canvas.penWidth, 4.5);
      expect(canvas.toolData, tools);
      expect(canvas.hasUnsavedChanges, dirty);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
