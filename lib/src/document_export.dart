import 'package:xournalpp/src/app_brand.dart';

import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'responsive_hash.dart';

import 'compat/pdf_staging_stub.dart'
    if (dart.library.io) 'compat/pdf_staging_io.dart'
    as stage;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'compat/internal_storage_generic.dart'
    if (dart.library.io) 'compat/internal_storage_io.dart'
    as font_storage;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/layer_contents/XppText.dart';
import 'package:xournalpp/layer_contents/XppTexImage.dart';
import 'package:xournalpp/src/ink_geometry.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/XppLayer.dart';
import 'package:xournalpp/src/XppPage.dart';
import 'package:xournalpp/src/XppPageSize.dart';
import 'package:xournalpp/src/content_snapshot.dart';

/// Infinite notes export as a finite sheet fitted to visible content. Originals
/// retain their absolute (possibly negative) coordinates in the XOPP file.
XppPage exportPageSnapshot(XppPage source) {
  final layers = [
    for (final layer in source.layers ?? <XppLayer>[])
      XppLayer(
        name: layer.name,
        visible: layer.visible,
        locked: layer.locked,
        content: cloneContents(layer.content ?? []),
      ),
  ];
  if (!source.infinite) {
    return XppPage(
      pageSize: source.pageSize,
      background: source.background,
      layers: layers,
    );
  }
  Rect? bounds;
  for (final layer in layers.where((layer) => layer.visible)) {
    for (final content in layer.content ?? []) {
      final rect = content?.bounds();
      if (rect != null && rect.isFinite) {
        bounds = bounds == null ? rect : bounds.expandToInclude(rect);
      }
    }
  }
  final area = bounds?.inflate(24) ?? const Rect.fromLTWH(0, 0, 595, 842);
  for (final layer in layers) {
    for (final content in layer.content ?? []) {
      content?.translate(-area.topLeft);
    }
  }
  return XppPage(
    pageSize: XppPageSize(
      width: math.max(1, area.width),
      height: math.max(1, area.height),
    ),
    background: source.background,
    layers: layers,
  );
}

typedef ExportBackgroundLoader = Future<Uint8List?> Function(
  int index,
  XppBackground background,
  int pixelBudget,
);

class PreparedPdf {
  final Uint8List? bytes;
  final String? path, root;
  PreparedPdf({this.bytes, this.path, this.root});
  Future<void> dispose() async {
    if (root != null) await stage.disposePdfStaging(root!);
  }
}

Future<Uint8List> buildNotesPdf(
  XppFile document, {
  required ExportBackgroundLoader loadBackground,
}) async {
  final result = await prepareNotesPdf(
    document,
    loadBackground: loadBackground,
  );
  try {
    return result.bytes ?? await stage.readPdfResult(result.path!);
  } finally {
    await result.dispose();
  }
}

