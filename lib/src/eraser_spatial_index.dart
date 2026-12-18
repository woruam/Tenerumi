import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/src/XppLayer.dart';

/// Simple memory-bounded spatial grid built lazily for an active pixel-eraser
/// gesture over a dense layer.
class EraserSpatialIndex {
  EraserSpatialIndex._(
    this._bounds,
    this._cells,
    this._oversized,
    this._totalEntries, {
    required this.pageIndex,
    required this.contents,
    required this.revision,
  }) : length = contents.length,
       _seenStamp = Int32List(contents.length);

  /// Layers smaller than this threshold stay on the direct linear path.
  static const int minIndexedItems = 64;
  static const double cellSize = 64.0;
  static const int maxCellsPerItem = 64;
  static const int maxQueryCells = 256;
  static const int maxCells = 4096;
  static const int maxTotalEntries = 16384;

  // Keeps cell indices inside [-15_625_000, 15_625_000] so packed keys stay
  // below 2^50 (exact on both Dart VM 64-bit ints and web 53-bit numbers).
  static const double _maxSafeCoord = 1e9;
  static const int _cellOffset = 16777216; // 1 << 24
  static const int _cellStride = 33554432; // 1 << 25
  static const int _maxStamp = 0x3fffffff;

  final int pageIndex;
  final List<XppContent?> contents;
  final int length;
  int revision;

  final List<Rect?> _bounds;
  final Map<int, List<int>> _cells;
  final List<int> _oversized;
  final Int32List _seenStamp;
  final int _totalEntries;
  int _queryStamp = 0;

  int _lastRawCandidates = 0;
  bool _lastUsedFallback = false;

  @visibleForTesting
  int get cellCount => _cells.length;

  @visibleForTesting
  int get totalEntries => _totalEntries;

  @visibleForTesting
  int get oversizedCount => _oversized.length;

  @visibleForTesting
  int get debugLastRawCandidates => _lastRawCandidates;

  @visibleForTesting
  bool get debugLastUsedFallback => _lastUsedFallback;

  bool matches({
    required int pageIndex,
    required List<XppContent?> contents,
    required int revision,
  }) =>
      this.pageIndex == pageIndex &&
      identical(this.contents, contents) &&
      length == contents.length &&
      this.revision == revision;

  Rect? boundsAt(int index) => _bounds[index];

  static EraserSpatialIndex build({
    required int pageIndex,
    required List<XppContent?> contents,
    required int revision,
  }) {
    final bounds = List<Rect?>.filled(contents.length, null);
    final cells = <int, List<int>>{};
    final oversized = <int>[];
    var totalEntries = 0;

    for (var i = 0; i < contents.length; i++) {
      final item = contents[i];
      if (item is! XppStroke) continue;
      final points = item.points;
      if (points == null || points.isEmpty) continue;
      final rect = item.bounds();
      if (rect == null) continue;
      bounds[i] = rect;
      if (!_isFiniteRect(rect)) {
        oversized.add(i);
        continue;
      }
      if (rect.isEmpty) continue;
      if (!_isWithinSafeRange(rect)) {
        oversized.add(i);
        continue;
      }

      final minX = (rect.left / cellSize).floor();
      final maxX = (rect.right / cellSize).floor();
      final minY = (rect.top / cellSize).floor();
      final maxY = (rect.bottom / cellSize).floor();
      final spanX = maxX - minX + 1;
      final spanY = maxY - minY + 1;
      if (spanX > maxCellsPerItem || spanY > maxCellsPerItem) {
        oversized.add(i);
        continue;
      }
      final cellCount = spanX * spanY;
      if (cellCount > maxCellsPerItem ||
          totalEntries + cellCount > maxTotalEntries) {
        oversized.add(i);
        continue;
      }

      var newCells = 0;
      for (var cx = minX; cx <= maxX; cx++) {
        for (var cy = minY; cy <= maxY; cy++) {
          if (!cells.containsKey(_cellKey(cx, cy))) newCells++;
        }
      }
      if (cells.length + newCells > maxCells) {
        oversized.add(i);
        continue;
      }

      for (var cx = minX; cx <= maxX; cx++) {
        for (var cy = minY; cy <= maxY; cy++) {
          cells.putIfAbsent(_cellKey(cx, cy), () => <int>[]).add(i);
        }
      }
      totalEntries += cellCount;
    }

    return EraserSpatialIndex._(
      bounds,
      cells,
      oversized,
      totalEntries,
      pageIndex: pageIndex,
      contents: contents,
      revision: revision,
    );
  }

  /// Returns unique candidate stroke indices in descending order, or `null`
  /// when the caller should fall back to a full linear scan.
  List<int>? queryCandidates(Rect query) {
    if (!_isIndexableRect(query)) {
      _lastUsedFallback = true;
      _lastRawCandidates = length;
      return null;
    }
    final minX = (query.left / cellSize).floor();
    final maxX = (query.right / cellSize).floor();
    final minY = (query.top / cellSize).floor();
    final maxY = (query.bottom / cellSize).floor();
    final spanX = maxX - minX + 1;
    final spanY = maxY - minY + 1;
    if (spanX > maxQueryCells ||
        spanY > maxQueryCells ||
        spanX * spanY > maxQueryCells) {
      _lastUsedFallback = true;
      _lastRawCandidates = length;
      return null;
    }

    var stamp = ++_queryStamp;
    if (stamp >= _maxStamp) {
      _seenStamp.fillRange(0, _seenStamp.length, 0);
      stamp = 1;
      _queryStamp = 1;
    }

    final result = <int>[];
    var checked = 0;
    for (var cx = minX; cx <= maxX; cx++) {
      for (var cy = minY; cy <= maxY; cy++) {
        final bucket = _cells[_cellKey(cx, cy)];
        if (bucket == null) continue;
        for (final index in bucket) {
          if (_seenStamp[index] == stamp) continue;
          _seenStamp[index] = stamp;
          checked++;
          final rect = _bounds[index];
          if (rect != null && rect.overlaps(query)) {
            result.add(index);
          }
        }
      }
    }
    for (final index in _oversized) {
      if (_seenStamp[index] == stamp) continue;
      _seenStamp[index] = stamp;
      checked++;
      final rect = _bounds[index];
      if (rect != null && rect.overlaps(query)) {
        result.add(index);
      }
    }

    if (result.length > 1) {
      result.sort((a, b) => b.compareTo(a));
    }
    _lastUsedFallback = false;
    _lastRawCandidates = checked;
    return result;
  }

  static bool _isFiniteRect(Rect rect) =>
      rect.left.isFinite &&
      rect.top.isFinite &&
      rect.right.isFinite &&
      rect.bottom.isFinite;

  static bool _isWithinSafeRange(Rect rect) =>
      rect.left.abs() <= _maxSafeCoord &&
      rect.top.abs() <= _maxSafeCoord &&
      rect.right.abs() <= _maxSafeCoord &&
      rect.bottom.abs() <= _maxSafeCoord;

  static bool _isIndexableRect(Rect rect) =>
      _isFiniteRect(rect) && !rect.isEmpty && _isWithinSafeRange(rect);

  static int _cellKey(int cx, int cy) =>
      (cx + _cellOffset) * _cellStride + (cy + _cellOffset);
}
