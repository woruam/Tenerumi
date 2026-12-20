import 'dart:math' as math;
import 'dart:ui' show PathMetric, Tangent;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:xournalpp/src/library_metadata.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_library_card.dart';

const int _kMaxEpochMillis = 8640000000000000;

DateTime? _parseDateValue(Object? value) {
  if (value is DateTime) return value.toUtc();
  if (value is int) {
    if (value.abs() > _kMaxEpochMillis) return null;
    try {
      return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
    } catch (_) {
      return null;
    }
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final parsed = DateTime.tryParse(trimmed);
    if (parsed != null) return parsed.toUtc();
  }
  return null;
}

/// Parses a note's last-modified timestamp in UTC, supporting ISO-8601 strings,
/// [DateTime] values, and legacy epoch-millisecond integers in `modifiedAt` or
/// `time`. Returns `null` when the date is missing or invalid.
DateTime? parseSectionNoteModifiedAt(Map<String, dynamic> entry) =>
    _parseDateValue(entry['modifiedAt']) ?? _parseDateValue(entry['time']);

/// Formats a section note's short numeric date label (`DD/MM/YYYY`), handling
/// both ISO-8601 `modifiedAt` and legacy `time` values.
String? formatSectionNoteShortDate(Map<String, dynamic> entry) {
  final date = parseSectionNoteModifiedAt(entry)?.toLocal();
  if (date == null) return null;
  String twoDigits(int number) => number.toString().padLeft(2, '0');
  return '${twoDigits(date.day)}/${twoDigits(date.month)}/'
      '${date.year.toString().padLeft(4, '0')}';
}

/// Returns a new list ordered by last-modified descending, placing entries
/// with missing or invalid dates last while preserving relative order on ties.
List<Map<String, dynamic>> sortSectionNotesByModifiedDesc(
  Iterable<Map<String, dynamic>> entries, {
  DateTime? Function(Map<String, dynamic> entry)? dateResolver,
}) {
  final resolve = dateResolver ?? parseSectionNoteModifiedAt;
  final indexed = <({Map<String, dynamic> entry, int index, DateTime? date})>[];
  var index = 0;
  for (final entry in entries) {
    indexed.add((entry: entry, index: index++, date: resolve(entry)));
  }
  indexed.sort((a, b) {
    final aDate = a.date;
    final bDate = b.date;
    if (aDate != null && bDate != null) {
      final byDate = bDate.compareTo(aDate);
      if (byDate != 0) return byDate;
    } else if (aDate != null) {
      return -1;
    } else if (bDate != null) {
      return 1;
    }
    return a.index.compareTo(b.index);
  });
  return [for (final item in indexed) item.entry];
}

/// Vertical note list for a single section/tag, framed by one continuous
/// sinuous botanical vine on the left with a leaf on a twig for every row.
class SectionNotesList extends StatefulWidget {
  const SectionNotesList({
    super.key,
    required this.entries,
    required this.fallbackIcon,
    required this.onTapEntry,
    this.onLongPressEntry,
    this.metadataLoader,
    this.metadataActiveListenable,
    this.openingEntryKey,
    this.emptyState,
  });

  final List<Map<String, dynamic>> entries;
  final IconData fallbackIcon;
  final ValueChanged<Map<String, dynamic>> onTapEntry;
  final ValueChanged<Map<String, dynamic>>? onLongPressEntry;
  final LibraryMetadataLoader? metadataLoader;
  final ValueListenable<bool>? metadataActiveListenable;
  final String? openingEntryKey;
  final Widget? emptyState;

  static String entryKey(Map<String, dynamic> entry) {
    final path = entry['path'];
    if (path is String && path.isNotEmpty) return path;
    return '${entry['name'] ?? ''}|${entry['tag'] ?? ''}';
  }

  @override
  State<SectionNotesList> createState() => _SectionNotesListState();
}

class _ResolvedDateCacheEntry {
  const _ResolvedDateCacheEntry({
    required this.sourceModifiedAt,
    required this.resolved,
  });

  final Object? sourceModifiedAt;
  final DateTime resolved;
}