/// Export model pages, including pages that have never been mounted or cached.
/// Mutable content is frozen before the first asynchronous operation.
Future<PreparedPdf> prepareNotesPdf(
  XppFile document, {
  required ExportBackgroundLoader loadBackground,
}) async {
  final pages = document.pages?.map(exportPageSnapshot).toList();
  if (pages == null || pages.isEmpty) {
    throw StateError('Il documento non contiene pagine');
  }
  final title = document.title;
  final exportPages = <Map<String, Object>>[];
  final stagingSession = stage.diskPdfStaging
      ? await stage.createPdfStagingSession()
      : null;
  final root = stagingSession?.root;
  var workingBytes = 0;
  final imageHashes = <String>{};
  final preparedImages = <Uint8List, Future<Uint8List>>{};
  final sourceImages = <Uint8List>{};
  var backgroundCount = 0;
  for (final page in pages) {
    if (page.background is XppBackgroundPdf ||
        page.background is XppBackgroundImage ||
        page.background is XppBackgroundSolidDot ||
        page.background is XppBackgroundSmith)
      backgroundCount++;
    for (final item
        in page.layers?.expand((l) => l.content ?? <XppContent?>[]) ??
            <XppContent?>[]) {
      if (item is XppImage && item.data != null) sourceImages.add(item.data!);
    }
  }
  final pixelBudget = math.min(
    4000000,
    16 * 1024 * 1024 ~/ math.max(1, sourceImages.length + backgroundCount),
  );
  Future<Uint8List> image(Uint8List data) => preparedImages.putIfAbsent(
    data,
    () => _boundedPdfImage(data, pixelBudget),
  );
  try {
    final fonts = <String, Uint8List>{};
    final unavailableFonts = <String>{};
    for (var index = 0; index < pages.length; index++) {
      final page = pages[index];
      final size = (page.pageSize ?? XppPageSize.a4).toSize();
      Uint8List? background;
      if (page.background case final XppBackground source
          when source is XppBackgroundPdf || source is XppBackgroundImage) {
        background = await loadBackground(index, source, pixelBudget);
        if (background == null) {
          throw StateError(
            'Impossibile caricare lo sfondo della pagina ${index + 1}',
          );
        }
      }
      final parts = <Map<String, Object>>[];
      if (page.background is XppBackgroundSolidDot ||
          page.background is XppBackgroundSmith) {
        // Dense dots and the Smith chart share the editor's bounded painter;
        // ink remains vector and the chart has identical clipped geometry.
        parts.add({
          'png': await rasterizeExportPage(
            XppPage(
              pageSize: page.pageSize,
              background: page.background,
              layers: [],
            ),
            maxScale: 4,
          ),
        });
      } else if (background != null) {
        parts.add({'png': await image(background)});
      } else {
        final source = page.background;
        parts.add({
          'paper': switch (source) {
            XppBackgroundNothingDark() => 'nothingDark',
            XppBackgroundNothingLight() => 'nothingLight',
            XppBackgroundSolidDot() => 'dot',
            XppBackgroundSolidGraph() => 'graph',
            XppBackgroundSolidLined() || XppBackgroundSolidRuled() => 'lines',
            _ => 'plain',
          },
          'color': (source?.color ?? Colors.white).toARGB32(),
        });
      }
      final pending = <XppContent?>[];
      Future<void> flush() async {
        if (pending.isEmpty) return;
        final overlay = XppPage(
          pageSize: page.pageSize,
          layers: [XppLayer(content: List.of(pending))],
        );
        Rect? bounds;
        for (final content in pending) {
          final rect = content == null
              ? null
              : _exportContentBounds(content, size);
          if (rect != null && rect.isFinite) {
            bounds = bounds == null ? rect : bounds.expandToInclude(rect);
          }
        }
        final crop = (bounds?.inflate(4) ?? (Offset.zero & size)).intersect(
          Offset.zero & size,
        );
        if (!crop.isEmpty) {
          parts.add({
            'png': await rasterizeExportPage(
              overlay,
              paintBackground: false,
              region: crop,
              maxScale: 4,
            ),
            'left': crop.left,
            'top': crop.top,
            'width': crop.width,
            'height': crop.height,
          });
        }
        pending.clear();
      }

      int batch = 0;
      for (final layer in page.layers ?? <XppLayer>[]) {
        if (!layer.visible) continue;
        for (final content in layer.content ?? <XppContent?>[]) {
          if (++batch % 64 == 0) await Future<void>.delayed(Duration.zero);
          if (content is XppImage &&
              content.data != null &&
              content.bounds() != null) {
            await flush();
            final rect = content.bounds()!;
            parts.add({
              'png': await image(content.data!),
              'left': rect.left,
              'top': rect.top,
              'width': rect.width,
              'height': rect.height,
            });
          } else if (content is XppText &&
              _vectorFontAsset(content) != null &&
              !RegExp(r'[^\u000a\u000d\u0020-\u024f]')
                  .hasMatch(content.text ?? '')) {
            await flush();
            final asset = _vectorFontAsset(content)!;
            if (!fonts.containsKey(asset) &&
                !unavailableFonts.contains(asset)) {
              try {
                if (asset.startsWith('/system/fonts/')) {
                  fonts[asset] = await font_storage.readFile(asset);
                } else {
                  final data = await rootBundle.load(asset);
                  fonts[asset] = data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  );
                }
              } catch (_) {
                unavailableFonts.add(asset);
              }
            }
            if (fonts.containsKey(asset)) {
              parts.add(_vectorText(content, size, asset));
            } else {
              pending.add(content);
            }
          } else if (content is XppStroke) {
            await flush();
            final points = content.points ?? const <XppStrokePoint>[];
            final pressureSensitive =
                content.tool == XppStrokeTool.PEN && !content.widthIsDiameter;
            final inkData = Float64List(points.length * 3);
            for (var i = 0; i < points.length; i++) {
              final p = points[i];
              final base = i * 3;
              inkData[base] = p.x!;
              inkData[base + 1] = p.y!;
              inkData[base + 2] = inkRadius(
                p.width,
                pressureSensitive: pressureSensitive,
              );
            }
            final validCuts = content.erasures
                .where((cut) => cut.isValid)
                .toList(growable: false);
            final cutsData = Float64List(validCuts.length * 5);
            for (var i = 0; i < validCuts.length; i++) {
              final cut = validCuts[i];
              final base = i * 5;
              cutsData[base] = cut.start.dx;
              cutsData[base + 1] = cut.start.dy;
              cutsData[base + 2] = cut.end.dx;
              cutsData[base + 3] = cut.end.dy;
              cutsData[base + 4] = cut.radius;
            }
            parts.add({
              'ink': inkData,
              'shape': content.isShape,
              'smooth': content.smooth,
              'lineWidth': (content.points?.firstOrNull?.width ?? 2.5).clamp(
                1.0,
                double.infinity,
              ),
              'color':
                  (content.tool == XppStrokeTool.ERASER
                          ? Colors.white
                          : content.color ?? Colors.black)
                      .toARGB32(),
              'opacity': content.tool == XppStrokeTool.HIGHLIGHTER
                  ? .5
                  : content.tool == XppStrokeTool.ERASER
                  ? 1.0
                  : (content.color ?? Colors.black).a,
              'cuts': cutsData,
            });
          } else if (content != null) {
            pending.add(content);
          }
        }
      }
      await flush();
      var pageBytes = 0;
      for (final part in parts) {
        if (part['png'] is Uint8List) {
          final bytes = part['png'] as Uint8List;
          final hash =
              part['imageKey'] as String? ??
              (bytes.length > 1024 * 1024
                  ? await responsiveHash(bytes)
                  : sha256.convert(bytes).toString());
          part['imageKey'] = hash;
          if (imageHashes.add(hash)) workingBytes += bytes.length;
        }
        final ink = part['ink'];
        if (ink is Float64List) {
          pageBytes += (ink.length ~/ 3) * 48;
        } else if (ink is List) {
          pageBytes += ink.length * 48;
        }
        if (part['textLines'] is List) pageBytes += part.toString().length * 2;
      }
      workingBytes += pageBytes;
      if (workingBytes > 32 * 1024 * 1024)
        throw StateError('Export PDF oltre il budget di lavoro di 32 MiB');
      final record = <String, Object>{
        'parts': parts,
        'width': size.width,
        'height': size.height,
      };
      exportPages.add(
        root == null
            ? record
            : await stage.stagePdfPage(
                root,
                index,
                record,
                session: stagingSession,
              ),
      );
      // Release this page's GPU resources before starting the next page.
      await Future<void>.delayed(Duration.zero);
    }
    if (root != null) {
      final path = '$root/export.pdf';
      await compute(_assemblePdf, {
        'title': title,
        'pages': exportPages,
        'fonts': fonts,
        'output': path,
      });
      return PreparedPdf(path: path, root: root);
    }
    final bytes = await compute(_assemblePdf, {
      'title': title,
      'pages': exportPages,
      'fonts': fonts,
    });
    if (bytes.length > 128 * 1024 * 1024) throw StateError('PDF oltre 128 MiB');
    return PreparedPdf(bytes: bytes);
  } catch (_) {
    if (root != null) await stage.disposePdfStaging(root);
    rethrow;
  }
}

