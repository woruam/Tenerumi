import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/main.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'app_language': 'it'}));

  testWidgets(
    'vine shows initial sections, persists created section, filters notes and handles back',
    (tester) async {
      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      await tester.pumpWidget(const XournalppMobile());
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Lavoro')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Tutti')), findsNothing);
      expect(find.text('Nuova nota'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('vine-add')));
      await tester.tap(find.byKey(const ValueKey('vine-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Università');
      await tester.tap(find.text('Crea'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vine-leaf-Università')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // Restart the app and confirm the newly created section persists.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const XournalppMobile());
      await tester.pumpAndSettle();

      final newLeaf = find.byKey(const ValueKey('vine-leaf-Università'));
      expect(newLeaf, findsOneWidget);
      await tester.ensureVisible(newLeaf);
      await tester.tap(newLeaf);
      await tester.pumpAndSettle();

      expect(newLeaf, findsNothing);
      expect(find.text('Tutti gli appunti'), findsNothing);
      expect(find.text('Nessun documento qui'), findsOneWidget);
      expect(find.text('Nuova nota'), findsOneWidget);

      await tester.tap(find.text('Nuova nota'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NoteTagPicker>(find.byType(NoteTagPicker)).value,
        'Università',
      );
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Lavoro')), findsOneWidget);
      expect(newLeaf, findsOneWidget);
      expect(find.byKey(const ValueKey('vine-add')), findsOneWidget);
      expect(find.text('Nuova nota'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'many 40-char sections scroll cleanly on a narrow phone without overflow',
    (tester) async {
      final longTags = List.generate(
        12,
        (i) =>
            'Sezione ${(i + 1).toString().padLeft(2, '0')} '.padRight(40, 'a'),
      );
      expect(
        longTags.every((t) => t.length == 40 && NoteTags.normalize(t) == t),
        isTrue,
      );
      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kNoteTags: longTags,
      });

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      await tester.pumpWidget(const XournalppMobile());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vine-leaf-Tutti')), findsNothing);
      final addButton = find.byKey(const ValueKey('vine-add'));
      expect(addButton.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      final verticalScrollable = find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      );
      final lastLeaf = find.byKey(ValueKey('vine-leaf-${longTags.last}'));
      await tester.scrollUntilVisible(
        lastLeaf,
        300,
        scrollable: verticalScrollable.first,
      );
      await tester.pumpAndSettle();
      expect(lastLeaf, findsOneWidget);
      expect(tester.takeException(), isNull);

      await Scrollable.ensureVisible(tester.element(lastLeaf), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(lastLeaf);
      await tester.pumpAndSettle();
      expect(find.text('Nuova nota'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Nuova nota'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(addButton);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Nuova sezione');
      await tester.tap(find.text('Crea'));
      await tester.pumpAndSettle();
      final addedLeaf = find.byKey(const ValueKey('vine-leaf-Nuova sezione'));
      expect(addedLeaf.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'leaf label uses compact box, Times New Roman fallback chain, and leaves add button unchanged',
    (tester) async {
      tester.view.physicalSize = const Size(448, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SectionVine(
              sections: const ['Appunti'],
              onAdd: () {},
              onSelect: (tag) => selected = tag,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leaf = find.byKey(const ValueKey('vine-leaf-Appunti'));
      final leafSize = tester.getSize(leaf);
      final labelText = find.descendant(
        of: leaf,
        matching: find.text('Appunti'),
      );
      final textWidget = tester.widget<Text>(labelText);
      expect(textWidget.style?.fontFamily, 'Times New Roman');
      expect(textWidget.style?.fontFamilyFallback, const ['Times', 'serif']);
      expect(textWidget.style?.fontSize, closeTo(12.5, 0.01));
      expect(textWidget.maxLines, 2);

      final labelBox = find
          .ancestor(of: labelText, matching: find.byType(Container))
          .first;
      expect(
        tester.widget<Container>(labelBox).padding,
        const EdgeInsets.symmetric(horizontal: 3.5, vertical: 1.2),
      );

      final labelPositioned = tester.widget<Positioned>(
        find.ancestor(of: labelBox, matching: find.byType(Positioned)).first,
      );
      expect(labelPositioned.width, closeTo(leafSize.width * 0.50, 0.01));
      expect(
        labelPositioned.left! + labelPositioned.width! / 2,
        closeTo(leafSize.width * 0.50, 0.01),
      );

      final addText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('vine-add')),
          matching: find.text('Nuova sezione'),
        ),
      );
      expect(addText.style?.fontFamily, 'serif');

      await tester.tap(leaf);
      expect(selected, 'Appunti');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recoveryFiles bar is hidden on the vine home and in sections, accessible via dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        AutosaveStore.indexKey: jsonEncode([
          {
            'id': 'rec-1',
            'key': 'k-rec-1',
            'localId': 'loc-1',
            'title': 'Nota da recuperare',
            'path': 'blob:deadbeef',
            'time': 1700000000000,
          },
        ]),
      });

      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      await tester.pumpWidget(const XournalppMobile());
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
      expect(find.text('Nota da recuperare'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('home-all-notes')));
      await tester.pumpAndSettle();

      expect(find.text('Nota da recuperare'), findsNothing);
      final recoveryButton = find.byKey(const ValueKey('section-recovery-copies'));
      expect(recoveryButton, findsOneWidget);

      await tester.tap(recoveryButton);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Nota da recuperare'), findsOneWidget);

      await tester.tap(find.text('Chiudi'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Nota da recuperare'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
      expect(find.text('Nota da recuperare'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'first frame hides default vine until saved custom sections load, then shows all',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kNoteTags: ['Università', 'Progetti'],
      });

      tester.view.physicalSize = const Size(380, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      await tester.pumpWidget(const XournalppMobile());

      expect(find.byType(OpenPage), findsOneWidget);
      expect(find.byType(SectionVine), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsNothing);
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsNothing);
      expect(find.byKey(const ValueKey('vine-leaf-Lavoro')), findsNothing);

      await tester.pumpAndSettle();

      expect(find.byType(SectionVine), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Appunti')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Scuola')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Lavoro')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('vine-leaf-Università')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('vine-leaf-Progetti')), findsOneWidget);
      expect(find.byKey(const ValueKey('vine-leaf-Tutti')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'tendrils stay clear of leaf contours, add button and bounds across sizes and section counts',
    () {
      const counts = <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 20];
      const sizes = <Size>[
        Size(202, 500),
        Size(320, 640),
        Size(360, 740),
        Size(380, 800),
        Size(448, 480),
        Size(448, 900),
        Size(640, 800),
      ];

      for (final count in counts) {
        for (final size in sizes) {
          final report = debugInspectSectionVineGeometry(
            count: count,
            viewportSize: size,
          );
          final label = 'count=$count size=${size.width}x${size.height}';
          expect(report.overlapsLeaf, 0, reason: 'tendril under leaf ($label)');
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
          if (count > 0 && report.tendrilCount > 0) {
            expect(
              report.minLeafClearance,
              greaterThanOrEqualTo(4.5),
              reason: 'tendril too close to leaf ($label)',
            );
          }
          if (count == 0) {
            expect(report.tendrilCount, 2, reason: label);
          } else if (count >= 5) {
            expect(
              report.tendrilCount,
              greaterThanOrEqualTo(3),
              reason: 'expected graceful tendrils ($label)',
            );
          }
        }
      }
    },
  );

  testWidgets(
    'vine renders cleanly in light and dark themes across section counts and resizes',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      for (final brightness in <Brightness>[
        Brightness.light,
        Brightness.dark,
      ]) {
        final palette = BotanicalPalette.forBrightness(brightness);
        for (final size in <Size>[
          const Size(320, 640),
          const Size(448, 480),
          const Size(640, 800),
        ]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          for (final count in <int>[0, 3, 5, 6, 8]) {
            final sections = List<String>.generate(
              count,
              (i) => 'Sezione ${i + 1}',
            );
            String? selected;
            await tester.pumpWidget(
              MaterialApp(
                theme: palette.toThemeData(),
                home: Scaffold(
                  backgroundColor: palette.background,
                  body: SectionVine(
                    sections: sections,
                    onAdd: () {},
                    onSelect: (tag) => selected = tag,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            if (sections.isNotEmpty) {
              final firstLeaf = find.byKey(
                ValueKey<String>('vine-leaf-${sections.first}'),
              );
              await tester.ensureVisible(firstLeaf);
              await tester.tap(firstLeaf);
              expect(selected, sections.first);
            }
          }
        }
      }
    },
  );

  testWidgets(
    'reuses _lastLayout when geometry inputs match and recomputes on count or size change',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _loadFonts(tester);

      tester.view.physicalSize = const Size(448, 480);
      tester.view.devicePixelRatio = 1.0;

      Widget buildApp({
        required List<String> sections,
        required Brightness brightness,
        String addLabel = 'Nuova sezione',
      }) {
        final palette = BotanicalPalette.forBrightness(brightness);
        return MaterialApp(
          theme: palette.toThemeData(),
          home: Scaffold(
            backgroundColor: palette.background,
            body: SectionVine(
              sections: sections,
              addLabel: addLabel,
              onAdd: () {},
              onSelect: (_) {},
            ),
          ),
        );
      }

      final initialSections = const [
        'Appunti',
        'Auto',
        'Scuola',
        'Lavoro',
        'Seminario',
      ];

      await tester.pumpWidget(
        buildApp(sections: initialSections, brightness: Brightness.light),
      );
      await tester.pumpAndSettle();

      Element vineElement() => tester.element(find.byType(SectionVine));

      final layout1 = debugSectionVineLastLayout(vineElement());
      expect(debugSectionVineLayoutComputeCount(vineElement()), 1);
      expect(layout1, isNotNull);

      // Theme change and label change keep identical geometry inputs -> reuse.
      await tester.pumpWidget(
        buildApp(
          sections: initialSections,
          brightness: Brightness.dark,
          addLabel: 'Aggiungi',
        ),
      );
      await tester.pumpAndSettle();
      expect(debugSectionVineLayoutComputeCount(vineElement()), 1);
      expect(identical(debugSectionVineLastLayout(vineElement()), layout1), isTrue);

      // Section list rename with same count keeps geometry inputs -> reuse.
      await tester.pumpWidget(
        buildApp(
          sections: const ['A', 'B', 'C', 'D', 'E'],
          brightness: Brightness.dark,
          addLabel: 'Aggiungi',
        ),
      );
      await tester.pumpAndSettle();
      expect(debugSectionVineLayoutComputeCount(vineElement()), 1);
      expect(identical(debugSectionVineLastLayout(vineElement()), layout1), isTrue);

      // Changing section count recomputes layout.
      final sixSections = const ['A', 'B', 'C', 'D', 'E', 'F'];
      await tester.pumpWidget(
        buildApp(sections: sixSections, brightness: Brightness.dark),
      );
      await tester.pumpAndSettle();
      final layout2 = debugSectionVineLastLayout(vineElement());
      expect(debugSectionVineLayoutComputeCount(vineElement()), 2);
      expect(identical(layout2, layout1), isFalse);

      // Rebuild at same 6 sections & size reuses layout2.
      await tester.pumpWidget(
        buildApp(sections: sixSections, brightness: Brightness.light),
      );
      await tester.pumpAndSettle();
      expect(debugSectionVineLayoutComputeCount(vineElement()), 2);
      expect(identical(debugSectionVineLastLayout(vineElement()), layout2), isTrue);

      // Resizing height recomputes layout.
      tester.view.physicalSize = const Size(448, 800);
      await tester.pumpAndSettle();
      final layout3 = debugSectionVineLastLayout(vineElement());
      expect(debugSectionVineLayoutComputeCount(vineElement()), 3);
      expect(identical(layout3, layout2), isFalse);

      // Resizing width (changes scale and availableVirtualHeight) recomputes layout.
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      final layout4 = debugSectionVineLastLayout(vineElement());
      expect(debugSectionVineLayoutComputeCount(vineElement()), 4);
      expect(identical(layout4, layout3), isFalse);

      // Unrelated rebuild after resize reuses layout4.
      await tester.pumpWidget(
        buildApp(
          sections: sixSections,
          brightness: Brightness.dark,
          addLabel: 'Nuova',
        ),
      );
      await tester.pumpAndSettle();
      expect(debugSectionVineLayoutComputeCount(vineElement()), 4);
      expect(identical(debugSectionVineLastLayout(vineElement()), layout4), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