class _SectionNotesListState extends State<SectionNotesList> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, _ResolvedDateCacheEntry> _resolvedDatesByPath = {};
  Map<String, int> _pathCounts = const {};
  List<Map<String, dynamic>> _sortedEntries = const [];
  Map<Key, int> _uniquePathIndices = const {};

  @override
  void initState() {
    super.initState();
    _rebuildSortedEntries();
  }

  @override
  void didUpdateWidget(SectionNotesList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rebuildSortedEntries();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  DateTime? _effectiveModifiedAt(
    Map<String, dynamic> entry,
    Map<String, int> pathCounts,
  ) {
    final explicitModifiedAt = _parseDateValue(entry['modifiedAt']);
    if (explicitModifiedAt != null) return explicitModifiedAt;
    final path = entry['path'];
    if (path is String && path.isNotEmpty && pathCounts[path] == 1) {
      final cached = _resolvedDatesByPath[path];
      if (cached != null && cached.sourceModifiedAt == entry['modifiedAt']) {
        return cached.resolved;
      }
    }
    return _parseDateValue(entry['time']);
  }

  Map<String, int> _computePathCounts(List<Map<String, dynamic>> entries) {
    final pathCounts = <String, int>{};
    for (final entry in entries) {
      final path = entry['path'];
      if (path is String && path.isNotEmpty) {
        pathCounts[path] = (pathCounts[path] ?? 0) + 1;
      }
    }
    return pathCounts;
  }

  void _rebuildSortedEntries() {
    final pathCounts = _computePathCounts(widget.entries);
    for (final entry in widget.entries) {
      final path = entry['path'];
      if (path is! String || path.isEmpty) continue;
      final cached = _resolvedDatesByPath[path];
      if (cached != null &&
          (cached.sourceModifiedAt != entry['modifiedAt'] ||
              _parseDateValue(entry['modifiedAt']) != null)) {
        _resolvedDatesByPath.remove(path);
      }
    }
    final sorted = sortSectionNotesByModifiedDesc(
      widget.entries,
      dateResolver: (entry) => _effectiveModifiedAt(entry, pathCounts),
    );
    _applySortedEntries(sorted, pathCounts);
  }

  void _applySortedEntries(
    List<Map<String, dynamic>> sorted,
    Map<String, int> pathCounts,
  ) {
    final uniquePathIndices = <Key, int>{};
    for (var i = 0; i < sorted.length; i++) {
      final path = sorted[i]['path'];
      if (path is String && path.isNotEmpty && pathCounts[path] == 1) {
        uniquePathIndices[ValueKey('section-note-path-$path')] = i;
      }
    }
    _pathCounts = pathCounts;
    _sortedEntries = sorted;
    _uniquePathIndices = uniquePathIndices;
  }

  void _handleMetadataLoaded(
    String path,
    Object? sourceModifiedAt,
    Map<String, dynamic> metadata,
  ) {
    if (!mounted || path.isEmpty || _pathCounts[path] != 1) return;
    final parsed =
        _parseDateValue(metadata['modifiedAt']) ??
        _parseDateValue(metadata['time']);
    if (parsed == null) return;
    final existing = _resolvedDatesByPath[path];
    if (existing != null &&
        existing.sourceModifiedAt == sourceModifiedAt &&
        existing.resolved == parsed) {
      return;
    }
    _resolvedDatesByPath[path] = _ResolvedDateCacheEntry(
      sourceModifiedAt: sourceModifiedAt,
      resolved: parsed,
    );
    final nextSorted = sortSectionNotesByModifiedDesc(
      widget.entries,
      dateResolver: (entry) => _effectiveModifiedAt(entry, _pathCounts),
    );
    bool orderChanged = nextSorted.length != _sortedEntries.length;
    if (!orderChanged) {
      for (var i = 0; i < nextSorted.length; i++) {
        if (!identical(nextSorted[i], _sortedEntries[i])) {
          orderChanged = true;
          break;
        }
      }
    }
    if (orderChanged) {
      setState(() {
        _applySortedEntries(nextSorted, _pathCounts);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = BotanicalPalette.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final double scaleFactor = textScaler.scale(1.0).clamp(1.0, 2.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isWide = constraints.maxWidth >= 600;
        final double gutterWidth = isWide ? 104.0 : 72.0;
        final double rightPadding = isWide ? 24.0 : 16.0;
        final double contentLeftPad = isWide ? 10.0 : 6.0;
        final double topPadding = isWide ? 10.0 : 6.0;
        final double bottomPadding = 96.0;
        final double baseRowExtent = isWide ? 84.0 : 76.0;
        final double rowExtent = math.max(
          baseRowExtent,
          44.0 + 34.0 * scaleFactor,
        );

        final int itemCount = _sortedEntries.length;
        final bool isEmpty = itemCount == 0;
        final pathCounts = _pathCounts;
        final uniquePathIndices = _uniquePathIndices;

        return Stack(
          fit: StackFit.expand,
          children: [
            // Single continuous vine painted across the entire viewport and
            // translated seamlessly with the scrollable content.
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: gutterWidth,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: ClipRect(
                    child: CustomPaint(
                      isComplex: true,
                      painter: _ContinuousListVinePainter(
                        scrollController: _scrollController,
                        palette: palette,
                        itemCount: itemCount,
                        topPadding: topPadding,
                        rowExtent: rowExtent,
                        gutterWidth: gutterWidth,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            if (isEmpty && widget.emptyState != null)
              Positioned(
                left: gutterWidth,
                top: 0,
                right: 0,
                bottom: 0,
                child: widget.emptyState!,
              )
            else
              ListView.builder(
                controller: _scrollController,
                padding: EdgeInsets.only(
                  top: topPadding,
                  bottom: bottomPadding,
                ),
                itemExtent: rowExtent,
                itemCount: itemCount,
                findChildIndexCallback: uniquePathIndices.isEmpty
                    ? null
                    : (Key key) => uniquePathIndices[key],
                itemBuilder: (context, index) {
                  final entry = _sortedEntries[index];
                  final path = entry['path'];
                  final bool uniquePath =
                      path is String &&
                      path.isNotEmpty &&
                      pathCounts[path] == 1;
                  final String keyForEntry = SectionNotesList.entryKey(entry);
                  return _SectionNoteRow(
                    key: uniquePath
                        ? ValueKey('section-note-path-$path')
                        : ValueKey(
                            'section-note-${entry['path'] ?? ''}-${entry['name'] ?? ''}-$index',
                          ),
                    entry: entry,
                    gutterWidth: gutterWidth,
                    contentLeftPad: contentLeftPad,
                    rightPadding: rightPadding,
                    isWide: isWide,
                    showDivider: index < itemCount - 1,
                    palette: palette,
                    fallbackIcon: widget.fallbackIcon,
                    metadataLoader: widget.metadataLoader,
                    metadataActiveListenable: widget.metadataActiveListenable,
                    onMetadataLoaded: _handleMetadataLoaded,
                    isOpening:
                        widget.openingEntryKey != null &&
                        widget.openingEntryKey == keyForEntry,
                    onTap: () => widget.onTapEntry(entry),
                    onLongPress: widget.onLongPressEntry == null
                        ? null
                        : () => widget.onLongPressEntry!(entry),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

class _SectionNoteRow extends StatefulWidget {
  const _SectionNoteRow({
    super.key,
    required this.entry,
    required this.gutterWidth,
    required this.contentLeftPad,
    required this.rightPadding,
    required this.isWide,
    required this.showDivider,
    required this.palette,
    required this.fallbackIcon,
    required this.onTap,
    this.onLongPress,
    this.metadataLoader,
    this.metadataActiveListenable,
    this.onMetadataLoaded,
    this.isOpening = false,
  });

  final Map<String, dynamic> entry;
  final double gutterWidth;
  final double contentLeftPad;
  final double rightPadding;
  final bool isWide;
  final bool showDivider;
  final BotanicalPalette palette;
  final IconData fallbackIcon;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final LibraryMetadataLoader? metadataLoader;
  final ValueListenable<bool>? metadataActiveListenable;
  final void Function(
    String path,
    Object? sourceModifiedAt,
    Map<String, dynamic> metadata,
  )? onMetadataLoaded;
  final bool isOpening;

  @override
  State<_SectionNoteRow> createState() => _SectionNoteRowState();
}

class _SectionNoteRowState extends State<_SectionNoteRow> {
  late Map<String, dynamic> _data;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.metadataActiveListenable?.addListener(_onMetadataActiveChanged);
    _sync();
  }

  @override
  void dispose() {
    widget.metadataActiveListenable?.removeListener(_onMetadataActiveChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(_SectionNoteRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.metadataActiveListenable != widget.metadataActiveListenable) {
      oldWidget.metadataActiveListenable?.removeListener(
        _onMetadataActiveChanged,
      );
      widget.metadataActiveListenable?.addListener(_onMetadataActiveChanged);
    }
    if (const [
      'path',
      'name',
      'tag',
      'preview',
      'modifiedAt',
      'time',
    ].any((key) => oldWidget.entry[key] != widget.entry[key])) {
      _sync();
    }
  }

  bool _needsMetadata() {
    final path = _data['path'];
    if (path is! String || path.isEmpty) return false;
    return _data['modifiedAt'] == null || !hasDocumentPreview(_data['preview']);
  }

  void _onMetadataActiveChanged() {
    if (mounted &&
        (widget.metadataActiveListenable?.value ?? true) &&
        _needsMetadata()) {
      _sync();
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _sync() {
    _data = Map.of(widget.entry);
    final generation = ++_generation;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          generation != _generation ||
          !(widget.metadataActiveListenable?.value ?? true)) {
        return;
      }
      final path = _data['path'];
      if (path is! String || path.isEmpty) return;
      if (_data['modifiedAt'] != null && hasDocumentPreview(_data['preview'])) {
        return;
      }
      final loader = widget.metadataLoader ?? LibraryMetadata.load;
      try {
        final metadata = await loader(
          Map.of(_data),
          () =>
              mounted &&
              generation == _generation &&
              (widget.metadataActiveListenable?.value ?? true),
        );
        if (mounted && generation == _generation && metadata != null) {
          final sourceModifiedAt = widget.entry['modifiedAt'];
          setState(() => _data.addAll(metadata));
          widget.onMetadataLoaded?.call(path, sourceModifiedAt, metadata);
        }
      } catch (_) {
        /* Missing files must not prevent the section list from displaying. */
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final String title = _data['name'] as String? ?? 'Senza titolo';
    final String tag = _data['tag'] as String? ?? 'Appunti';
    final String? shortDate = formatSectionNoteShortDate(_data);
    final String subtitle = shortDate == null ? tag : '$shortDate · $tag';
    final double thumbWidth = widget.isWide ? 56.0 : 48.0;
    final double thumbHeight = widget.isWide ? 48.0 : 42.0;

    return Padding(
      padding: EdgeInsets.only(
        left: widget.gutterWidth + widget.contentLeftPad,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          borderRadius: BorderRadius.circular(10),
          splashColor: palette.accent.withValues(alpha: 0.08),
          highlightColor: palette.accent.withValues(alpha: 0.05),
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: widget.rightPadding),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'Inter',
                                fontSize: widget.isWide ? 16.5 : 15.0,
                                fontWeight: FontWeight.w500,
                                letterSpacing: -0.15,
                                color: palette.ink,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'Inter',
                                fontSize: widget.isWide ? 13.5 : 12.0,
                                fontWeight: FontWeight.w400,
                                color: palette.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      _NoteThumbnailFrame(
                        width: thumbWidth,
                        height: thumbHeight,
                        encodedPreview: _data['preview'] is String
                            ? _data['preview'] as String
                            : null,
                        fallbackIcon: widget.fallbackIcon,
                        palette: palette,
                        isOpening: widget.isOpening,
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.showDivider)
                Container(
                  height: 1,
                  margin: EdgeInsets.only(right: widget.rightPadding),
                  color: palette.divider,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteThumbnailFrame extends StatelessWidget {
  const _NoteThumbnailFrame({
    required this.width,
    required this.height,
    required this.encodedPreview,
    required this.fallbackIcon,
    required this.palette,
    this.isOpening = false,
  });

  final double width;
  final double height;
  final String? encodedPreview;
  final IconData fallbackIcon;
  final BotanicalPalette palette;
  final bool isOpening;

  @override
  Widget build(BuildContext context) {
    final preview = DocumentPreviewImage(
      encoded: encodedPreview,
      fallbackIcon: fallbackIcon,
      fit: BoxFit.cover,
      fallback: CustomPaint(
        size: Size(width, height),
        painter: _SheetIconPainter(palette: palette),
      ),
    );
    return RepaintBoundary(
      child: SizedBox(
        width: width,
        height: height,
        child: isOpening
            ? Stack(
                fit: StackFit.expand,
                children: [
                  preview,
                  DecoratedBox(
                    key: const ValueKey('section-note-opening-indicator'),
                    decoration: BoxDecoration(
                      color: palette.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.65),
                        width: 1.5,
                      ),
                    ),
                  ),
                ],
              )
            : preview,
      ),
    );
  }
}

/// Delicate folded-corner lined sheet icon matching the botanical reference.
class _SheetIconPainter extends CustomPainter {
  const _SheetIconPainter({required this.palette});

  final BotanicalPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width * 0.72;
    final double h = size.height * 0.90;
    final double left = (size.width - w) * 0.5;
    final double top = (size.height - h) * 0.5;
    final double right = left + w;
    final double bottom = top + h;
    final double fold = w * 0.28;
    const double r = 2.6;

    final Path sheet = Path()
      ..moveTo(left + r, top)
      ..lineTo(right - fold, top)
      ..lineTo(right, top + fold)
      ..lineTo(right, bottom - r)
      ..quadraticBezierTo(right, bottom, right - r, bottom)
      ..lineTo(left + r, bottom)
      ..quadraticBezierTo(left, bottom, left, bottom - r)
      ..lineTo(left, top + r)
      ..quadraticBezierTo(left, top, left + r, top)
      ..close();

    canvas.drawPath(
      sheet,
      Paint()
        ..style = PaintingStyle.fill
        ..color = palette.thumbnailPaper,
    );

    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeJoin = StrokeJoin.round
      ..color = palette.thumbnailBorder;
    canvas.drawPath(sheet, stroke);

    // Folded corner flap.
    final Path flap = Path()
      ..moveTo(right - fold, top)
      ..lineTo(right - fold, top + fold)
      ..lineTo(right, top + fold);
    canvas.drawPath(flap, stroke);

    // Subtle ruled lines inside the sheet.
    final Paint linePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.95
      ..strokeCap = StrokeCap.round
      ..color = palette.thumbnailLine.withValues(alpha: 0.72);
    final double lineLeft = left + w * 0.19;
    final double lineRight = right - w * 0.19;
    for (int i = 0; i < 5; i++) {
      final double y = top + h * (0.31 + i * 0.125);
      final double endX = i == 4
          ? lineLeft + (lineRight - lineLeft) * 0.62
          : lineRight;
      canvas.drawLine(Offset(lineLeft, y), Offset(endX, y), linePaint);
    }
  }

  @override
  bool shouldRepaint(_SheetIconPainter oldDelegate) =>
      oldDelegate.palette.brightness != palette.brightness;
}

/// Paints a single continuous sinuous green vine stem anchored in document
/// coordinates and translated smoothly by the list's [scrollController].
class _ContinuousListVinePainter extends CustomPainter {
  _ContinuousListVinePainter({
    required this.scrollController,
    required this.palette,
    required this.itemCount,
    required this.topPadding,
    required this.rowExtent,
    required this.gutterWidth,
  }) : super(repaint: scrollController);

  final ScrollController scrollController;
  final BotanicalPalette palette;
  final int itemCount;
  final double topPadding;
  final double rowExtent;
  final double gutterWidth;

  _TendrilRibbonCache? _topTendrilCache;
  _TendrilRibbonCache? _bottomTendrilCache;

  double _scrollOffset() {
    if (!scrollController.hasClients) return 0.0;
    try {
      return scrollController.offset;
    } catch (_) {
      return 0.0;
    }
  }

  /// Continuous organic S-wave centerline X in gutter coordinates.
  double _stemCenterX(double docY) {
    final bool isWide = gutterWidth >= 90.0;
    final double baseX = gutterWidth * (isWide ? 0.34 : 0.36);
    final double amp1 = isWide ? 11.0 : 7.5;
    final double amp2 = isWide ? 3.2 : 2.2;
    // Period spans ~2.2 rows for gentle, rhythmic curves like the reference.
    final double period = math.max(150.0, rowExtent * 2.15);
    final double phase = (docY / period) * math.pi * 2.0;
    return baseX +
        amp1 * math.sin(phase - 0.55) +
        amp2 * math.sin(phase * 1.9 + 0.8);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double scrollY = _scrollOffset();
    final double viewH = size.height;
    final double docTop = math.max(-40.0, scrollY - 80.0);
    final double docBottom = scrollY + viewH + 80.0;
    final double contentBottomDocY = itemCount == 0
        ? math.max(viewH, 320.0)
        : math.max(scrollY + viewH, topPadding + itemCount * rowExtent + 36.0);
    final double stemEndDocY = math.min(docBottom, contentBottomDocY + 24.0);

    canvas.save();
    canvas.translate(0.0, -scrollY);

    // 1. Delicate curling tendril near the very top of the vine.
    if (docTop < 88.0) {
      _paintTopTendril(canvas);
    }

    // 2. Graceful curling bottom tendril below the last note row.
    final double tailY = itemCount == 0
        ? viewH * 0.78
        : topPadding + itemCount * rowExtent + 6.0;
    if (tailY >= docTop - 80.0 && tailY <= docBottom + 80.0) {
      _paintBottomTendril(canvas, tailY);
    }

    // 3. Petioles & botanical leaves aligned to every visible row center.
    if (itemCount > 0) {
      final int firstIndex = math.max(
        0,
        ((docTop - topPadding) / rowExtent).floor() - 1,
      );
      final int lastIndex = math.min(
        itemCount - 1,
        ((docBottom - topPadding) / rowExtent).ceil() + 1,
      );
      for (int i = firstIndex; i <= lastIndex; i++) {
        final double rowCenterY = topPadding + (i + 0.5) * rowExtent;
        _paintRowBranchAndLeaf(canvas, i, rowCenterY);
      }
    }

    // 4. Single continuous sinuous central stem tapering gently top-to-bottom.
    _paintContinuousStem(
      canvas,
      startDocY: math.min(-8.0, docTop),
      endDocY: math.max(stemEndDocY, docTop + 20.0),
      totalHeight: contentBottomDocY,
    );

    canvas.restore();
  }

  void _paintContinuousStem(
    Canvas canvas, {
    required double startDocY,
    required double endDocY,
    required double totalHeight,
  }) {
    final double step = 6.0;
    final List<Offset> centers = <Offset>[];
    for (double y = startDocY; y <= endDocY; y += step) {
      centers.add(Offset(_stemCenterX(y), y));
    }
    if (centers.isEmpty || centers.last.dy < endDocY) {
      centers.add(Offset(_stemCenterX(endDocY), endDocY));
    }
    if (centers.length < 2) return;

    final bool isWide = gutterWidth >= 90.0;
    final double minHalf = isWide ? 2.1 : 1.75;
    final double maxHalf = isWide ? 4.3 : 3.5;

    final List<Offset> leftEdge = <Offset>[];
    final List<Offset> rightEdge = <Offset>[];
    final List<Offset> highlightPts = <Offset>[];

    double minX = double.infinity;
    double maxX = double.negativeInfinity;

    for (int i = 0; i < centers.length; i++) {
      final Offset p = centers[i];
      final double progress = (p.dy / math.max(1.0, totalHeight)).clamp(
        0.0,
        1.0,
      );
      final double halfWidth = minHalf + (maxHalf - minHalf) * progress;
      final Offset prev = centers[math.max(0, i - 1)];
      final Offset next = centers[math.min(centers.length - 1, i + 1)];
      final Offset tangent = _normalize(next - prev);
      final Offset normal = Offset(-tangent.dy, tangent.dx);

      final Offset l = p + normal * halfWidth;
      final Offset r = p - normal * halfWidth;
      leftEdge.add(l);
      rightEdge.add(r);
      highlightPts.add(p + normal * (halfWidth * 0.30));

      if (l.dx < minX) minX = l.dx;
      if (r.dx < minX) minX = r.dx;
      if (l.dx > maxX) maxX = l.dx;
      if (r.dx > maxX) maxX = r.dx;
    }

    final Path stemPath = Path()..moveTo(leftEdge.first.dx, leftEdge.first.dy);
    for (int i = 1; i < leftEdge.length; i++) {
      stemPath.lineTo(leftEdge[i].dx, leftEdge[i].dy);
    }
    for (int i = rightEdge.length - 1; i >= 0; i--) {
      stemPath.lineTo(rightEdge[i].dx, rightEdge[i].dy);
    }
    stemPath.close();

    final Rect bounds = Rect.fromLTRB(minX, startDocY, maxX, endDocY);
    canvas.drawPath(
      stemPath,
      Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[
            palette.stemHighlight,
            palette.stemMid,
            palette.stemDark,
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(bounds),
    );

    final Path hlPath = Path()
      ..moveTo(highlightPts.first.dx, highlightPts.first.dy);
    for (int i = 1; i < highlightPts.length; i++) {
      hlPath.lineTo(highlightPts[i].dx, highlightPts[i].dy);
    }
    canvas.save();
    canvas.clipPath(stemPath);
    canvas.drawPath(
      hlPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.4
        ..color = palette.stemSheen,
    );
    canvas.restore();

    canvas.drawPath(
      stemPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65
        ..strokeJoin = StrokeJoin.round
        ..color = palette.stemDark.withValues(alpha: 0.42),
    );
  }

  void _paintTopTendril(Canvas canvas) {
    final bool isWide = gutterWidth >= 90.0;
    final double anchorY = isWide ? 46.0 : 38.0;
    final double anchorX = _stemCenterX(anchorY);
    final double s = isWide ? 1.0 : 0.78;
    final double baseWidth = isWide ? 1.65 : 1.35;
    final _TendrilRibbonCache? cached = _topTendrilCache;
    final _TendrilRibbonCache entry;
    if (cached != null &&
        cached.matches(
          anchorX: anchorX,
          anchorY: anchorY,
          baseWidth: baseWidth,
          isWide: isWide,
        )) {
      entry = cached;
    } else {
      final Path curl = Path()
        ..moveTo(anchorX, anchorY)
        ..cubicTo(
          anchorX - 8.0 * s,
          anchorY - 12.0 * s,
          anchorX - 24.0 * s,
          anchorY - 18.0 * s,
          anchorX - 25.0 * s,
          anchorY - 4.0 * s,
        )
        ..cubicTo(
          anchorX - 26.0 * s,
          anchorY + 6.0 * s,
          anchorX - 15.0 * s,
          anchorY + 8.0 * s,
          anchorX - 14.0 * s,
          anchorY - 1.0 * s,
        )
        ..cubicTo(
          anchorX - 13.0 * s,
          anchorY - 7.0 * s,
          anchorX - 21.0 * s,
          anchorY - 8.0 * s,
          anchorX - 24.0 * s,
          anchorY - 13.0 * s,
        );
      final _TendrilRibbonResult? ribbon = _buildTendrilRibbon(
        centerline: curl,
        anchor: Offset(anchorX, anchorY),
        baseWidth: baseWidth,
        endWidth: 0.55,
      );
      if (ribbon == null) return;
      entry = _TendrilRibbonCache(
        anchorX: anchorX,
        anchorY: anchorY,
        baseWidth: baseWidth,
        isWide: isWide,
        ribbon: ribbon,
      );
      _topTendrilCache = entry;
    }
    _drawTendrilRibbon(canvas, entry.ribbon, Offset(anchorX, anchorY));
  }

  void _paintBottomTendril(Canvas canvas, double anchorY) {
    final bool isWide = gutterWidth >= 90.0;
    final double anchorX = _stemCenterX(anchorY);
    final double s = isWide ? 1.0 : 0.74;
    final double baseWidth = isWide ? 1.85 : 1.5;
    final _TendrilRibbonCache? cached = _bottomTendrilCache;
    final _TendrilRibbonCache entry;
    if (cached != null &&
        cached.matches(
          anchorX: anchorX,
          anchorY: anchorY,
          baseWidth: baseWidth,
          isWide: isWide,
        )) {
      entry = cached;
    } else {
      final Path curl = Path()
        ..moveTo(anchorX, anchorY)
        ..cubicTo(
          anchorX + 10.0 * s,
          anchorY - 14.0 * s,
          anchorX + 34.0 * s,
          anchorY - 18.0 * s,
          anchorX + 38.0 * s,
          anchorY + 2.0 * s,
        )
        ..cubicTo(
          anchorX + 41.0 * s,
          anchorY + 14.0 * s,
          anchorX + 26.0 * s,
          anchorY + 22.0 * s,
          anchorX + 18.0 * s,
          anchorY + 13.0 * s,
        )
        ..cubicTo(
          anchorX + 12.0 * s,
          anchorY + 6.0 * s,
          anchorX + 18.0 * s,
          anchorY - 4.0 * s,
          anchorX + 26.0 * s,
          anchorY - 2.0 * s,
        );
      final _TendrilRibbonResult? ribbon = _buildTendrilRibbon(
        centerline: curl,
        anchor: Offset(anchorX, anchorY),
        baseWidth: baseWidth,
        endWidth: 0.55,
      );
      if (ribbon == null) return;
      entry = _TendrilRibbonCache(
        anchorX: anchorX,
        anchorY: anchorY,
        baseWidth: baseWidth,
        isWide: isWide,
        ribbon: ribbon,
      );
      _bottomTendrilCache = entry;
    }
    _drawTendrilRibbon(canvas, entry.ribbon, Offset(anchorX, anchorY));
  }

  void _drawTendrilRibbon(
    Canvas canvas,
    _TendrilRibbonResult result,
    Offset anchor,
  ) {
    // Single filled non-zero ribbon with a smooth gradient avoids overlapping
    // translucent round-cap seams (dots) even on tight curls or crossings.
    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader =
          RadialGradient(
            center: Alignment.center,
            radius: 0.5,
            colors: <Color>[
              palette.tendrilStart,
              Color.lerp(palette.tendrilStart, palette.tendrilEnd, 0.42)!,
              palette.tendrilEnd,
            ],
            stops: const <double>[0.0, 0.58, 1.0],
          ).createShader(
            Rect.fromCircle(
              center: anchor,
              radius: math.max(12.0, result.maxDistance * 1.08),
            ),
          );
    canvas.drawPath(result.path, fillPaint);
  }

  void _paintRowBranchAndLeaf(Canvas canvas, int index, double rowCenterY) {
    final bool isWide = gutterWidth >= 90.0;
    final double leafSize = isWide ? 36.0 : 28.0;

    // Slight organic per-row variation while keeping alignment centered.
    final double jitter = ((index * 17) % 7 - 3) * 0.45;
    final double stemY = rowCenterY + (isWide ? 16.0 : 13.0) + jitter;
    final double stemX = _stemCenterX(stemY);

    final double leafCenterX = gutterWidth * (isWide ? 0.67 : 0.68);
    final double leafCenterY = rowCenterY - 1.5 + jitter * 0.4;
    final Offset attach = Offset(
      leafCenterX - leafSize * 0.34,
      leafCenterY + leafSize * 0.24,
    );

    // 1. Curved petiole (rametto) rising cleanly from stem into leaf sinus.
    final Offset p0 = Offset(stemX, stemY);
    final Offset cp1 = Offset(
      stemX + (attach.dx - stemX) * 0.16,
      stemY - (stemY - attach.dy) * 0.58,
    );
    final Offset cp2 = Offset(
      stemX + (attach.dx - stemX) * 0.62,
      attach.dy + 6.0,
    );
    final Path twig = _buildTaperedRibbon(
      p0: p0,
      p1: cp1,
      p2: cp2,
      p3: attach + const Offset(2.0, -1.0),
      startWidth: isWide ? 2.5 : 2.1,
      endWidth: isWide ? 1.4 : 1.15,
    );
    canvas.drawPath(
      twig,
      Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: <Color>[palette.stemDark, palette.stemMid, palette.stemLight],
        ).createShader(Rect.fromPoints(p0, attach).inflate(6.0)),
    );

    // 2. Botanical lobed vine leaf.
    final BotanicalLeafPalette leafPalette = palette.leafVariant(index);
    final double angle = -0.30 + ((index * 23) % 9 - 4) * 0.032;

    canvas.save();
    canvas.translate(leafCenterX, leafCenterY);
    canvas.rotate(angle);

    final Path leaf = _buildSmallVineLeaf(leafSize);
    final Rect bounds = Rect.fromCenter(
      center: Offset.zero,
      width: leafSize,
      height: leafSize,
    );

    canvas.drawPath(
      leaf,
      Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: const Alignment(-0.7, -0.8),
          end: const Alignment(0.7, 0.8),
          colors: <Color>[leafPalette.light, leafPalette.mid, leafPalette.dark],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(bounds),
    );

    // Subtle veins radiating from the basal sinus inside the clipped leaf.
    canvas.save();
    canvas.clipPath(leaf);
    final Paint veinPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = isWide ? 0.9 : 0.75
      ..color = palette.leafVein.withValues(alpha: 0.62);
    final double s = leafSize * 0.5;
    final Offset root = Offset(-s * 0.66, s * 0.44);
    canvas.drawLine(root, Offset(s * 0.72, -s * 0.48), veinPaint);
    canvas.drawLine(
      Offset(-s * 0.14, s * 0.08),
      Offset(s * 0.06, -s * 0.72),
      veinPaint..strokeWidth = isWide ? 0.68 : 0.55,
    );
    canvas.drawLine(
      Offset(-s * 0.06, s * 0.04),
      Offset(s * 0.70, s * 0.16),
      veinPaint,
    );
    canvas.drawLine(
      Offset(-s * 0.34, s * 0.22),
      Offset(-s * 0.42, -s * 0.40),
      veinPaint,
    );
    canvas.restore();

    canvas.drawPath(
      leaf,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..strokeJoin = StrokeJoin.round
        ..color = leafPalette.edge,
    );

    canvas.restore();
  }

  /// Small 5-lobed organic vine leaf silhouette centered at the origin,
  /// oriented pointing toward upper-right.
  Path _buildSmallVineLeaf(double size) {
    final double r = size * 0.5;
    double x(double v) => v * r;
    double y(double v) => v * r;
    return Path()
      // Basal sinus notch on lower-left.
      ..moveTo(x(-0.72), y(0.46))
      // Upper-left basal lobe.
      ..cubicTo(x(-0.88), y(0.18), x(-0.92), y(-0.14), x(-0.62), y(-0.24))
      ..cubicTo(x(-0.72), y(-0.50), x(-0.46), y(-0.64), x(-0.26), y(-0.52))
      // Upper shoulder lobe rising to main leaf apex.
      ..cubicTo(x(-0.14), y(-0.92), x(0.18), y(-0.98), x(0.32), y(-0.60))
      ..cubicTo(x(0.58), y(-0.68), x(0.84), y(-0.56), x(0.98), y(-0.46))
      // Tip dropping to right lateral lobe.
      ..cubicTo(x(0.84), y(-0.20), x(0.88), y(0.06), x(0.68), y(0.18))
      ..cubicTo(x(0.80), y(0.38), x(0.56), y(0.56), x(0.32), y(0.44))
      // Broad lower belly returning into basal sinus.
      ..cubicTo(x(0.18), y(0.76), x(-0.18), y(0.84), x(-0.36), y(0.62))
      ..cubicTo(x(-0.52), y(0.66), x(-0.64), y(0.58), x(-0.72), y(0.46))
      ..close();
  }

  @override
  bool shouldRepaint(_ContinuousListVinePainter oldDelegate) {
    return oldDelegate.palette.brightness != palette.brightness ||
        oldDelegate.itemCount != itemCount ||
        oldDelegate.topPadding != topPadding ||
        oldDelegate.rowExtent != rowExtent ||
        oldDelegate.gutterWidth != gutterWidth ||
        oldDelegate.scrollController != scrollController;
  }
}

Offset _cubicPoint(Offset p0, Offset p1, Offset p2, Offset p3, double t) {
  final double mt = 1.0 - t;
  final double mt2 = mt * mt;
  final double t2 = t * t;
  return Offset(
    mt2 * mt * p0.dx +
        3.0 * mt2 * t * p1.dx +
        3.0 * mt * t2 * p2.dx +
        t2 * t * p3.dx,
    mt2 * mt * p0.dy +
        3.0 * mt2 * t * p1.dy +
        3.0 * mt * t2 * p2.dy +
        t2 * t * p3.dy,
  );
}

Offset _normalize(Offset v) {
  final double len = math.sqrt(v.dx * v.dx + v.dy * v.dy);
  if (len < 1e-6) return const Offset(0.0, -1.0);
  return Offset(v.dx / len, v.dy / len);
}

Path _buildTaperedRibbon({
  required Offset p0,
  required Offset p1,
  required Offset p2,
  required Offset p3,
  required double startWidth,
  required double endWidth,
  int samples = 14,
}) {
  final List<Offset> pts = <Offset>[
    for (int i = 0; i <= samples; i++) _cubicPoint(p0, p1, p2, p3, i / samples),
  ];
  final List<Offset> left = <Offset>[];
  final List<Offset> right = <Offset>[];
  for (int i = 0; i < pts.length; i++) {
    final double t = i / samples;
    final Offset prev = pts[math.max(0, i - 1)];
    final Offset next = pts[math.min(pts.length - 1, i + 1)];
    final Offset tangent = _normalize(next - prev);
    final Offset normal = Offset(-tangent.dy, tangent.dx);
    final double half = 0.5 * (startWidth + (endWidth - startWidth) * t);
    left.add(pts[i] + normal * half);
    right.add(pts[i] - normal * half);
  }
  final Path path = Path()..moveTo(left.first.dx, left.first.dy);
  for (int i = 1; i < left.length; i++) {
    path.lineTo(left[i].dx, left[i].dy);
  }
  for (int i = right.length - 1; i >= 0; i--) {
    path.lineTo(right[i].dx, right[i].dy);
  }
  path.close();
  return path;
}

class _TendrilRibbonResult {
  const _TendrilRibbonResult({
    required this.path,
    required this.maxDistance,
  });

  final Path path;
  final double maxDistance;
}

class _TendrilRibbonCache {
  const _TendrilRibbonCache({
    required this.anchorX,
    required this.anchorY,
    required this.baseWidth,
    required this.isWide,
    required this.ribbon,
  });

  final double anchorX;
  final double anchorY;
  final double baseWidth;
  final bool isWide;
  final _TendrilRibbonResult ribbon;

  bool matches({
    required double anchorX,
    required double anchorY,
    required double baseWidth,
    required bool isWide,
  }) {
    return this.anchorX == anchorX &&
        this.anchorY == anchorY &&
        this.baseWidth == baseWidth &&
        this.isWide == isWide;
  }
}

/// Builds a single closed non-zero filled ribbon along [centerline] with
/// continuous tapering width, curvature-safe inner offsets, a slightly
/// recessed base seated behind the stem, and a rounded tip cap.
_TendrilRibbonResult? _buildTendrilRibbon({
  required Path centerline,
  required Offset anchor,
  required double baseWidth,
  double endWidth = 0.55,
}) {
  final Path ribbon = Path()..fillType = PathFillType.nonZero;
  double maxDistance = 0.0;
  bool hasAny = false;

  for (final PathMetric metric in centerline.computeMetrics()) {
    final double length = metric.length;
    if (length <= 1.0) continue;

    final int steps = math.max(56, math.min(180, (length / 1.15).ceil()));
    final List<Offset> points = <Offset>[];
    final List<Offset> tangents = <Offset>[];
    final List<double> ts = <double>[];

    for (int i = 0; i <= steps; i++) {
      final double t = i / steps;
      final Tangent? tangent = metric.getTangentForOffset(length * t);
      if (tangent == null) continue;
      final Offset pos = tangent.position;
      points.add(pos);
      tangents.add(_normalize(tangent.vector));
      ts.add(t);
      final double dist = (pos - anchor).distance;
      if (dist > maxDistance) maxDistance = dist;
    }

    final int n = points.length;
    if (n < 2) continue;

    final List<Offset> left = <Offset>[];
    final List<Offset> right = <Offset>[];
    double lastHalfWidth = endWidth * 0.5;

    for (int i = 0; i < n; i++) {
      final double t = ts[i];
      final double rawWidth =
          endWidth + (baseWidth - endWidth) * math.pow(1.0 - t, 0.85);
      double halfWidth = rawWidth * 0.5;

      // Clamp inner offset radius to avoid folding spikes on tight curls.
      final int prevIdx = math.max(0, i - 1);
      final int nextIdx = math.min(n - 1, i + 1);
      final double ds = (points[nextIdx] - points[prevIdx]).distance;
      if (ds > 1e-4) {
        final double curvature =
            (tangents[nextIdx] - tangents[prevIdx]).distance / ds;
        if (curvature > 1e-4) {
          final double maxSafeHalf = 0.78 / curvature;
          if (halfWidth > maxSafeHalf) {
            halfWidth = maxSafeHalf;
          }
        }
      }

      lastHalfWidth = halfWidth;
      final Offset tg = tangents[i];
      final Offset normal = Offset(-tg.dy, tg.dx);
      final Offset center = i == 0 ? points[0] - tg * 2.0 : points[i];
      left.add(center + normal * halfWidth);
      right.add(center - normal * halfWidth);
    }

    final Path sub = Path()..moveTo(left.first.dx, left.first.dy);
    for (int i = 1; i < left.length; i++) {
      sub.lineTo(left[i].dx, left[i].dy);
    }

    // Smooth semicircular rounded cap matching the tip half-width.
    final Offset tipCenter = points.last;
    final Offset tipTangent = tangents.last;
    final Offset tipNormal = Offset(-tipTangent.dy, tipTangent.dx);
    const int capSteps = 6;
    for (int c = 1; c < capSteps; c++) {
      final double angle = math.pi * (c / capSteps);
      final Offset dir =
          tipNormal * math.cos(angle) + tipTangent * math.sin(angle);
      sub.lineTo(
        tipCenter.dx + dir.dx * lastHalfWidth,
        tipCenter.dy + dir.dy * lastHalfWidth,
      );
    }

    for (int i = right.length - 1; i >= 0; i--) {
      sub.lineTo(right[i].dx, right[i].dy);
    }
    sub.close();
    ribbon.addPath(sub, Offset.zero);
    hasAny = true;
  }

  if (!hasAny) return null;
  return _TendrilRibbonResult(path: ribbon, maxDistance: maxDistance);
}
