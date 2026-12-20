import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/src/decoded_image_cache.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

// Importiamo le VERE classi dal loro file originale (che ha paintToCanvas)
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppLayer.dart';
import 'package:xournalpp/src/XppPage.dart';
import 'package:xournalpp/src/XppPageSize.dart';

class XppPageStack extends StatefulWidget {
  final XppPage? page;
  final bool renderPdfBackground;
  final double? displayWidth;
  final ValueListenable<bool>? bypassRasterCache;
  final ValueListenable<bool>? deferVectorPaintWhileCaching;

  const XppPageStack({
    Key? key,
    this.page,
    this.renderPdfBackground = true,
    this.displayWidth,
    this.bypassRasterCache,
    this.deferVectorPaintWhileCaching,
  }) : super(key: key);

  @override
  XppPageStackState createState() => XppPageStackState();
}

class XppPageStackState extends State<XppPageStack>
    with AutomaticKeepAliveClientMixin {
  GlobalKey pngKey = GlobalKey();
  XppPage? page;

  XppBackground? _lastKnownBackground;
  XppPageSize? _lastKnownSize;
  Widget background = Container();
  final ValueNotifier<int> _inkRevision = ValueNotifier(0);

  @override
  void initState() {
    page = widget.page;
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    DecodedImageCache.shared.retain(this, [
      for (final layer in page!.layers ?? <XppLayer>[])
        if (layer.visible) ...[
          for (final image in (layer.content ?? []).whereType<XppImage>())
            if (image.data != null) image.data!,
        ],
    ]);
    List<Widget> children = [];

    if (page!.background != null &&
        (_lastKnownBackground != page!.background ||
            _lastKnownSize != page!.pageSize)) {
      _lastKnownBackground = page!.background;
      _lastKnownSize = page!.pageSize;
      // Il RepaintBoundary per lo sfondo
      background =
          page!.background is XppBackgroundPdf && !widget.renderPdfBackground
          ? const SizedBox.shrink()
          : RepaintBoundary(child: page!.background!.render());
    }
    children.add(background);

    // Iteriamo sui layer passando anche le dimensioni della pagina al nuovo pittore
    if (page!.layers != null) {
      children.addAll(
        page!.layers!
            .where((layer) => layer.visible)
            .map(
              (e) => XppLayerStack(
                layer: e,
                pageSize: Size(page!.pageSize!.width, page!.pageSize!.height),
                repaint: _inkRevision,
                displayWidth: widget.displayWidth,
                bypassRasterCache: widget.bypassRasterCache,
                deferVectorPaintWhileCaching:
                    widget.deferVectorPaintWhileCaching,
              ),
            ),
      );
    }

    return RepaintBoundary(
      key: pngKey,
      child: SizedBox(
        width: page!.pageSize!.width,
        height: page!.pageSize!.height,
        child: Stack(children: children),
      ),
    );
  }

  void setPageData(XppPage pageData) {
    setState(() => page = pageData);
    // Editing mutates the same page/layer objects. Notify the painter directly
    // so its display list and raster cache update without moving the viewport.
    _inkRevision.value++;
  }

  Future<Uint8List> toPng() async {
    RenderRepaintBoundary boundary =
        pngKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    ui.Image image = await boundary.toImage();
    try {
      ByteData byteData = await (image.toByteData(
        format: ui.ImageByteFormat.png,
      ) as FutureOr<ByteData>);
      Uint8List pngBytes = byteData.buffer.asUint8List();
      return pngBytes;
    } finally {
      image.dispose();
    }
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(covariant XppPageStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    page = widget.page;
    if (oldWidget.renderPdfBackground != widget.renderPdfBackground) {
      _lastKnownBackground = null;
    }
  }

  @override
  void dispose() {
    DecodedImageCache.shared.release(this);
    _inkRevision.dispose();
    super.dispose();
  }
}

// ---------------------------------------------------------
// NUOVA ARCHITETTURA: Il pittore Master per i contenuti
// ---------------------------------------------------------

/// Bounded process-wide budget for transient in-memory layer snapshots
/// (zero disk state). When full, layers simply paint vector paths directly.
abstract final class _LayerSnapshotBudget {
  static const int maxBytes = 64 * 1024 * 1024;
  static const int maxEdgePx = 2560;
  static int _usedBytes = 0;

  @visibleForTesting
  static int get usedBytes => _usedBytes;

  static bool canReserve(int bytes) =>
      bytes > 0 && _usedBytes + bytes <= maxBytes;

  static void reserve(int bytes) {
    _usedBytes += bytes;
  }

  static void release(int bytes) {
    _usedBytes = math.max(0, _usedBytes - bytes);
  }
}

void _paintLayerContents(
  Canvas canvas,
  Size size,
  List<XppContent?> layerContents,
) {
  for (final element in layerContents) {
    if (element != null) {
      canvas.save();

      final offset = element.getOffset();
      if (offset != null) {
        canvas.translate(offset.dx, offset.dy);
      }

      element.paintToCanvas(canvas, size);

      canvas.restore();
    }
  }
}

/// Serializes async band rasterizations process-wide so at most one small
/// horizontal strip (`~1.8 MB`) records and calls `picture.toImage` per frame,
/// eliminating multi-frame `toImageSync` stalls on heavy notes.
class _BandRasterJob {
  const _BandRasterJob({required this.isCancelled, required this.run});
  final bool Function() isCancelled;
  final Future<void> Function() run;
}

abstract final class _BandRasterQueue {
  static final List<_BandRasterJob> _jobs = <_BandRasterJob>[];
  static bool _scheduled = false;
  static bool _running = false;

  static void enqueue(_BandRasterJob job) {
    _jobs.add(job);
    _schedulePump();
  }

  static void _schedulePump() {
    if (_scheduled || _running || _jobs.isEmpty) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _pumpNext();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  static void _pumpNext() {
    if (_running) return;
    while (_jobs.isNotEmpty) {
      final job = _jobs.removeAt(0);
      if (job.isCancelled()) continue;
      _running = true;
      job.run().whenComplete(() {
        _running = false;
        _schedulePump();
      });
      return;
    }
  }
}

class _RasterBand {
  _RasterBand({
    required this.topPx,
    required this.bottomPx,
    required this.pageRect,
    required this.elements,
    required this.imageSources,
  });

  final int topPx;
  final int bottomPx;
  final Rect pageRect;
  final List<XppContent?> elements;
  final List<Uint8List> imageSources;

  ui.Image? image;
  int bytes = 0;
  bool queued = false;
  bool failed = false;
  bool waitingForImage = false;
  Map<Uint8List, ui.Image?>? seenImages;

  int get pxHeight => bottomPx - topPx;
  bool get isEmpty => elements.isEmpty;

  void disposeImage() {
    final img = image;
    if (img != null) {
      image = null;
      _LayerSnapshotBudget.release(bytes);
      bytes = 0;
      img.dispose();
    }
    queued = false;
    failed = false;
    waitingForImage = false;
    seenImages = null;
  }
}

/// Holds transient in-memory horizontal band snapshots ([ui.Image]) of a
/// static layer. Empty bands allocate 0 bytes and populated bands rasterize
/// asynchronously one strip per frame via `picture.toImage`, keeping both UI
/// recording and Impeller rasterization well inside the 8.33 ms 120 Hz budget.
class _LayerRasterCache {
  List<_RasterBand> _bands = const <_RasterBand>[];
  final Map<Uint8List, ui.Image?> _layerImageSnapshot =
      <Uint8List, ui.Image?>{};
  int _pxW = 0;
  int _pxH = 0;
  Size _pageSize = Size.zero;
  List<XppContent?>? _contents;
  int _contentLength = -1;
  bool _eligible = false;
  bool _dirty = true;
  bool _disposed = false;
  int _generation = 0;

  @visibleForTesting
  bool get hasSnapshot => _bands.any((b) => b.image != null);

  /// Returns `true` only if one of THIS layer's own [XppImage] sources changed
  /// decode state (so unrelated thumbnail updates elsewhere never flicker or
  /// re-rasterize this layer).
  bool didLayerImagesChange() {
    if (_layerImageSnapshot.isEmpty) return false;
    for (final entry in _layerImageSnapshot.entries) {
      final current = DecodedImageCache.shared.lookup(entry.key);
      if (!identical(current, entry.value)) {
        return true;
      }
    }
    return false;
  }

  void invalidate() {
    _generation++;
    _dirty = true;
    _disposeBands();
    _layerImageSnapshot.clear();
  }

  void disposeAll() {
    _disposed = true;
    _generation++;
    _disposeBands();
    _layerImageSnapshot.clear();
  }

  void _disposeBands() {
    for (final band in _bands) {
      band.disposeImage();
    }
    _bands = const <_RasterBand>[];
  }

  void _indexLayerImages(List<XppContent?> contents) {
    _layerImageSnapshot.clear();
    for (final element in contents) {
      if (element is XppImage) {
        final data = element.data;
        if (data != null && !_layerImageSnapshot.containsKey(data)) {
          _layerImageSnapshot[data] = DecodedImageCache.shared.lookup(data);
        }
      }
    }
  }

  bool _isWorthCaching(List<XppContent?> contents) {
    var nonNull = 0;
    var strokePoints = 0;
    for (final element in contents) {
      if (element == null) continue;
      nonNull++;
      if (element is XppStroke) {
        strokePoints += element.points?.length ?? 0;
      }
      if (nonNull >= 24 || strokePoints >= 400) {
        return true;
      }
    }
    return false;
  }

  void _prepare({
    required List<XppContent?> contents,
    required Size pageSize,
    required int targetPxW,
    required int targetPxH,
  }) {
    final bool sameSource =
        !_dirty &&
        identical(_contents, contents) &&
        _contentLength == contents.length &&
        _pageSize == pageSize &&
        _pxW == targetPxW &&
        _pxH == targetPxH;
    if (sameSource) return;

    _generation++;
    _disposeBands();
    _contents = contents;
    _contentLength = contents.length;
    _pageSize = pageSize;
    _pxW = targetPxW;
    _pxH = targetPxH;
    _dirty = false;

    _indexLayerImages(contents);
    _eligible =
        pageSize.width > 0 &&
        pageSize.height > 0 &&
        targetPxW >= 1 &&
        targetPxH >= 1 &&
        _isWorthCaching(contents);
    if (!_eligible) return;

    final int bandCount = (targetPxH / 320.0).ceil().clamp(1, 8);
    final double scaleY = pageSize.height / targetPxH;
    final List<List<XppContent?>> buckets = List.generate(
      bandCount,
      (_) => <XppContent?>[],
    );
    final List<List<Uint8List>> imgBuckets = List.generate(
      bandCount,
      (_) => <Uint8List>[],
    );
    final List<Rect> bandRects = List.generate(bandCount, (i) {
      final int y0 = (i * targetPxH) ~/ bandCount;
      final int y1 = ((i + 1) * targetPxH) ~/ bandCount;
      return Rect.fromLTRB(0, y0 * scaleY, pageSize.width, y1 * scaleY);
    });

    for (final element in contents) {
      if (element == null) continue;
      final Rect? rawBounds = element.bounds();
      final Rect? padded = rawBounds?.inflate(4.0);
      final Uint8List? imgBytes =
          element is XppImage ? element.data : null;
      for (var i = 0; i < bandCount; i++) {
        if (padded == null || padded.overlaps(bandRects[i])) {
          buckets[i].add(element);
          if (imgBytes != null) imgBuckets[i].add(imgBytes);
        }
      }
    }

    _bands = List.generate(bandCount, (i) {
      final int y0 = (i * targetPxH) ~/ bandCount;
      final int y1 = ((i + 1) * targetPxH) ~/ bandCount;
      return _RasterBand(
        topPx: y0,
        bottomPx: y1,
        pageRect: bandRects[i],
        elements: buckets[i],
        imageSources: imgBuckets[i],
      );
    });
  }

  void _enqueueBandIfNeeded(
    _RasterBand band, {
    required VoidCallback onReady,
  }) {
    if (_disposed || band.isEmpty || band.image != null || band.queued || band.failed) {
      return;
    }
    if (band.pxHeight < 1 || _pxW < 1) return;

    // Wait for any XppImage intersecting THIS band without blocking others.
    for (final src in band.imageSources) {
      if (DecodedImageCache.shared.lookup(src) == null) {
        band.waitingForImage = true;
        return;
      }
    }
    band.waitingForImage = false;

    final int bytes = _pxW * band.pxHeight * 4;
    if (!_LayerSnapshotBudget.canReserve(bytes)) {
      band.failed = true;
      return;
    }

    band.queued = true;
    final int gen = _generation;
    final int pxW = _pxW;
    final int bandPxH = band.pxHeight;
    final int topPx = band.topPx;
    final Size pageSize = _pageSize;
    final List<XppContent?> elements = band.elements;
    final List<Uint8List> imageSources = band.imageSources;

    _BandRasterQueue.enqueue(
      _BandRasterJob(
        isCancelled: () => _disposed || gen != _generation,
        run: () async {
          if (_disposed || gen != _generation) return;
          // Re-verify image readiness at raster time so we never bake a grey
          // placeholder into a band snapshot.
          final Map<Uint8List, ui.Image?> seen = <Uint8List, ui.Image?>{};
          for (final src in imageSources) {
            final decoded = DecodedImageCache.shared.lookup(src);
            if (decoded == null) {
              band.queued = false;
              band.waitingForImage = true;
              return;
            }
            seen[src] = decoded;
          }
          if (!_LayerSnapshotBudget.canReserve(bytes)) {
            band.queued = false;
            band.failed = true;
            return;
          }

          final recorder = ui.PictureRecorder();
          final recCanvas = Canvas(recorder);
          recCanvas.clipRect(
            Offset.zero & Size(pxW.toDouble(), bandPxH.toDouble()),
          );
          recCanvas.translate(0.0, -topPx.toDouble());
          recCanvas.scale(
            pxW / pageSize.width,
            _pxH / pageSize.height,
          );
          _paintLayerContents(recCanvas, pageSize, elements);
          final picture = recorder.endRecording();
          ui.Image? snapshot;
          try {
            snapshot = await picture.toImage(pxW, bandPxH);
          } catch (_) {
            if (!_disposed && gen == _generation) {
              band.queued = false;
              band.failed = true;
            }
            return;
          } finally {
            picture.dispose();
          }

          if (_disposed || gen != _generation) {
            snapshot.dispose();
            return;
          }
          if (!_LayerSnapshotBudget.canReserve(bytes)) {
            snapshot.dispose();
            band.queued = false;
            band.failed = true;
            return;
          }

          band.image = snapshot;
          band.bytes = bytes;
          band.queued = false;
          band.seenImages = seen;
          _LayerSnapshotBudget.reserve(bytes);
          onReady();
        },
      ),
    );
  }

  void paint({
    required Canvas canvas,
    required List<XppContent?> contents,
    required Size pageSize,
    required int targetPxW,
    required int targetPxH,
    required bool deferVectorPaintWhileCaching,
    required VoidCallback onBandReady,
  }) {
    _prepare(
      contents: contents,
      pageSize: pageSize,
      targetPxW: targetPxW,
      targetPxH: targetPxH,
    );
    if (!_eligible) {
      _paintLayerContents(canvas, pageSize, contents);
      return;
    }

    final Paint blitPaint = Paint()
      ..filterQuality = FilterQuality.low
      ..isAntiAlias = false;

    for (final band in _bands) {
      if (band.isEmpty) continue;
      final ui.Image? img = band.image;
      if (img != null) {
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          band.pageRect,
          blitPaint,
        );
        continue;
      }

      _enqueueBandIfNeeded(band, onReady: onBandReady);
      // While the botanical opening veil is 100% opaque and this band is
      // queued for async rasterization, skip heavy raw vector tessellation so
      // 1.raster stays well inside the 120 Hz budget. Once the veil enters
      // prewarm/dissolve (or outside opening), draw clipped vectors directly.
      if (deferVectorPaintWhileCaching && band.queued && !band.failed) {
        continue;
      }
      canvas.save();
      canvas.clipRect(band.pageRect);
      _paintLayerContents(canvas, pageSize, band.elements);
      canvas.restore();
    }
  }
}

class XppLayerStack extends StatefulWidget {
  final XppLayer? layer;
  final Size pageSize;
  final Listenable? repaint;
  final double? displayWidth;
  final ValueListenable<bool>? bypassRasterCache;
  final ValueListenable<bool>? deferVectorPaintWhileCaching;

  const XppLayerStack({
    Key? key,
    this.layer,
    required this.pageSize,
    this.repaint,
    this.displayWidth,
    this.bypassRasterCache,
    this.deferVectorPaintWhileCaching,
  }) : super(key: key);

  @override
  State<XppLayerStack> createState() => _XppLayerStackState();
}

class _XppLayerStackState extends State<XppLayerStack> {
  final _LayerRasterCache _cache = _LayerRasterCache();
  final _ManualNotifier _repaintNotifier = _ManualNotifier();

  @override
  void initState() {
    super.initState();
    widget.repaint?.addListener(_handleContentInvalidated);
    widget.bypassRasterCache?.addListener(_handleBypassChanged);
    widget.deferVectorPaintWhileCaching?.addListener(_handleDeferChanged);
    DecodedImageCache.shared.addListener(_handleImageCacheChanged);
  }

  void _handleContentInvalidated() {
    _cache.invalidate();
    _repaintNotifier.ping();
  }

  void _handleBypassChanged() {
    _repaintNotifier.ping();
  }

  void _handleDeferChanged() {
    if (widget.deferVectorPaintWhileCaching?.value != true) {
      _repaintNotifier.ping();
    }
  }

  void _handleImageCacheChanged() {
    if (_cache.didLayerImagesChange()) {
      _cache.invalidate();
      _repaintNotifier.ping();
    }
  }

  void _handleBandReady() {
    if (mounted) {
      _repaintNotifier.ping();
    }
  }

  @override
  void didUpdateWidget(covariant XppLayerStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repaint != widget.repaint) {
      oldWidget.repaint?.removeListener(_handleContentInvalidated);
      widget.repaint?.addListener(_handleContentInvalidated);
    }
    if (oldWidget.bypassRasterCache != widget.bypassRasterCache) {
      oldWidget.bypassRasterCache?.removeListener(_handleBypassChanged);
      widget.bypassRasterCache?.addListener(_handleBypassChanged);
    }
    if (oldWidget.deferVectorPaintWhileCaching !=
        widget.deferVectorPaintWhileCaching) {
      oldWidget.deferVectorPaintWhileCaching?.removeListener(
        _handleDeferChanged,
      );
      widget.deferVectorPaintWhileCaching?.addListener(_handleDeferChanged);
    }
    if (!identical(oldWidget.layer?.content, widget.layer?.content) ||
        oldWidget.pageSize != widget.pageSize ||
        oldWidget.displayWidth != widget.displayWidth) {
      _cache.invalidate();
    }
  }

  @override
  void dispose() {
    widget.repaint?.removeListener(_handleContentInvalidated);
    widget.bypassRasterCache?.removeListener(_handleBypassChanged);
    widget.deferVectorPaintWhileCaching?.removeListener(_handleDeferChanged);
    DecodedImageCache.shared.removeListener(_handleImageCacheChanged);
    _cache.disposeAll();
    _repaintNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final contents = widget.layer?.content;
    if (widget.layer == null || contents == null) return const SizedBox();

    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double effW =
        (widget.displayWidth != null && widget.displayWidth! > 0)
        ? widget.displayWidth! * dpr
        : widget.pageSize.width * dpr;
    final double aspect =
        widget.pageSize.width > 0 && widget.pageSize.height > 0
        ? widget.pageSize.height / widget.pageSize.width
        : 1.0;
    final double effH = effW * aspect;
    final double maxDim = math.max(effW, effH);
    final double clampScale = maxDim > _LayerSnapshotBudget.maxEdgePx
        ? _LayerSnapshotBudget.maxEdgePx / maxDim
        : 1.0;
    final int pxW = (effW * clampScale).round().clamp(
      1,
      _LayerSnapshotBudget.maxEdgePx,
    );
    final int pxH = (effH * clampScale).round().clamp(
      1,
      _LayerSnapshotBudget.maxEdgePx,
    );

    return RepaintBoundary(
      child: CustomPaint(
        painter: _CachedLayerPainter(
          layerContents: contents,
          cache: _cache,
          targetPxW: pxW,
          targetPxH: pxH,
          bypassRasterCache: widget.bypassRasterCache,
          deferVectorPaintWhileCaching: widget.deferVectorPaintWhileCaching,
          onBandReady: _handleBandReady,
          repaint: _repaintNotifier,
        ),
        size: widget.pageSize,
      ),
    );
  }
}

