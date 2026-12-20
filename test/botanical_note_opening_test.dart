import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, MethodCall, MethodChannel, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/main.dart' show XournalppMobile;
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/pages/OpenPage.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/XppLayer.dart';
import 'package:xournalpp/src/editing_tool.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/src/workspace_session.dart';
import 'package:xournalpp/widgets/botanical_note_opening_overlay.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_library_card.dart';
import 'package:xournalpp/widgets/progressive_document_page.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';
import 'package:xournalpp/widgets/unified_toolbar.dart';

import 'document_storage_test.dart' show TestDocumentsProvider;

// 1x1 sage-tinted PNG used as a synthetic thumbnail payload.
const String _kSyntheticThumbnailBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==';

Widget _localizedApp({
  required Widget home,
  ThemeController? theme,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('it'),
  bool disableAnimations = false,
}) {
  final palette = BotanicalPalette.forBrightness(brightness);
  final Widget child = MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: palette.toThemeData(),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: inner!,
    ),
    home: home,
  );
  if (theme == null) return child;
  return ChangeNotifierProvider<ThemeController>.value(
    value: theme,
    child: child,
  );
}

class _ControlledPicker extends FilePickerPlatform {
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

final class _SlowReadPlatformFile extends PlatformFile {
  _SlowReadPlatformFile({
    required this.name,
    required this.uri,
    required this.bytesReady,
    required this.bytes,
  });

  @override
  final String name;
  @override
  final Uri uri;
  final Completer<void> bytesReady;
  final Uint8List bytes;

  @override
  Never get xFile => throw UnimplementedError('xFile is unused in this test');

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async {
    await bytesReady.future;
    return bytes;
  }

  @override
  Stream<Uint8List> readAsByteStream() async* {
    await bytesReady.future;
    yield bytes;
  }
}

Future<void> _loadAppFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final font in {
      'Inter': 'fonts/Inter/Inter-Variable.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
    }.entries) {
      await (FontLoader(font.key)..addFont(rootBundle.load(font.value))).load();
    }
  });
}

Future<ui.Image> _buildSyntheticNoteThumbnail(WidgetTester tester) async {
  return (await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const size = Size(240, 310);

    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);

    // Subtle ruled lines and botanical header bar.
    final linePaint = Paint()
      ..color = const Color(0xFFDDE3DC)
      ..strokeWidth = 1.6;
    for (double y = 52; y < size.height - 16; y += 22) {
      canvas.drawLine(Offset(20, y), Offset(size.width - 20, y), linePaint);
    }
    canvas.drawLine(
      const Offset(42, 18),
      const Offset(42, 294),
      Paint()
        ..color = const Color(0x5521583B)
        ..strokeWidth = 1.4,
    );

    // Handwritten-style ink strokes representing lecture notes.
    final ink = Paint()
      ..color = const Color(0xFF1F3B26)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawLine(
      const Offset(54, 34),
      const Offset(172, 34),
      ink..strokeWidth = 3.8,
    );

    ink.strokeWidth = 2.2;
    ink.color = const Color(0xFF284631);
    final graph = Path()
      ..moveTo(58, 162)
      ..cubicTo(86, 86, 118, 224, 154, 126)
      ..cubicTo(170, 88, 192, 148, 210, 108);
    canvas.drawPath(graph, ink);

    final axes = Paint()
      ..color = const Color(0xFF566057)
      ..strokeWidth = 1.6;
    canvas.drawLine(const Offset(56, 184), const Offset(214, 184), axes);
    canvas.drawLine(const Offset(56, 184), const Offset(56, 88), axes);

    // Highlighted note line.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(56, 206, 146, 12),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0x55A2CD9D),
    );
    canvas.drawLine(const Offset(56, 234), const Offset(188, 234), ink);
    canvas.drawLine(const Offset(56, 256), const Offset(162, 256), ink);
    canvas.drawLine(const Offset(56, 278), const Offset(134, 278), ink);

    final picture = recorder.endRecording();
    final image = await picture.toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    picture.dispose();
    return image;
  }))!;
}

Future<String> _encodePngBase64(WidgetTester tester, ui.Image image) async {
  return (await tester.runAsync(() async {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return base64Encode(byteData!.buffer.asUint8List());
  }))!;
}

Future<void> _saveBoundaryPng(
  WidgetTester tester,
  GlobalKey key,
  String path,
) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
  });
}

class _CountingContent extends XppContent {
  int paintCalls = 0;

  @override
  Offset? getOffset() => Offset.zero;

  @override
  void paintToCanvas(Canvas canvas, Size size) {
    paintCalls++;
    canvas.drawLine(
      const Offset(10, 10),
      const Offset(40, 40),
      Paint()..color = Colors.black,
    );
  }

  @override
  XmlElement toXmlElement() => XmlElement(XmlName('stroke'));

  @override
  bool shouldSelectAt({Offset? coordinates, EditingTool? tool}) => false;

  @override
  bool inRegion({Offset? topLeft, Offset? bottomRight}) => false;
}

class _SaveLayerCountingCanvas implements Canvas {
  _SaveLayerCountingCanvas(this._delegate);

  final Canvas _delegate;
  int saveLayerCalls = 0;
  final List<double> drawnPaintAlphas = <double>[];

  @override
  void saveLayer(Rect? bounds, Paint paint) {
    saveLayerCalls++;
    _delegate.saveLayer(bounds, paint);
  }