/// PNG decoding, PDF image compression and final document encoding are CPU
/// work and must not block gesture/input frames. Only portable data crosses.
Future<Uint8List> _assemblePdf(Map<String, Object?> input) async {
  final pdf = pw.Document(
    title: input['title'] as String?,
    creator: AppBrand.name,
  );
  final fonts = {
    for (final entry in (input['fonts'] as Map<String, Uint8List>).entries)
      entry.key: pw.Font.ttf(ByteData.sublistView(entry.value)),
  };
  final images = <String, pw.MemoryImage>{};
  for (final entry in input['pages'] as List<Map<String, Object>>) {
    final width = (entry['width'] as num).toDouble(),
        height = (entry['height'] as num).toDouble();
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(width, height, marginAll: 0),
        build: (context) {
          final item = stage.readPdfPage(entry);
          pw.MemoryImage image(Map<String, Object> part) {
            final bytes = part['png'] as Uint8List?;
            final key =
                part['imageKey'] as String? ??
                sha256.convert(bytes!).toString();
            return images.putIfAbsent(
              key,
              () => pw.MemoryImage(
                bytes ?? stage.readPdfImage(part['pngPath'] as String),
              ),
            );
          }

          return pw.Stack(
            children: [
              for (final part in item['parts'] as List<Map<String, Object>>)
                if (part['png'] != null || part['pngPath'] != null)
                  pw.Positioned(
                    left: (part['left'] as double?) ?? 0,
                    top: (part['top'] as double?) ?? 0,
                    child: pw.Image(
                      image(part),
                      width: (part['width'] as double?) ?? width,
                      height: (part['height'] as double?) ?? height,
                      fit: pw.BoxFit.fill,
                    ),
                  )
                else if (part['textLines'] != null)
                  pw.CustomPaint(
                    size: PdfPoint(width, height),
                    painter: (canvas, _) => _paintPdfText(
                      canvas,
                      part,
                      height,
                      fonts[part['font']]!.getFont(context),
                    ),
                  )
                else if (part['paper'] != null)
                  pw.CustomPaint(
                    size: PdfPoint(width, height),
                    painter: (canvas, _) =>
                        _paintPdfPaper(canvas, part, width, height),
                  )
                else
                  pw.CustomPaint(
                    size: PdfPoint(width, height),
                    painter: (canvas, _) =>
                        _paintPdfInk(canvas, part, width, height),
                  ),
            ],
          );
        },
      ),
    );
  }
  if (input['output'] is String) {
    final output = stage.DiskPdfStream(input['output'] as String);
    try {
      await pdf.write(output, enableEventLoopBalancing: true);
    } finally {
      output.close();
    }
    return Uint8List(0);
  }
  return pdf.save(enableEventLoopBalancing: true);
}