class _ManualNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _CachedLayerPainter extends CustomPainter {
  final List<XppContent?> layerContents;
  final _LayerRasterCache cache;
  final int targetPxW;
  final int targetPxH;
  final ValueListenable<bool>? bypassRasterCache;
  final ValueListenable<bool>? deferVectorPaintWhileCaching;
  final VoidCallback onBandReady;

  _CachedLayerPainter({
    required this.layerContents,
    required this.cache,
    required this.targetPxW,
    required this.targetPxH,
    this.bypassRasterCache,
    this.deferVectorPaintWhileCaching,
    required this.onBandReady,
    Listenable? repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (bypassRasterCache?.value == true) {
      _paintLayerContents(canvas, size, layerContents);
      return;
    }
    cache.paint(
      canvas: canvas,
      contents: layerContents,
      pageSize: size,
      targetPxW: targetPxW,
      targetPxH: targetPxH,
      deferVectorPaintWhileCaching:
          deferVectorPaintWhileCaching?.value == true,
      onBandReady: onBandReady,
    );
  }

  @override
  bool shouldRepaint(covariant _CachedLayerPainter oldDelegate) =>
      !identical(layerContents, oldDelegate.layerContents) ||
      targetPxW != oldDelegate.targetPxW ||
      targetPxH != oldDelegate.targetPxH ||
      bypassRasterCache != oldDelegate.bypassRasterCache ||
      deferVectorPaintWhileCaching != oldDelegate.deferVectorPaintWhileCaching;
}

class XppMasterPainter extends CustomPainter {
  final List<XppContent?> layerContents;

  XppMasterPainter({required this.layerContents, Listenable? repaint})
    : super(repaint: Listenable.merge([repaint, DecodedImageCache.shared]));

  @override
  void paint(Canvas canvas, Size size) =>
      _paintLayerContents(canvas, size, layerContents);

  // --- ECCO LA MODIFICA ---
  @override
  bool shouldRepaint(covariant XppMasterPainter oldDelegate) {
    // Ora si aggiornerà sempre non appena la gomma "mangia" un pezzo di inchiostro!
    return !identical(layerContents, oldDelegate.layerContents);
  }
}