  @override
  void drawPath(Path path, Paint paint) {
    drawnPaintAlphas.add(paint.color.a);
    _delegate.drawPath(path, paint);
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    drawnPaintAlphas.add(paint.color.a);
    _delegate.drawCircle(c, radius, paint);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    // Forward all other Canvas calls directly to the recording canvas.
    switch (invocation.memberName) {
      case #save:
        _delegate.save();
        return null;
      case #restore:
        _delegate.restore();
        return null;
      case #translate:
        _delegate.translate(
          invocation.positionalArguments[0] as double,
          invocation.positionalArguments[1] as double,
        );
        return null;
      case #scale:
        _delegate.scale(
          invocation.positionalArguments[0] as double,
          invocation.positionalArguments.length > 1
              ? invocation.positionalArguments[1] as double?
              : null,
        );
        return null;
      case #rotate:
        _delegate.rotate(invocation.positionalArguments[0] as double);
        return null;
      case #drawLine:
        _delegate.drawLine(
          invocation.positionalArguments[0] as Offset,
          invocation.positionalArguments[1] as Offset,
          invocation.positionalArguments[2] as Paint,
        );
        return null;
      case #drawRect:
        _delegate.drawRect(
          invocation.positionalArguments[0] as Rect,
          invocation.positionalArguments[1] as Paint,
        );
        return null;
      case #clipPath:
        _delegate.clipPath(invocation.positionalArguments[0] as Path);
        return null;
      case #clipRect:
        _delegate.clipRect(invocation.positionalArguments[0] as Rect);
        return null;
      default:
        return super.noSuchMethod(invocation);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'app_language': 'it'});
  });

  group('BotanicalOpeningPose kinematics', () {
    test('covers opaquely, descends, hooks, lifts delicately and dissolves in 850 ms', () {
      const restTop = 300.0;
      const liftDistance = 140.0;

      final earlyVeil = BotanicalOpeningPose.evaluate(
        primaryT: 0.04,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(earlyVeil.scrimOpacity, greaterThan(0.0));
      expect(earlyVeil.scrimOpacity, lessThan(1.0));

      final covered = BotanicalOpeningPose.evaluate(
        primaryT: BotanicalOpeningTiming.veilInFraction,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(covered.scrimOpacity, equals(1.0));
      expect(covered.contentOpacity, equals(1.0));

      final descent = BotanicalOpeningPose.evaluate(
        primaryT: 0.14,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(descent.scrimOpacity, equals(1.0));
      expect(descent.descentProgress, greaterThan(0.75));
      expect(descent.hookProgress, equals(0.0));
      expect(descent.sheetOffsetY, closeTo(0.0, 0.01));

      final hook = BotanicalOpeningPose.evaluate(
        primaryT: 0.25,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(hook.descentProgress, equals(1.0));
      expect(hook.hookProgress, greaterThan(0.65));
      expect(hook.sheetOffsetY, greaterThan(0.0)); // gentle anticipation tug

      final latched = BotanicalOpeningPose.evaluate(
        primaryT: 0.285,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(latched.hookProgress, greaterThan(0.92));

      final lift = BotanicalOpeningPose.evaluate(
        primaryT: 0.50,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(lift.hookProgress, equals(1.0));
      expect(lift.sheetOffsetY, lessThan(-liftDistance * 0.50));
      expect(lift.sheetTiltRadians.abs(), greaterThan(0.01));
      expect(lift.sheetTiltRadians.abs(), lessThan(0.05));

      final settled = BotanicalOpeningPose.evaluate(
        primaryT: 1.0,
        idleT: 0.25,
        liftDistance: liftDistance,
        restTop: restTop,
      );
      expect(settled.scrimOpacity, equals(1.0));
      expect(settled.contentOpacity, equals(1.0));
      expect(settled.sheetOffsetY, closeTo(-liftDistance, 0.01));
      expect(settled.swayPhase, closeTo(1.0, 0.01));

      final fading = BotanicalOpeningPose.evaluate(
        primaryT: 0.91,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
        fadeOutT: 0.5,
      );
      expect(fading.scrimOpacity, closeTo(0.5, 0.01));
      expect(fading.contentOpacity, greaterThan(0.0));
      expect(fading.contentOpacity, lessThanOrEqualTo(fading.scrimOpacity));
      expect(fading.sheetOffsetY, lessThan(-liftDistance));
      expect(fading.sheetOffsetY, greaterThanOrEqualTo(-liftDistance - 4.5));
      expect(fading.sheetScale, greaterThan(1.0));
      expect(fading.sheetScale, lessThanOrEqualTo(1.05));

      final done = BotanicalOpeningPose.evaluate(
        primaryT: 1.0,
        idleT: 0.0,
        liftDistance: liftDistance,
        restTop: restTop,
        fadeOutT: 1.0,
      );
      expect(done.scrimOpacity, equals(0.0));
      expect(done.contentOpacity, equals(0.0));
    });

    test('dissolve keeps sheet ahead of veil and transitions continuously from idle sway', () {
      const restTop = 300.0;
      const liftDistance = 140.0;

      // Total fast-open budget stays at 850 ms.
      expect(
        BotanicalOpeningTiming.totalDuration,
        equals(const Duration(milliseconds: 850)),
      );
      expect(
        BotanicalOpeningTiming.totalDuration.inMilliseconds *
                BotanicalOpeningTiming.fadeOutStartFraction +
            BotanicalOpeningTiming.fadeOutDuration.inMilliseconds,
        closeTo(850.0, 0.01),
      );

      for (final f in <double>[0.0, 0.15, 0.30, 0.50, 0.70, 0.85, 1.0]) {
        final pose = BotanicalOpeningPose.evaluate(
          primaryT: 1.0,
          idleT: 0.25,
          liftDistance: liftDistance,
          restTop: restTop,
          fadeOutT: f,
        );
        // No dark central card lingering behind an already-cleared veil.
        expect(pose.contentOpacity, lessThanOrEqualTo(pose.scrimOpacity + 1e-6));
      }

      final idlePose = BotanicalOpeningPose.evaluate(
        primaryT: 1.0,
        idleT: 0.33,
        liftDistance: liftDistance,
        restTop: restTop,
        fadeOutT: 0.0,
      );
      final dissolveStart = BotanicalOpeningPose.evaluate(
        primaryT: 1.0,
        idleT: 0.33,
        liftDistance: liftDistance,
        restTop: restTop,
        fadeOutT: 0.01,
      );
      expect((dissolveStart.sheetOffsetY - idlePose.sheetOffsetY).abs(), lessThan(0.5));
      expect(
        (dissolveStart.sheetTiltRadians - idlePose.sheetTiltRadians).abs(),
        lessThan(0.005),
      );
      expect((dissolveStart.sheetScale - idlePose.sheetScale).abs(), lessThan(0.005));
    });

    test('BotanicalOpeningPreview caps upscale on DPR 2.0 tablets and downscales high-res cleanly', () {
      const slot = Size(224, 242);

      // Real A4 preview generated by Tenerumi (227x320) on 1600x2560 DPR 2.0.
      final a4 = BotanicalOpeningPreview.computeDisplaySize(
        imageSize: const Size(227, 320),
        slotSize: slot,
        devicePixelRatio: 2.0,
      );
      expect(a4.width / a4.height, closeTo(227 / 320, 0.001));
      expect(a4.width * 2.0 / 227, lessThanOrEqualTo(BotanicalOpeningPreview.maxUpscaleFactor + 0.001));
      expect(a4.height * 2.0 / 320, lessThanOrEqualTo(BotanicalOpeningPreview.maxUpscaleFactor + 0.001));
      expect(a4.width, lessThan(slot.width));

      // Older small preview (120x160) on DPR 2.0 stays sharp instead of filling slot.
      final legacy = BotanicalOpeningPreview.computeDisplaySize(
        imageSize: const Size(120, 160),
        slotSize: slot,
        devicePixelRatio: 2.0,
      );
      expect(legacy.width, closeTo((120 / 2.0) * BotanicalOpeningPreview.maxUpscaleFactor, 0.01));
      expect(legacy.height, closeTo((160 / 2.0) * BotanicalOpeningPreview.maxUpscaleFactor, 0.01));

      // High-res preview (800x1100) fits cleanly into the slot with zero cropping.
      final hiRes = BotanicalOpeningPreview.computeDisplaySize(
        imageSize: const Size(800, 1100),
        slotSize: slot,
        devicePixelRatio: 2.0,
      );
      expect(hiRes.height, closeTo(slot.height, 0.01));
      expect(hiRes.width, lessThanOrEqualTo(slot.width));
      expect(hiRes.width / hiRes.height, closeTo(800 / 1100, 0.001));
    });

    test('shared preview byte cache reuses identical Uint8List instances', () {
      final first = debugDecodeSharedPreviewBytes(_kSyntheticThumbnailBase64);
      final second = debugDecodeSharedPreviewBytes(_kSyntheticThumbnailBase64);
      expect(first, isNotNull);
      expect(identical(first, second), isTrue);
      expect(debugDecodeSharedPreviewBytes(''), isNull);
      expect(debugDecodeSharedPreviewBytes(null), isNull);
      expect(debugDecodeSharedPreviewBytes('not-valid-base64!!!'), isNull);
    });

    test('reduced motion returns static opaque hooked pose', () {
      final pose = BotanicalOpeningPose.reducedMotion(
        liftDistance: 140.0,
        restTop: 300.0,
      );
      expect(pose.scrimOpacity, 1.0);
      expect(pose.contentOpacity, 1.0);
      expect(pose.descentProgress, 1.0);
      expect(pose.hookProgress, 1.0);
      expect(pose.sheetTiltRadians, 0.0);
      expect(pose.sheetScale, 1.0);
      expect(pose.stemTipOffsetX, 0.0);
      expect(pose.swayPhase, 0.0);
    });
  });

  group('BotanicalNoteOpeningOverlay widget', () {
    testWidgets('shows title, real thumbnail and localized Italian semantics', (
      tester,
    ) async {
      await tester.pumpWidget(
        _localizedApp(
          locale: const Locale('it'),
          home: const Scaffold(
            body: BotanicalNoteOpeningOverlay(
              data: BotanicalNoteOpeningData(
                title: 'Fisica Quantistica',
                encodedPreview: _kSyntheticThumbnailBase64,
              ),
              progressOverride: 0.50,
            ),
          ),
        ),
      );
      await tester.pump();
      // Let DecodedImageCache finish decoding the synthetic PNG thumbnail.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find
            .byKey(const ValueKey('opening-sheet-lined-fallback'))
            .evaluate()
            .isEmpty) {
          break;
        }
      }

      expect(find.text('Fisica Quantistica'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('opening-sheet-lined-fallback')),
        findsNothing,
      );
      expect(find.byType(RawImage), findsOneWidget);
      expect(
        find.bySemanticsLabel('Apertura di Fisica Quantistica'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'uses lined-paper fallback when preview is missing or invalid',
      (tester) async {
        for (final encoded in <String?>[null, '', 'not-valid-base64!!!']) {
          await tester.pumpWidget(
            _localizedApp(
              locale: const Locale('en'),
              home: Scaffold(
                body: BotanicalNoteOpeningOverlay(
                  data: BotanicalNoteOpeningData(
                    title: 'Chemistry Notes',
                    encodedPreview: encoded,
                  ),
                  progressOverride: 0.45,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('Chemistry Notes'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('opening-sheet-lined-fallback')),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Opening Chemistry Notes'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'respects MediaQuery.disableAnimations and settles immediately',
      (tester) async {
        await tester.pumpWidget(
          _localizedApp(
            disableAnimations: true,
            home: const Scaffold(
              body: BotanicalNoteOpeningOverlay(
                data: BotanicalNoteOpeningData(title: 'Analisi II'),
              ),
            ),
          ),
        );
        // Must settle without hanging on any repeating animation controller.
        await tester.pumpAndSettle();

        expect(find.text('Analisi II'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('renders cleanly in both light and dark BotanicalPalette', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _localizedApp(
            brightness: brightness,
            home: const Scaffold(
              body: BotanicalNoteOpeningOverlay(
                data: BotanicalNoteOpeningData(title: 'Geometria'),
                progressOverride: 0.42,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Geometria'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
      'tablet 1600x2560 DPR 2.0 caps 227x320 preview upscale and keeps sheet Element alive across dissolve',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final a4Image = (await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          canvas.drawRect(
            const Rect.fromLTWH(0, 0, 227, 320),
            Paint()..color = Colors.white,
          );
          canvas.drawLine(
            const Offset(20, 40),
            const Offset(200, 40),
            Paint()
              ..color = const Color(0xFF1F3B26)
              ..strokeWidth = 3,
          );
          final picture = recorder.endRecording();
          final img = await picture.toImage(227, 320);
          picture.dispose();
          return img;
        }))!;
        addTearDown(a4Image.dispose);
        final a4Base64 = await _encodePngBase64(tester, a4Image);

        Widget buildAt(double fadeOut) => _localizedApp(
          home: Scaffold(
            body: BotanicalNoteOpeningOverlay(
              data: BotanicalNoteOpeningData(
                title: 'Motori Elettrici',
                encodedPreview: a4Base64,
              ),
              progressOverride: 0.85,
              fadeOutProgressOverride: fadeOut,
            ),
          ),
        );

        await tester.pumpWidget(buildAt(0.0));
        await tester.pump();
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('opening-sheet-preview-frame'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }

        final frameFinder = find.byKey(
          const ValueKey('opening-sheet-preview-frame'),
        );
        expect(frameFinder, findsOneWidget);
        final Size renderedSize = tester.getSize(frameFinder);
        // Must NOT stretch 227 px wide preview across the full 224 dp (448 px) sheet.
        expect(renderedSize.width * 2.0 / 227.0, lessThanOrEqualTo(1.46));
        expect(renderedSize.width, lessThan(220.0));
        final rawBefore = tester.widget<RawImage>(find.byType(RawImage));
        expect(rawBefore.fit, BoxFit.contain);
        final rawElementBefore = tester.element(find.byType(RawImage));

        // Begin dissolve: widget tree must stay permanent (no branch switch / remount).
        await tester.pumpWidget(buildAt(0.35));
        await tester.pump();
        final rawElementDuring = tester.element(find.byType(RawImage));
        expect(rawElementDuring, same(rawElementBefore));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('OpenPage integration', () {
    testWidgets('dismisses overlay cleanly on missing file error', (
      tester,
    ) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('osi-open-missing-'),
      ))!;
      final prevProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevProvider;
        await tester.runAsync(() => dir.delete(recursive: true));
      });

      final missingPath = '${dir.path}/non_esiste.xopp';
      SharedPreferences.setMockInitialValues({
        'app_language': 'it',
        PreferencesKeys.kRecentFiles: jsonEncode([
          {
            'name': 'Nota mancante',
            'path': missingPath,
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

      await tester.tap(find.text('Nota mancante'));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find
            .text('Impossibile trovare il file fisico!')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();

      expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
      expect(find.text('Impossibile trovare il file fisico!'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Open file shows no overlay during picker and shows overlay only after selection',
      (tester) async {
        final previousPicker = FilePickerPlatform.instance;
        final picker = _ControlledPicker();
        FilePickerPlatform.instance = picker;
        addTearDown(() => FilePickerPlatform.instance = previousPicker);

        final note = XppFile.empty(title: 'Lezione PDF');
        final bytes = (await tester.runAsync(() => note.toUint8ListAsync()))!;
        final bytesReady = Completer<void>();

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('home-open-file')));
        await tester.pump();

        // While the file picker is open, the botanical overlay MUST NOT appear.
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);

        picker.pending!.complete(
          _SlowReadPlatformFile(
            name: 'Lezione Scelta.xopp',
            uri: Uri.file('/tmp/Lezione Scelta.xopp'),
            bytesReady: bytesReady,
            bytes: bytes,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 24));

        // After picker selection while parsing is pending, the overlay IS shown.
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        expect(find.text('Lezione Scelta'), findsOneWidget);

        bytesReady.complete();
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (find.byType(WorkspacePage).evaluate().isNotEmpty &&
              find.byType(BotanicalNoteOpeningOverlay).evaluate().isEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(find.byType(CanvasPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'fast recent open finishes around 850 ms with continuous overlay and complete workspace',
      (tester) async {
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('osi-open-fast-'),
        ))!;
        final prevProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
        addTearDown(() async {
          PathProviderPlatform.instance = prevProvider;
          await tester.runAsync(() => dir.delete(recursive: true));
        });

        final filePath = '${dir.path}/veloce.xopp';
        final note = XppFile.empty(title: 'Nota Veloce')..tag = 'Appunti';
        await tester.runAsync(
          () async => File(filePath).writeAsBytes(await note.toUint8ListAsync()),
        );

        SharedPreferences.setMockInitialValues({
          'app_language': 'it',
          PreferencesKeys.kRecentFiles: jsonEncode([
            {
              'name': 'Nota Veloce',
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

        await tester.tap(find.text('Nota Veloce'));
        await tester.pump();
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        expect(find.byType(ProgressiveDocumentPage), findsNothing);

        // Let the real isolate finish and staged mount advance (toolbar + canvas + visible pages).
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (find.byType(WorkspacePage).evaluate().isNotEmpty &&
              find.byType(UnifiedToolbar).evaluate().isNotEmpty &&
              find.byType(CanvasPage).evaluate().isNotEmpty) {
            break;
          }
        }
        // Workspace with toolbar and canvas is already prepared underneath the continuous overlay.
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(find.byType(CanvasPage), findsOneWidget);
        expect(find.byType(ProgressiveDocumentPage), findsNothing);
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

        // Before 590 ms fade window opens, the veil stays opaque and overlay stays visible.
        await tester.pump(const Duration(milliseconds: 420));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

        // Advance into the ~260 ms progressive dissolve, then past 850 ms.
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 180));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'slow picker open keeps swaying gently and dissolves in ~260 ms without extra 850 ms wait',
      (tester) async {
        final previousPicker = FilePickerPlatform.instance;
        final picker = _ControlledPicker();
        FilePickerPlatform.instance = picker;
        addTearDown(() => FilePickerPlatform.instance = previousPicker);

        final note = XppFile.empty(title: 'Nota Lenta');
        final bytes = (await tester.runAsync(() => note.toUint8ListAsync()))!;
        final bytesReady = Completer<void>();

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-open-file')));
        await tester.pump();
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);

        picker.pending!.complete(
          _SlowReadPlatformFile(
            name: 'Nota Lenta.xopp',
            uri: Uri.file('/tmp/Nota Lenta.xopp'),
            bytesReady: bytesReady,
            bytes: bytes,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

        // Loading takes longer than 850 ms: overlay remains alive in gentle sway.
        await tester.pump(const Duration(milliseconds: 1100));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        expect(find.byType(WorkspacePage), findsNothing);

        // Once file finishes loading, workspace mounts in stages under the veil and dissolves in ~260 ms.
        bytesReady.complete();
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (find.byType(WorkspacePage).evaluate().isNotEmpty &&
              find.byType(UnifiedToolbar).evaluate().isNotEmpty &&
              find.byType(CanvasPage).evaluate().isNotEmpty) {
            break;
          }
        }
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(find.byType(CanvasPage), findsOneWidget);

        // Advance stage 3 + ready signal so the ~260 ms dissolve starts cleanly.
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 160));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'reduced motion opens immediately with no artificial 850 ms wait',
      (tester) async {
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('osi-open-reduced-'),
        ))!;
        final prevProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
        addTearDown(() async {
          PathProviderPlatform.instance = prevProvider;
          await tester.runAsync(() => dir.delete(recursive: true));
        });

        final filePath = '${dir.path}/ridotta.xopp';
        final note = XppFile.empty(title: 'Nota Ridotta')..tag = 'Appunti';
        await tester.runAsync(
          () async => File(filePath).writeAsBytes(await note.toUint8ListAsync()),
        );

        SharedPreferences.setMockInitialValues({
          'app_language': 'it',
          PreferencesKeys.kRecentFiles: jsonEncode([
            {
              'name': 'Nota Ridotta',
              'path': filePath,
              'tag': 'Appunti',
              'preview': '',
            },
          ]),
        });

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            disableAnimations: true,
            home: OpenPage(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-all-notes')));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Nota Ridotta'));
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find.byType(WorkspacePage).evaluate().isNotEmpty &&
              find.byType(BotanicalNoteOpeningOverlay).evaluate().isEmpty) {
            break;
          }
        }
        // Notice: zero simulated 850 ms duration needed!
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'creating a new note does not show or wait on the botanical opening overlay',
      (tester) async {
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ElevatedButton));
        await tester.pump();
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        await tester.pumpAndSettle();
        expect(find.byType(WorkspacePage), findsOneWidget);
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'external PDF activation in XournalppMobile handles error cleanly with no orphan overlay',
      (tester) async {
        const channel = MethodChannel('online.xournal.mobile/external_documents');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              if (call.method == 'listen' ||
                  call.method == 'getInitialDocuments') {
                return <dynamic>[];
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        await tester.pumpWidget(
          const XournalppMobile(
            initialDocuments: <Map<String, String>>[
              <String, String>{
                'uri': '/nonexistent/missing_external.pdf',
                'name': 'Dispensa Mancante.pdf',
              },
            ],
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(
          find.text('Impossibile aprire il PDF selezionato'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'BotanicalNoteOpeningSession removes entry cleanly when dismissed before first pump',
      (tester) async {
        late BuildContext rootContext;
        await tester.pumpWidget(
          _localizedApp(
            home: Builder(
              builder: (context) {
                rootContext = context;
                return const Scaffold(body: Text('Home'));
              },
            ),
          ),
        );
        await tester.pump();

        final session = BotanicalNoteOpeningSession.start(
          context: rootContext,
          data: const BotanicalNoteOpeningData(title: 'Errore Sincrono'),
        );
        expect(session, isNotNull);

        // Dismiss synchronously before the Overlay builds/mounts the entry.
        session!.dismissImmediate();
        // Idempotent second call must not throw or double-remove.
        session.dismissImmediate();

        await tester.pumpAndSettle();
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(find.text('Home'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'BotanicalNoteOpeningSession dismisses safely after host overlay is disposed',
      (tester) async {
        late BuildContext rootContext;
        await tester.pumpWidget(
          _localizedApp(
            home: Builder(
              builder: (context) {
                rootContext = context;
                return const Scaffold(body: Text('Host'));
              },
            ),
          ),
        );
        await tester.pump();

        final session = BotanicalNoteOpeningSession.start(
          context: rootContext,
          data: const BotanicalNoteOpeningData(title: 'Host Dispose'),
        );
        expect(session, isNotNull);
        await tester.pump();
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

        // Tear down host Navigator/Overlay before dismissing the session.
        await tester.pumpWidget(const SizedBox.shrink());
        session!.dismissImmediate();
        session.dismissImmediate();

        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'does not intercept back button and cancels pending open cleanly',
      (tester) async {
        final previousPicker = FilePickerPlatform.instance;
        final picker = _ControlledPicker();
        FilePickerPlatform.instance = picker;
        addTearDown(() => FilePickerPlatform.instance = previousPicker);

        final note = XppFile.empty(title: 'Back Test');
        final bytes = (await tester.runAsync(() => note.toUint8ListAsync()))!;
        final bytesReady = Completer<void>();

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-all-notes')));
        await tester.pumpAndSettle();

        final openFileBtn = find.byKey(const ValueKey('home-open-file'));
        await tester.tap(openFileBtn);
        await tester.pump();

        picker.pending!.complete(
          _SlowReadPlatformFile(
            name: 'Appunti Back.xopp',
            uri: Uri.file('/tmp/Appunti Back.xopp'),
            bytesReady: bytesReady,
            bytes: bytes,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 24));
        expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

        // System Back must still invoke OpenPage's PopScope, return to home,
        // and immediately dismiss the overlay without hijacking navigation later.
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byKey(const ValueKey('home-all-notes')), findsOneWidget);
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);

        bytesReady.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(WorkspacePage), findsNothing);
        expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'WorkspacePage deferInitialMount stages toolbar, page 0, and secondary page before firing onInitialReady once',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final note = XppFile.empty(title: 'Multi Page');
        note.pages!.add(note.pages!.first);
        // Ensure two distinct page objects.
        final second = XppFile.empty(title: 'Two').pages!.first;
        final doc = XppFile(title: 'Motori', pages: [note.pages!.first, second]);
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        // Cached ThemeData singletons avoid repeated ColorScheme.fromSeed cost.
        expect(
          identical(
            BotanicalPalette.light.toThemeData(),
            BotanicalPalette.light.toThemeData(),
          ),
          isTrue,
        );
        expect(
          identical(
            BotanicalPalette.dark.toThemeData(pureBlack: true),
            BotanicalPalette.dark.toThemeData(pureBlack: true),
          ),
          isTrue,
        );
        expect(
          BotanicalPalette.dark.toThemeData(pureBlack: true).scaffoldBackgroundColor,
          Colors.black,
        );

        var readyCalls = 0;
        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: WorkspacePage(
              initialFile: doc,
              autosaveEnabled: false,
              deferInitialMount: true,
              onInitialReady: () => readyCalls++,
            ),
          ),
        );

        // Stage 0: Scaffold + TabRow only (placeholder appBar and desk body).
        expect(find.byType(UnifiedToolbar), findsNothing);
        expect(find.byType(CanvasPage), findsNothing);
        expect(readyCalls, 0);

        // Stage 1: UnifiedToolbar mounts without CanvasPage yet.
        await tester.pump();
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(find.byType(CanvasPage), findsNothing);
        expect(readyCalls, 0);

        // Stage 2: CanvasPage mounts with page 0 ONLY (secondary sliver deferred).
        await tester.pump();
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(find.byType(CanvasPage), findsOneWidget);
        expect(find.byKey(const ValueKey(0)), findsOneWidget);
        expect(find.byKey(const ValueKey(1)), findsNothing);
        expect(readyCalls, 0);

        // Stage 3: Secondary visible page 1 mounts while page 0 stays intact,
        // and its post-frame callback fires onInitialReady exactly once.
        await tester.pump();
        expect(find.byKey(const ValueKey(0)), findsOneWidget);
        expect(find.byKey(const ValueKey(1)), findsOneWidget);
        expect(readyCalls, 1);

        await tester.pump();
        expect(readyCalls, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tablet 1600x2560 DPR 2.0 bounds vine painters tightly and avoids Opacity saveLayer',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _localizedApp(
            home: const Scaffold(
              body: BotanicalNoteOpeningOverlay(
                data: BotanicalNoteOpeningData(title: 'Analisi Tablet'),
                progressOverride: 0.78,
                fadeOutProgressOverride: 0.35,
              ),
            ),
          ),
        );
        await tester.pump();

        final overlayFinder = find.byType(BotanicalNoteOpeningOverlay);
        final painterSizes = find
            .descendant(
              of: overlayFinder,
              matching: find.byType(CustomPaint),
            )
            .evaluate()
            .map((e) => (e.renderObject! as RenderBox).size)
            .toList();

        // No fullscreen 800x1280 logical CustomPaint inside the overlay.
        expect(painterSizes, isNotEmpty);
        for (final size in painterSizes) {
          expect(size.width, lessThan(340.0));
        }
        // Front tendril clasp layer stays compact (< 90x64 dp).
        expect(
          painterSizes.any((s) => s.width <= 90.0 && s.height <= 64.0),
          isTrue,
        );

        // Zero Opacity saveLayer wrappers during dissolve: sheet fades per
        // primitive inside Transform to avoid offscreen render targets.
        final opacityFinder = find.descendant(
          of: overlayFinder,
          matching: find.byType(Opacity),
        );
        expect(opacityFinder, findsNothing);
        expect(
          find.descendant(
            of: overlayFinder,
            matching: find.byType(Transform),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'WorkspacePage defers automatic session persistence until openingOverlayActive clears and still checkpoints on pause',
      (tester) async {
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('osi-defer-session-'),
        ))!;
        final prevProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
        addTearDown(() async {
          PathProviderPlatform.instance = prevProvider;
          await tester.runAsync(() => dir.delete(recursive: true));
        });

        final overlayActive = ValueNotifier<bool>(true);
        addTearDown(overlayActive.dispose);
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: WorkspacePage(
              initialFile: XppFile.empty(title: 'Sessione Differita'),
              autosaveEnabled: false,
              deferInitialMount: true,
              openingOverlayActive: overlayActive,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));

        // While opening overlay is active, automatic 600 ms save stays deferred.
        expect(await tester.runAsync(() => WorkspaceSession.restore()), isNull);

        // Once reveal finishes (overlayActive -> false), timer schedules and saves.
        overlayActive.value = false;
        await tester.pump(const Duration(milliseconds: 700));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final saved = await tester.runAsync(() => WorkspaceSession.restore());
        expect(saved, isNotNull);
        expect(saved!.files.single.title, 'Sessione Differita');

        // Also confirm lifecycle pause still checkpoints immediately even while active.
        await tester.runAsync(() => WorkspaceSession.save(null));
        final overlayActive2 = ValueNotifier<bool>(true);
        addTearDown(overlayActive2.dispose);
        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: KeyedSubtree(
              key: const ValueKey('ws-pause-check'),
              child: WorkspacePage(
                initialFile: XppFile.empty(title: 'Pausa Immediata'),
                autosaveEnabled: false,
                deferInitialMount: true,
                openingOverlayActive: overlayActive2,
              ),
            ),
          ),
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final pausedSaved =
            await tester.runAsync(() => WorkspaceSession.restore());
        expect(pausedSaved, isNotNull);
        expect(pausedSaved!.files.single.title, 'Pausa Immediata');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'OpenPage handles 3 consecutive repeated openings cleanly with zero orphan overlays',
      (tester) async {
        final dir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('osi-open-repeat-'),
        ))!;
        final prevProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestDocumentsProvider(dir.path);
        addTearDown(() async {
          PathProviderPlatform.instance = prevProvider;
          await tester.runAsync(() => dir.delete(recursive: true));
        });

        final entries = <Map<String, dynamic>>[];
        for (var i = 1; i <= 3; i++) {
          final filePath = '${dir.path}/nota_$i.xopp';
          final note = XppFile.empty(title: 'Ripetuta $i')..tag = 'Appunti';
          await tester.runAsync(
            () async =>
                File(filePath).writeAsBytes(await note.toUint8ListAsync()),
          );
          entries.add({
            'name': 'Ripetuta $i',
            'path': filePath,
            'tag': 'Appunti',
            'preview': '',
            'modifiedAt': '2026-12-19T12:00:00Z',
          });
        }

        SharedPreferences.setMockInitialValues({
          'app_language': 'it',
          PreferencesKeys.kRecentFiles: jsonEncode(entries),
        });

        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        await tester.pumpWidget(_localizedApp(theme: theme, home: OpenPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-all-notes')));
        await tester.pumpAndSettle();

        for (var i = 1; i <= 3; i++) {
          await tester.tap(find.text('Ripetuta $i'));
          await tester.pump();
          expect(find.byType(BotanicalNoteOpeningOverlay), findsOneWidget);

          for (var step = 0; step < 50; step++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 10));
            if (find.byType(WorkspacePage).evaluate().isNotEmpty &&
                find.byType(UnifiedToolbar).evaluate().isNotEmpty &&
                find.byType(CanvasPage).evaluate().isNotEmpty) {
              break;
            }
          }
          expect(find.byType(WorkspacePage), findsOneWidget);
          expect(find.byType(UnifiedToolbar), findsOneWidget);
          expect(find.byType(CanvasPage), findsOneWidget);

          // Advance stage 3 + post-frame ready signal, then finish 850 ms + 260 ms dissolve.
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump(const Duration(milliseconds: 620));
          await tester.pump(const Duration(milliseconds: 160));
          await tester.pump(const Duration(milliseconds: 160));
          expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);

          // Return cleanly to the list before opening the next note.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(WorkspacePage), findsNothing);
          expect(find.byType(BotanicalNoteOpeningOverlay), findsNothing);
          expect(find.byType(SectionNotesList), findsOneWidget);
        }

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'veilOpaque preserves staged painting on stages 0-3, suppresses only post-stage-3, and skips suppression past cutoff',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final p0Spy = _CountingContent();
        final p1Spy = _CountingContent();
        final page0 = XppFile.empty(title: 'P0').pages!.first;
        page0.layers!.first.content!.add(p0Spy);
        final page1 = XppFile.empty(title: 'P1').pages!.first;
        page1.layers!.first.content!.add(p1Spy);
        final doc = XppFile(title: 'StagedPaint', pages: [page0, page1]);

        final veilOpaque = ValueNotifier<bool>(true);
        addTearDown(veilOpaque.dispose);
        final theme = ThemeController(initialLanguage: 'it');
        addTearDown(theme.dispose);

        var readyCalls = 0;
        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: WorkspacePage(
              initialFile: doc,
              autosaveEnabled: false,
              deferInitialMount: true,
              openingVeilOpaque: veilOpaque,
              onInitialReady: () => readyCalls++,
            ),
          ),
        );

        // Stage 0: Scaffold + TabRow mount & paint normally.
        expect(find.byType(UnifiedToolbar), findsNothing);
        expect(p0Spy.paintCalls, 0);
        expect(p1Spy.paintCalls, 0);
        expect(readyCalls, 0);

        // Stage 1: toolbar mounts & paints normally without page 0 yet.
        await tester.pump();
        expect(find.byType(UnifiedToolbar), findsOneWidget);
        expect(p0Spy.paintCalls, 0);
        expect(p1Spy.paintCalls, 0);
        expect(readyCalls, 0);

        // Stage 2: CanvasPage + page 0 mount AND paint on stage 2's own frame
        // (no longer deferred into stage 3).
        await tester.pump();
        expect(find.byType(CanvasPage), findsOneWidget);
        expect(find.byKey(const ValueKey(0)), findsOneWidget);
        expect(find.byKey(const ValueKey(1)), findsNothing);
        expect(p0Spy.paintCalls, 1);
        expect(p1Spy.paintCalls, 0);
        expect(readyCalls, 0);

        // Stage 3: secondary page 1 mounts AND paints on stage 3's own frame,
        // fires onInitialReady once, and keeps its layer attached (no clock-
        // dropping hidden suppression because XppLayerStack snapshots ink).
        await tester.pump();
        expect(find.byKey(const ValueKey(0)), findsOneWidget);
        expect(find.byKey(const ValueKey(1)), findsOneWidget);
        expect(p0Spy.paintCalls, 1);
        expect(p1Spy.paintCalls, 1);
        expect(readyCalls, 1);

        final scaffoldRO = tester.renderObject(
          find
              .descendant(
                of: find.byType(WorkspacePage),
                matching: find.byType(Scaffold),
              )
              .first,
        );
        final suppressor = scaffoldRO.parent!;
        final activeLayer = OffsetLayer();
        final activeCtx = PaintingContext(
          activeLayer,
          Offset.zero & const Size(800, 1280),
        );
        suppressor.paint(activeCtx, Offset.zero);
        expect(activeLayer.firstChild, isNotNull);
        activeLayer.dispose();

        // Prewarm / dissolve start (veilOpaque -> false): layer remains live.
        veilOpaque.value = false;
        await tester.pump();
        final revealLayer = OffsetLayer();
        final revealCtx =
            PaintingContext(revealLayer, Offset.zero & const Size(800, 1280));
        suppressor.paint(revealCtx, Offset.zero);
        expect(revealLayer.firstChild, isNotNull);
        revealLayer.dispose();
        expect(readyCalls, 1);

        // Late-ish open (canSuppressHiddenPaint == false) never detaches layers.
        final lateVeil = ValueNotifier<bool>(true);
        addTearDown(lateVeil.dispose);
        final latePage0 = XppFile.empty(title: 'LateP0').pages!.first;
        final lateDoc = XppFile(title: 'Late', pages: [latePage0]);
        await tester.pumpWidget(
          _localizedApp(
            theme: theme,
            home: KeyedSubtree(
              key: const ValueKey('late-workspace-host'),
              child: WorkspacePage(
                initialFile: lateDoc,
                autosaveEnabled: false,
                deferInitialMount: true,
                openingVeilOpaque: lateVeil,
                canSuppressHiddenPaint: () => false,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();
        final lateScaffoldRO = tester.renderObject(
          find
              .descendant(
                of: find.byType(WorkspacePage),
                matching: find.byType(Scaffold),
              )
              .first,
        );
        final lateLayer = OffsetLayer();
        final lateCtx =
            PaintingContext(lateLayer, Offset.zero & const Size(800, 1280));
        lateScaffoldRO.parent!.paint(lateCtx, Offset.zero);
        expect(lateLayer.firstChild, isNotNull);
        lateLayer.dispose();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'dissolve vine painters emit zero saveLayers and modulate alpha cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2560);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Future<({int saveLayers, List<double> alphas})> captureAt(
          double fadeOut,
        ) async {
          await tester.pumpWidget(
            _localizedApp(
              home: Scaffold(
                body: BotanicalNoteOpeningOverlay(
                  data: const BotanicalNoteOpeningData(title: 'Dissolve Spy'),
                  progressOverride: 0.85,
                  fadeOutProgressOverride: fadeOut,
                ),
              ),
            ),
          );
          await tester.pump();

          final overlayFinder = find.byType(BotanicalNoteOpeningOverlay);
          final sheetFallback = find.byKey(
            const ValueKey('opening-sheet-lined-fallback'),
          );
          final customPaints = find
              .descendant(
                of: overlayFinder,
                matching: find.byType(CustomPaint),
              )
              .evaluate()
              .where(
                (e) => !sheetFallback.evaluate().contains(e),
              )
              .map((e) => e.renderObject! as RenderCustomPaint)
              .where((rcp) => rcp.painter != null)
              .toList();
          expect(customPaints.length, 2);

          var totalSaveLayers = 0;
          final allAlphas = <double>[];
          for (final rcp in customPaints) {
            final rec = ui.PictureRecorder();
            final spy = _SaveLayerCountingCanvas(Canvas(rec));
            rcp.painter!.paint(spy, rcp.size);
            rec.endRecording().dispose();
            totalSaveLayers += spy.saveLayerCalls;
            allAlphas.addAll(spy.drawnPaintAlphas);
          }
          return (saveLayers: totalSaveLayers, alphas: allAlphas);
        }

        final opaque = await captureAt(0.0);
        final midDissolve = await captureAt(0.45);

        expect(opaque.saveLayers, 0);
        expect(midDissolve.saveLayers, 0);
        expect(opaque.alphas, isNotEmpty);
        expect(midDissolve.alphas, isNotEmpty);

        final double maxOpaqueAlpha =
            opaque.alphas.reduce((a, b) => a > b ? a : b);
        final double maxDissolveAlpha =
            midDissolve.alphas.reduce((a, b) => a > b ? a : b);
        expect(maxOpaqueAlpha, closeTo(1.0, 0.01));
        expect(maxDissolveAlpha, lessThan(maxOpaqueAlpha - 0.1));
        expect(maxDissolveAlpha, greaterThan(0.05));

        // Verify zero Opacity saveLayer wrapper sits inside the single Transform,
        // and no Material (_MaterialInterior 200 ms ShapeBorderTween) wraps the sheet.
        final overlayFinder = find.byType(BotanicalNoteOpeningOverlay);
        final opacityFinder = find.descendant(
          of: overlayFinder,
          matching: find.byType(Opacity),
        );
        expect(opacityFinder, findsNothing);
        expect(
          find.descendant(
            of: overlayFinder,
            matching: find.byType(Material),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: overlayFinder,
            matching: find.byType(Transform),
          ),
          findsOneWidget,
        );

        // At the tail of the dissolve (contentFade complete), the sheet is
        // completely unmounted so no border/shadow geometry lingers.
        await tester.pumpWidget(
          _localizedApp(
            brightness: Brightness.dark,
            home: const BotanicalNoteOpeningOverlay(
              data: BotanicalNoteOpeningData(title: 'Automotive'),
              progressOverride: 0.72,
              fadeOutProgressOverride: 0.90,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Automotive'), findsNothing);
        expect(find.byType(Transform), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'BotanicalNoteOpeningSession.veilOpaqueListenable tracks cover, cutoff, prewarm, dissolve, dismiss, and reduced motion',
      (tester) async {
        late BuildContext rootContext;
        await tester.pumpWidget(
          _localizedApp(
            home: Builder(
              builder: (context) {
                rootContext = context;
                return const Scaffold(body: Text('Veil Test'));
              },
            ),
          ),
        );
        await tester.pump();

        final session = BotanicalNoteOpeningSession.start(
          context: rootContext,
          data: const BotanicalNoteOpeningData(title: 'Veil Lifecycle'),
        )!;
        final veil = session.veilOpaqueListenable;
        // Starts false during veil-in fade.
        expect(veil.value, isFalse);
        expect(session.canSuppressHiddenPaint, isFalse);

        // ensureCoveredNow snaps veilOpaque to true immediately.
        session.ensureCoveredNow();
        expect(veil.value, isTrue);
        expect(session.canSuppressHiddenPaint, isTrue);

        await tester.pump();
        // Calling markReadyToReveal before 590 ms keeps veilOpaque true.
        session.markReadyToReveal();
        expect(veil.value, isTrue);
        expect(session.canSuppressHiddenPaint, isTrue);

        // Past the 390 ms cutoff (before 510 ms prewarm): already-suppressed
        // routes stay suppressed, while newly completed routes skip suppression.
        await tester.pump(const Duration(milliseconds: 420));
        expect(session.canSuppressHiddenPaint, isFalse);
        expect(veil.value, isTrue);

        // At 530 ms (inside prewarm window, before 590 ms dissolve): veilOpaque
        // flips false so layers re-attach and clocks warm up behind opaque veil.
        await tester.pump(const Duration(milliseconds: 110));
        expect(veil.value, isFalse);
        expect(session.canSuppressHiddenPaint, isFalse);
        expect(session.activeListenable.value, isTrue);

        // Dissolve starts and finishes cleanly; listener remains valid.
        await tester.pump(const Duration(milliseconds: 90));
        expect(veil.value, isFalse);
        await tester.pump(const Duration(milliseconds: 300));
        expect(veil.value, isFalse);
        expect(session.activeListenable.value, isFalse);
        expect(session.isDisposed, isTrue);

        // Reduced motion never activates veilOpaque suppression.
        await tester.pumpWidget(
          _localizedApp(
            disableAnimations: true,
            home: Builder(
              builder: (context) {
                rootContext = context;
                return const Scaffold(body: Text('Reduced Veil'));
              },
            ),
          ),
        );
        await tester.pump();
        final reducedSession = BotanicalNoteOpeningSession.start(
          context: rootContext,
          data: const BotanicalNoteOpeningData(title: 'Reduced'),
        )!;
        expect(reducedSession.veilOpaqueListenable.value, isFalse);
        expect(reducedSession.canSuppressHiddenPaint, isFalse);
        reducedSession.ensureCoveredNow();
        expect(reducedSession.veilOpaqueListenable.value, isFalse);
        expect(reducedSession.canSuppressHiddenPaint, isFalse);
        reducedSession.dismissImmediate();
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('renders verification screenshots at 3 timestamps into build/', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _loadAppFonts(tester);
    final thumbImage = await _buildSyntheticNoteThumbnail(tester);
    addTearDown(thumbImage.dispose);
    final thumbBase64 = await _encodePngBase64(tester, thumbImage);

    final boundaryKey = GlobalKey();
    final syntheticEntries = <Map<String, dynamic>>[
      {
        'name': 'Analisi I — Limiti e Derivate',
        'path': '/synthetic/analisi.xopp',
        'tag': 'Università',
        'preview': thumbBase64,
        'modifiedAt': '2026-12-18T15:30:00Z',
      },
      {
        'name': 'Fisica Generale — Cinematica',
        'path': '/synthetic/fisica.xopp',
        'tag': 'Università',
        'preview': '',
        'modifiedAt': '2026-12-17T09:15:00Z',
      },
      {
        'name': 'Appunti di Botanica',
        'path': '/synthetic/botanica.xopp',
        'tag': 'Appunti',
        'preview': '',
        'modifiedAt': '2026-12-15T18:00:00Z',
      },
      {
        'name': 'Riunione di Progetto',
        'path': '/synthetic/progetto.xopp',
        'tag': 'Lavoro',
        'preview': '',
        'modifiedAt': '2026-12-12T11:45:00Z',
      },
    ];

    Widget buildScene({
      required Brightness brightness,
      required double progress,
      String? previewEncoded,
      String title = 'Analisi I — Limiti e Derivate',
    }) {
      final palette = BotanicalPalette.forBrightness(brightness);
      return _localizedApp(
        brightness: brightness,
        home: Theme(
          key: ValueKey('shot-${brightness.name}-$progress'),
          data: palette.toThemeData(),
          child: RepaintBoundary(
            key: boundaryKey,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Scaffold(
                  backgroundColor: palette.background,
                  appBar: AppBar(
                    leading: const Icon(Icons.arrow_back),
                    title: const Text('Tenerumi'),
                    backgroundColor: palette.background,
                    foregroundColor: palette.ink,
                  ),
                  body: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
                        child: Text(
                          'Tutti gli appunti',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontWeight: FontWeight.w500,
                            fontSize: 26,
                            color: palette.ink,
                          ),
                        ),
                      ),
                      Divider(height: 1, color: palette.divider),
                      Expanded(
                        child: SectionNotesList(
                          entries: syntheticEntries,
                          fallbackIcon: Icons.description_outlined,
                          openingEntryKey: '/synthetic/analisi.xopp',
                          metadataLoader: (_, _) async => null,
                          onTapEntry: (_) {},
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned.fill(
                  child: BotanicalNoteOpeningOverlay(
                    data: BotanicalNoteOpeningData(
                      title: title,
                      encodedPreview: previewEncoded,
                    ),
                    progressOverride: progress,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final shots = <(String, Brightness, double, String?, String)>[
      (
        'build/botanical_opening_1_descent.png',
        Brightness.light,
        0.14,
        thumbBase64,
        'Analisi I — Limiti e Derivate',
      ),
      (
        'build/botanical_opening_2_hook.png',
        Brightness.light,
        0.28,
        thumbBase64,
        'Analisi I — Limiti e Derivate',
      ),
      (
        'build/botanical_opening_3_lift.png',
        Brightness.light,
        0.50,
        thumbBase64,
        'Analisi I — Limiti e Derivate',
      ),
      (
        'build/botanical_opening_dark_fallback_lift.png',
        Brightness.dark,
        0.50,
        null,
        'Fisica Generale — Cinematica',
      ),
    ];

    for (final (outPath, brightness, progress, preview, title) in shots) {
      await tester.pumpWidget(
        buildScene(
          brightness: brightness,
          progress: progress,
          previewEncoded: preview,
          title: title,
        ),
      );
      await tester.pump();
      if (preview != null && preview.isNotEmpty) {
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('opening-sheet-lined-fallback'))
              .evaluate()
              .isEmpty) {
            break;
          }
        }
      }
      await tester.pump(const Duration(milliseconds: 16));
      await _saveBoundaryPng(tester, boundaryKey, outPath);
      expect(File(outPath).existsSync(), isTrue);
      expect(tester.takeException(), isNull);
    }
  });
}