Future<Uint8List> _boundedPdfImage(Uint8List bytes, int pixels) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || w * h > 16 * 1024 * 1024)
      throw const FormatException('Immagine PDF oltre il limite');
    final scale = math.min(1.0, math.sqrt(pixels / (w * h)));
    var width = math.max(1, (w * scale).floor()),
        height = math.max(1, (h * scale).floor());
    if (width * height > pixels) {
      if (width >= height)
        width = math.max(1, pixels ~/ height);
      else
        height = math.max(1, pixels ~/ width);
    }
    codec = await descriptor.instantiateCodec(
      targetWidth: width,
      targetHeight: height,
    );
    image = (await codec.getNextFrame()).image;
    // Keep already bounded PNG bytes. Decoding one frame still validates
    // the payload; avoiding another PNG encoding saves CPU and allocations.
    final pngInput =
        bytes.length >= 8 &&
        bytes[0] == 137 &&
        bytes[1] == 80 &&
        bytes[2] == 78 &&
        bytes[3] == 71 &&
        bytes[4] == 13 &&
        bytes[5] == 10 &&
        bytes[6] == 26 &&
        bytes[7] == 10;
    if (w == width && h == height && pngInput) return bytes;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw StateError('Immagine PDF non disponibile');
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

String? _vectorFontAsset(XppText text) => switch (text.fontFamily ?? 'Sans') {
  'Sans' || 'sans-serif' || 'Roboto'
      when !kIsWeb && defaultTargetPlatform == TargetPlatform.android =>
    '/system/fonts/Roboto-Regular.ttf',
  'Open Sans' => 'fonts/Open Sans/OpenSans-Regular.ttf',
  'Inter' => 'fonts/Inter/Inter-Variable.ttf',
  'VT323' => 'fonts/VT323/VT323-Regular.ttf',
  _ => null,
};

Map<String, Object> _vectorText(XppText text, Size size, String asset) {
  final painter = TextPainter(
    text: TextSpan(
      text: text.text,
      style: TextStyle(
        fontFamily: text.fontFamily ?? 'Sans',
        fontSize: text.size ?? 12,
      ),
    ),
    textDirection: TextDirection.ltr,
  );
  try {
    painter.layout(maxWidth: size.width);
    final lines = <Map<String, Object>>[];
    for (final line in painter.computeLineMetrics()) {
      final position = painter.getPositionForOffset(
        Offset(line.left, line.baseline - line.ascent / 2),
      );
      final range = painter.getLineBoundary(position);
      lines.add({
        'text': (text.text ?? '')
            .substring(range.start, range.end)
            .replaceAll('\n', '')
            .replaceAll('\r', ''),
        'x': (text.offset?.dx ?? 0) + line.left,
        'y': (text.offset?.dy ?? 0) + line.baseline,
      });
    }
    return {
      'textLines': lines,
      'font': asset,
      'size': text.size ?? 12,
      'color': (text.color ?? Colors.black).toARGB32(),
      'opacity': (text.color ?? Colors.black).a,
    };
  } finally {
    painter.dispose();
  }
}

void _paintPdfText(
  PdfGraphics canvas,
  Map<String, Object> part,
  double height,
  PdfFont font,
) {
  canvas.saveContext();
  canvas.setFillColor(PdfColor.fromInt(part['color'] as int));
  canvas.setGraphicState(PdfGraphicState(opacity: part['opacity'] as double));
  for (final line in part['textLines'] as List<Map<String, Object>>) {
    canvas.drawString(
      font,
      part['size'] as double,
      line['text'] as String,
      line['x'] as double,
      height - (line['y'] as double),
    );
  }
  canvas.restoreContext();
}

void _paintPdfPaper(
  PdfGraphics canvas,
  Map<String, Object> part,
  double width,
  double height,
) {
  canvas.saveContext();
  final paperColor = Color(part['color'] as int);
  canvas.setFillColor(PdfColor.fromInt(paperColor.toARGB32()));
  canvas.setGraphicState(PdfGraphicState(opacity: paperColor.a));
  canvas.drawRect(0, 0, width, height);
  canvas.fillPath();
  canvas.setGraphicState(const PdfGraphicState(opacity: 1));
  final kind = part['paper'] as String;
  void circle(double x, double y, double r) {
    canvas.drawEllipse(x, height - y, r, r);
    canvas.fillPath();
  }

  if (kind.startsWith('nothing')) {
    canvas.setFillColor(
      kind == 'nothingDark' ? PdfColors.white : PdfColors.black,
    );
    final alpha = kind == 'nothingDark' ? .18 : .22;
    for (double y = 16; y < height - 2; y += 16) {
      final margin = (y - 40).abs() < 8;
      canvas.setGraphicState(
        PdfGraphicState(opacity: margin ? alpha * 1.8 : alpha),
      );
      for (double x = 16; x < width - 2; x += 16) {
        circle(x, y, margin ? 1.1 : .8);
      }
    }
    canvas.setGraphicState(const PdfGraphicState(opacity: 1));
    canvas.setFillColor(PdfColor.fromInt(0xffd71921));
    circle(width - 24, 24, 3);
    canvas.setGraphicState(const PdfGraphicState(opacity: .55));
    canvas.setStrokeColor(PdfColor.fromInt(0xffd71921));
    canvas.setLineWidth(1);
    canvas.drawEllipse(width - 24, height - 24, 6, 6);
    canvas.strokePath();
  } else if (kind != 'plain') {
    canvas.setGraphicState(const PdfGraphicState(opacity: .3));
    canvas.setStrokeColor(PdfColor.fromInt(0xff9e9e9e));
    canvas.setFillColor(PdfColor.fromInt(0xff9e9e9e));
    canvas.setLineWidth(1);
    final spacing = kind == 'lines'
        ? 24.0
        : kind == 'graph'
        ? graphPaperSpacing
        : XppPageSize.pt2mm(5);
    for (double y = spacing; y < height; y += spacing) {
      if (kind == 'dot') {
        for (double x = spacing; x < width; x += spacing) {
          circle(x, y, XppPageSize.pt2mm(.5));
        }
      } else {
        canvas.drawLine(0, height - y, width, height - y);
        canvas.strokePath();
      }
    }
    if (kind == 'graph') {
      for (double x = spacing; x < width; x += spacing) {
        canvas.drawLine(x, 0, x, height);
        canvas.strokePath();
      }
    }
  }
  canvas.restoreContext();
}

// Selection bounds are approximate for text. Export crops must measure actual
// glyphs and wrapped lines, otherwise a sharp crop can silently truncate them.
Rect? _exportContentBounds(XppContent content, Size pageSize) {
  TextStyle? style;
  String? text;
  Offset? offset;
  if (content is XppText) {
    text = content.text;
    offset = content.offset;
    style = TextStyle(
      fontSize: content.size ?? 12,
      fontFamily: content.fontFamily ?? 'Sans',
    );
  } else if (content is XppTexImage) {
    text = content.text;
    offset = content.topLeft;
    style = const TextStyle(
      fontSize: 18,
      fontStyle: FontStyle.italic,
      fontFamily: 'serif',
    );
  }
  if (style == null || offset == null) return content.bounds();
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  );
  try {
    painter.layout(
      maxWidth: content is XppText ? pageSize.width : double.infinity,
    );
    return offset & painter.size;
  } finally {
    painter.dispose();
  }
}

// Uses the same circles and tapered quadrilaterals as InkGeometry. Uniform-width
// freehand strokes map directly to a single round-capped/round-joined PDF
// stroke (exact union of circles + constant-width quads, without seams at
// highlighter intersections). Variable-pressure strokes use a single nonzero
// fill so intersections never darken.
void _paintPdfInk(
  PdfGraphics canvas,
  Map<String, Object> part,
  double width,
  double height,
) {
  final rawInk = part['ink'];
  final Float64List samples;
  if (rawInk is Float64List) {
    samples = rawInk;
  } else {
    final list = rawInk as List<List<double>>;
    samples = Float64List(list.length * 3);
    for (var i = 0; i < list.length; i++) {
      final p = list[i];
      final base = i * 3;
      samples[base] = p[0];
      samples[base + 1] = p[1];
      samples[base + 2] = p[2];
    }
  }
  final sampleCount = samples.length ~/ 3;
  if (sampleCount == 0) return;

  void drawQuad(
    double ax,
    double ay,
    double ar,
    double bx,
    double by,
    double br,
  ) {
    final dx = bx - ax, dy = by - ay;
    final distance = math.sqrt(dx * dx + dy * dy);
    if (distance == 0) return;
    final nx = -dy / distance, ny = dx / distance;
    canvas.moveTo(ax - nx * ar, height - (ay - ny * ar));
    canvas.lineTo(bx - nx * br, height - (by - ny * br));
    canvas.lineTo(bx + nx * br, height - (by + ny * br));
    canvas.lineTo(ax + nx * ar, height - (ay + ny * ar));
    canvas.closePath();
  }

  final rawCuts = part['cuts'];
  final Float64List cuts;
  if (rawCuts is Float64List) {
    cuts = rawCuts;
  } else {
    final list = rawCuts as List<List<double>>;
    cuts = Float64List(list.length * 5);
    for (var i = 0; i < list.length; i++) {
      final c = list[i];
      final base = i * 5;
      cuts[base] = c[0];
      cuts[base + 1] = c[1];
      cuts[base + 2] = c[2];
      cuts[base + 3] = c[3];
      cuts[base + 4] = c[4];
    }
  }
  final cutCount = cuts.length ~/ 5;

  canvas.saveContext();
  // Intersect complements of each primitive: overlapping cuts subtract their
  // union, rather than producing the holes of a single even-odd mask.
  for (var i = 0; i < cutCount; i++) {
    final base = i * 5;
    final ax = cuts[base], ay = cuts[base + 1];
    final bx = cuts[base + 2], by = cuts[base + 3];
    final r = cuts[base + 4];
    canvas.drawRect(0, 0, width, height);
    canvas.drawEllipse(ax, height - ay, r, r);
    canvas.clipPath(evenOdd: true);
    canvas.drawRect(0, 0, width, height);
    canvas.drawEllipse(bx, height - by, r, r);
    canvas.clipPath(evenOdd: true);
    if (ax != bx || ay != by) {
      canvas.drawRect(0, 0, width, height);
      drawQuad(ax, ay, r, bx, by, r);
      canvas.clipPath(evenOdd: true);
    }
  }
  final pdfColor = PdfColor.fromInt(part['color'] as int);
  canvas.setFillColor(pdfColor);
  canvas.setGraphicState(PdfGraphicState(opacity: part['opacity'] as double));
  if (part['shape'] == true) {
    final lastBase = (sampleCount - 1) * 3;
    final closed =
        (samples[0] - samples[lastBase]).abs() +
            (samples[1] - samples[lastBase + 1]).abs() <
        1;
    final pointCount =
        closed &&
            sampleCount > 1 &&
            math.sqrt(
                  math.pow(samples[0] - samples[lastBase], 2) +
                      math.pow(samples[1] - samples[lastBase + 1], 2),
                ) <
                1
        ? sampleCount - 1
        : sampleCount;
    canvas.setStrokeColor(pdfColor);
    canvas.setLineWidth(part['lineWidth'] as double);
    canvas.setLineCap(PdfLineCap.round);
    canvas.setLineJoin(PdfLineJoin.round);
    canvas.moveTo(samples[0], height - samples[1]);
    if (part['smooth'] == true && sampleCount >= 4) {
      int at(int i) =>
          (closed ? i % pointCount : i.clamp(0, pointCount - 1)) * 3;
      final segs = closed ? pointCount : pointCount - 1;
      for (var i = 0; i < segs; i++) {
        final i0 = at(i - 1), i1 = at(i), i2 = at(i + 1), i3 = at(i + 2);
        canvas.curveTo(
          samples[i1] + (samples[i2] - samples[i0]) / 6,
          height - (samples[i1 + 1] + (samples[i2 + 1] - samples[i0 + 1]) / 6),
          samples[i2] - (samples[i3] - samples[i1]) / 6,
          height - (samples[i2 + 1] - (samples[i3 + 1] - samples[i1 + 1]) / 6),
          samples[i2],
          height - samples[i2 + 1],
        );
      }
    } else {
      for (var i = 1; i < sampleCount; i++) {
        final base = i * 3;
        canvas.lineTo(samples[base], height - samples[base + 1]);
      }
    }
    if (closed) canvas.closePath();
    canvas.strokePath();
    canvas.restoreContext();
    return;
  }
  final r0 = samples[2];
  var uniformWidth = true;
  var hasDistinctSegment = false;
  final x0 = samples[0], y0 = samples[1];
  for (var i = 1; i < sampleCount; i++) {
    final base = i * 3;
    if ((samples[base + 2] - r0).abs() > 1e-6) {
      uniformWidth = false;
      break;
    }
    if (!hasDistinctSegment &&
        (samples[base] != x0 || samples[base + 1] != y0)) {
      hasDistinctSegment = true;
    }
  }
  if (uniformWidth) {
    if (!hasDistinctSegment) {
      canvas.drawEllipse(x0, height - y0, r0, r0, clockwise: false);
      canvas.fillPath();
    } else {
      canvas.setStrokeColor(pdfColor);
      canvas.setLineWidth(r0 * 2);
      canvas.setLineCap(PdfLineCap.round);
      canvas.setLineJoin(PdfLineJoin.round);
      canvas.moveTo(x0, height - y0);
      var lastX = x0, lastY = y0;
      for (var i = 1; i < sampleCount; i++) {
        final base = i * 3;
        final x = samples[base], y = samples[base + 1];
        if (x == lastX && y == lastY) continue;
        canvas.lineTo(x, height - y);
        lastX = x;
        lastY = y;
      }
      canvas.strokePath();
    }
    canvas.restoreContext();
    return;
  }
  double? px, py, pr;
  for (var i = 0; i < sampleCount; i++) {
    final base = i * 3;
    final x = samples[base], y = samples[base + 1], r = samples[base + 2];
    if (px != null && (x != px || y != py)) {
      drawQuad(px, py!, pr!, x, y, r);
    }
    // Flipping the page Y axis reverses polygon winding.
    canvas.drawEllipse(x, height - y, r, r, clockwise: false);
    canvas.closePath();
    px = x;
    py = y;
    pr = r;
  }
  canvas.fillPath();
  canvas.restoreContext();
}

/// Shares the editor's content painters; images are decoded before painting,
/// so export never captures an asynchronous grey placeholder.
Future<Uint8List> rasterizeExportPage(
  XppPage page, {
  Uint8List? backgroundBytes,
  bool paintBackground = true,
  Rect? region,
  double maxScale = 2,
  int maxDimension = 4096,
  int pixelBudget = 4000000,
  bool clipToPage = true,
}) async {
  if (maxDimension < 1 || pixelBudget < 1) {
    throw ArgumentError('Raster budget must be positive');
  }
  if (page.infinite) page = exportPageSnapshot(page);
  final size = (page.pageSize ?? XppPageSize.a4).toSize();
  if (!size.width.isFinite || !size.height.isFinite || size.isEmpty) {
    throw StateError('Dimensioni della pagina non valide');
  }
  final area = region ?? (Offset.zero & size);
  final scale = math.min(
    maxScale,
    math.min(
      maxDimension / math.max(area.width, area.height),
      math.sqrt(pixelBudget / (area.width * area.height)),
    ),
  );
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..scale(scale)
    ..translate(-area.left, -area.top);
  final images = <ui.Image>[];
  ui.Picture? picture;
  ui.Image? output;
  Future<ui.Image> decode(Uint8List bytes, Rect destination) async {
    final targetWidth = math.max(
      1,
      math.min(maxDimension, (destination.width * scale).ceil()),
    );
    final targetHeight = math.max(
      1,
      math.min(maxDimension, (destination.height * scale).ceil()),
    );
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width > 16384 ||
          descriptor.height > 16384 ||
          descriptor.width * descriptor.height > 16 * 1024 * 1024)
        throw const FormatException('Dimensioni immagine oltre il limite');
      final imageCount =
          (backgroundBytes == null ? 0 : 1) +
          (page.layers
                  ?.where((l) => l.visible)
                  .expand((l) => l.content ?? <XppContent?>[])
                  .whereType<XppImage>()
                  .length ??
              0);
      final budget = math.max(1, pixelBudget ~/ math.max(1, imageCount));
      final shrink = math.min(
        1.0,
        math.sqrt(budget / (targetWidth * targetHeight)),
      );
      var width = math.max(1, (targetWidth * shrink).floor()),
          height = math.max(1, (targetHeight * shrink).floor());
      if (width * height > budget) {
        if (width >= height)
          width = math.max(1, budget ~/ height);
        else
          height = math.max(1, budget ~/ width);
      }
      codec = await descriptor.instantiateCodec(
        targetWidth: width,
        targetHeight: height,
      );
      final image = (await codec.getNextFrame()).image;
      images.add(image);
      return image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  void drawImage(ui.Image image, Rect destination) => canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    destination,
    Paint()..filterQuality = FilterQuality.high,
  );
  try {
    canvas.clipRect(clipToPage ? Offset.zero & size : area);
    if (paintBackground) {
      if (!clipToPage) {
        canvas.drawRect(
          area,
          Paint()
            ..color = page.background is XppBackgroundNothingDark
                ? const Color(0xff161616)
                : Colors.white,
        );
      }
      paintPaperBackground(canvas, size, page.background);
    }
    if (backgroundBytes != null) {
      drawImage(
        await decode(backgroundBytes, Offset.zero & size),
        Offset.zero & size,
      );
    }
    int batch = 0;
    for (final layer in page.layers ?? <XppLayer>[]) {
      if (!layer.visible) continue;
      for (final content in layer.content ?? <XppContent?>[]) {
        if (content == null) continue;
        if (++batch % 64 == 0) await Future<void>.delayed(Duration.zero);
        if (content is XppImage) {
          if (content.data == null ||
              content.topLeft == null ||
              content.bottomRight == null) {
            throw StateError('Immagine non valida nel documento');
          }
          drawImage(
            await decode(content.data!, content.bounds()!),
            content.bounds()!,
          );
        } else {
          canvas.save();
          final offset = content.getOffset();
          if (offset != null) canvas.translate(offset.dx, offset.dy);
          content.paintToCanvas(canvas, size);
          canvas.restore();
        }
      }
    }
    picture = recorder.endRecording();
    output = await picture.toImage(
      math.max(1, (area.width * scale).ceil()),
      math.max(1, (area.height * scale).ceil()),
    );
    final data = await output.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Impossibile creare la pagina PDF');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    output?.dispose();
    (picture ?? recorder.endRecording()).dispose();
    for (final image in images) {
      image.dispose();
    }
  }
}
