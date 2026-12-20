import '../document_limits.dart';
import '../responsive_hash.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'internal_storage_io.dart' as storage;

class _CachedCommit {
  _CachedCommit({
    required this.rootPath,
    required this.filePath,
    required this.size,
    required this.modifiedMicros,
    required this.state,
  });
  final String rootPath;
  final String filePath;
  final int size;
  final int modifiedMicros;
  final Map<String, dynamic> state;
}

class _CachedRecovery {
  _CachedRecovery({
    required this.size,
    required this.modifiedMicros,
    required this.entry,
  });
  final int size;
  final int modifiedMicros;
  final Map<String, dynamic> entry;
}

const _maxCachedRecoveries = 32;
const _maxCachedRecoveryBytes = 2 * 1024 * 1024;

_CachedCommit? _cachedCommit;
final _cachedRecoveries = <String, _CachedRecovery>{};
int _cachedRecoveryBytes = 0;

int get debugCachedRecoveryCount => _cachedRecoveries.length;
int get debugCachedRecoveryBytes => _cachedRecoveryBytes;

void _removeCachedRecovery(String path) {
  final removed = _cachedRecoveries.remove(path);
  if (removed != null) {
    _cachedRecoveryBytes -= removed.size;
  }
}

void _cacheRecovery(String path, _CachedRecovery record) {
  _removeCachedRecovery(path);
  if (record.size < 0 || record.size > _maxCachedRecoveryBytes) return;
  while (_cachedRecoveries.isNotEmpty &&
      (_cachedRecoveries.length >= _maxCachedRecoveries ||
          _cachedRecoveryBytes + record.size > _maxCachedRecoveryBytes)) {
    final oldestKey = _cachedRecoveries.keys.first;
    _removeCachedRecovery(oldestKey);
  }
  _cachedRecoveries[path] = record;
  _cachedRecoveryBytes += record.size;
}

void clearCaches() {
  _cachedCommit = null;
  _cachedRecoveries.clear();
  _cachedRecoveryBytes = 0;
  _usage.clear();
}

Future<DateTime?> readGcTimestamp() async {
  try {
    final file = File('${(await _root()).path}/gc.stamp');
    if (!await file.exists()) return null;
    final millis = int.tryParse((await file.readAsString()).trim());
    if (millis == null || millis <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(millis);
  } catch (_) {
    return null;
  }
}

Future<void> writeGcTimestamp(DateTime timestamp) async {
  final path = '${(await _root()).path}/gc.stamp';
  await storage.writeFile(
    path,
    Uint8List.fromList(utf8.encode('${timestamp.millisecondsSinceEpoch}')),
  );
}

dynamic _cloneJsonValue(dynamic value) {
  if (value is Map) {
    final copy = <String, dynamic>{};
    value.forEach((k, v) {
      copy[k as String] = _cloneJsonValue(v);
    });
    return copy;
  }
  if (value is List) {
    return List<dynamic>.generate(
      value.length,
      (i) => _cloneJsonValue(value[i]),
    );
  }
  return value;
}

Map<String, dynamic> _cloneMap(Map<String, dynamic> value) =>
    _cloneJsonValue(value) as Map<String, dynamic>;

Future<Directory> _root() async {
  final root = Directory(await storage.resolve('state-v2'));
  await root.create(recursive: true);
  return root;
}

String _unique() =>
    '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
Map _decodeEnvelope(String text) {
  validateDocumentJsonText(text);
  return jsonDecode(text);
}

Future<Map<String, dynamic>> readState() async {
  final root = await _root();
  final files = await root
      .list()
      .where((e) => e is File && e.path.endsWith('.commit'))
      .cast<File>()
      .toList();
  files.sort((a, b) => b.path.compareTo(a.path));
  for (var i = 0; i < files.length; i++) {
    final file = files[i];
    final cached = _cachedCommit;
    final stat = i == 0 && cached != null ? await file.stat() : null;
    if (stat != null &&
        cached != null &&
        cached.rootPath == root.path &&
        cached.filePath == file.path &&
        cached.size == stat.size &&
        cached.modifiedMicros == stat.modified.microsecondsSinceEpoch) {
      return _cloneMap(cached.state);
    }
    try {
      final fileStat = stat ?? await file.stat();
      final envelope = _decodeEnvelope(
        utf8.decode(
          await storage.readFile(file.path, maxBytes: 24 * 1024 * 1024),
        ),
      );
      final payload = envelope['payload'] as String;
      if (envelope['schema'] != 2 ||
          sha256.convert(utf8.encode(payload)).toString() != envelope['sha256'])
        throw const FormatException('Commit incompleto');
      validateDocumentJsonText(payload);
      final state = Map<String, dynamic>.from(jsonDecode(payload) as Map);
      _cachedCommit = _CachedCommit(
        rootPath: root.path,
        filePath: file.path,
        size: fileStat.size,
        modifiedMicros: fileStat.modified.microsecondsSinceEpoch,
        state: _cloneMap(state),
      );
      return state;
    } catch (_) {
      if (_cachedCommit?.filePath == file.path) _cachedCommit = null;
      // Keep evidence and fall back to the preceding complete generation.
      await file.rename('${file.path}.quarantine');
      warnings.add(
        'Archivio danneggiato: generazione precedente recuperata, originale conservato.',
      );
    }
  }
  _cachedCommit = null;
  return {};
}

Future<void> writeState(Map<String, dynamic> state) async {
  final root = await _root();
  final payload = jsonEncode(state);
  final payloadBytes = utf8.encode(payload);
  final encoded = utf8.encode(
    jsonEncode({
      'schema': 2,
      'sha256': sha256.convert(payloadBytes).toString(),
      'payload': payload,
    }),
  );
  if (encoded.length > 24 * 1024 * 1024)
    throw StateError('Limite dei metadati raggiunto');
  final existing = await root
      .list()
      .where((e) => e is File && e.path.endsWith('.commit'))
      .cast<File>()
      .toList();
  var generation = 0;
  for (final e in existing) {
    final number = int.tryParse(e.uri.pathSegments.last.split('-').first) ?? 0;
    if (number > generation) generation = number;
  }
  final path =
      '${root.path}/${(generation + 1).toString().padLeft(20, '0')}-${Random.secure().nextInt(1 << 32)}.commit';
  final bytes = Uint8List.fromList(encoded);
  await storage.writeFile(path, bytes);
  final writtenStat = await File(path).stat();
  _cachedCommit = _CachedCommit(
    rootPath: root.path,
    filePath: path,
    size: writtenStat.size,
    modifiedMicros: writtenStat.modified.microsecondsSinceEpoch,
    state: _cloneMap(state),
  );
  // No file referenced by an earlier committed generation is deleted here.
  // Compact metadata only: retain the two prior complete commits as fallback.
  existing.sort((a, b) => b.path.compareTo(a.path));
  for (final file in existing.skip(2)) {
    try {
      await file.delete();
    } catch (_) {}
  }
}

Future<void> quarantine(String raw) async {
  final root = await _root();
  await storage.writeFile(
    '${root.path}/${_unique()}.quarantine',
    Uint8List.fromList(utf8.encode(raw)),
  );
}

const _hasBlobConcurrency = 16;
final _usage = <String, int>{};

Future<String> _putBlobInRoot(Directory root, Uint8List bytes) async {
  final key = await responsiveHash(bytes);
  final file = File('${root.path}/$key.blob');
  if (!await file.exists()) {
    var used = _usage[root.path] ?? 0;
    if (!_usage.containsKey(root.path)) {
      await for (final entry in root.list()) {
        if (entry is File) used += await entry.length();
      }
    }
    if (used + bytes.length > 960 * 1024 * 1024)
      throw StateError(
        'Archivio dei recuperi pieno: esportare un backup prima di liberare spazio',
      );
    await storage.writeFile(file.path, bytes);
    _usage[root.path] = used + bytes.length;
  }
  return key;
}

Future<Set<String>> _hasBlobsInRoot(
  Directory root,
  Iterable<String> hashes,
) async {
  final unique = hashes is Set<String> ? hashes : hashes.toSet();
  final found = <String>{};
  if (unique.isEmpty) return found;
  final batch = <String>[];
  Future<void> flush() async {
    final results = await Future.wait([
      for (final hash in batch) File('${root.path}/$hash.blob').exists(),
    ]);
    for (var i = 0; i < batch.length; i++) {
      if (results[i]) found.add(batch[i]);
    }
    batch.clear();
  }

  for (final hash in unique) {
    batch.add(hash);
    if (batch.length == _hasBlobConcurrency) await flush();
  }
  if (batch.isNotEmpty) await flush();
  return found;
}

Future<String> putBlob(Uint8List bytes) async =>
    _putBlobInRoot(await _root(), bytes);

class BlobSession {
  BlobSession._();
  Future<Directory>? _rootFuture;
  Future<Directory> _resolveRoot() => _rootFuture ??= _root();
  Future<Set<String>> hasBlobs(Iterable<String> hashes) async {
    final unique = hashes is Set<String> ? hashes : hashes.toSet();
    if (unique.isEmpty) return <String>{};
    return _hasBlobsInRoot(await _resolveRoot(), unique);
  }

  Future<String> putBlob(Uint8List bytes) async =>
      _putBlobInRoot(await _resolveRoot(), bytes);
}

Future<T> withBlobSession<T>(Future<T> Function(BlobSession session) fn) =>
    fn(BlobSession._());

Future<Uint8List> getBlob(String key) async {
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key))
    throw const FormatException('Identificatore blob invalido');
  final bytes = await storage.readFile('${(await _root()).path}/$key.blob');
  if (await responsiveHash(bytes) != key)
    throw const FormatException('Recupero corrotto');
  return bytes;
}

Future<void> stageRecovery(Map<String, dynamic> entry) async {
  final root = await _root();
  final payload = jsonEncode(entry);
  final path = '${root.path}/${_unique()}.recovery';
  await storage.writeFile(
    path,
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'payload': payload,
          'sha256': sha256.convert(utf8.encode(payload)).toString(),
        }),
      ),
    ),
  );
  final stat = await File(path).stat();
  _cacheRecovery(
    path,
    _CachedRecovery(
      size: stat.size,
      modifiedMicros: stat.modified.microsecondsSinceEpoch,
      entry: _cloneMap(entry),
    ),
  );
}

Future<List<Map<String, dynamic>>> stagedRecoveries() async {
  final root = await _root();
  final entries = <Map<String, dynamic>>[];
  final seen = <String>{};
  await for (final file in root.list()) {
    if (file is! File || !file.path.endsWith('.recovery')) continue;
    seen.add(file.path);
    final stat = await file.stat();
    final cached = _cachedRecoveries[file.path];
    if (cached != null &&
        cached.size == stat.size &&
        cached.modifiedMicros == stat.modified.microsecondsSinceEpoch) {
      // Promote to most-recently-used.
      _cachedRecoveries.remove(file.path);
      _cachedRecoveries[file.path] = cached;
      entries.add(_cloneMap(cached.entry));
      continue;
    }
    try {
      final v = _decodeEnvelope(
        utf8.decode(await storage.readFile(file.path, maxBytes: 1024 * 1024)),
      );
      final raw = v['payload'] as String;
      if (sha256.convert(utf8.encode(raw)).toString() != v['sha256'])
        throw const FormatException('Manifesto corrotto');
      final entry = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      _cacheRecovery(
        file.path,
        _CachedRecovery(
          size: stat.size,
          modifiedMicros: stat.modified.microsecondsSinceEpoch,
          entry: _cloneMap(entry),
        ),
      );
      entries.add(entry);
    } catch (_) {
      _removeCachedRecovery(file.path);
      await file.rename('${file.path}.quarantine');
    }
  }
  final prefix = '${root.path}${Platform.pathSeparator}';
  final prefixSlash = '${root.path}/';
  final stale = _cachedRecoveries.keys
      .where(
        (path) =>
            !seen.contains(path) &&
            (path.startsWith(prefix) || path.startsWith(prefixSlash)),
      )
      .toList();
  for (final path in stale) {
    _removeCachedRecovery(path);
  }
  return entries;
}

final warnings = <String>[];
Future<bool> hasBlob(String hash) async =>
    File('${(await _root()).path}/$hash.blob').exists();
Future<List<Map<String, dynamic>>> retainedStates() async {
  final states = <Map<String, dynamic>>[];
  await for (final file in (await _root()).list()) {
    if (file is! File || !file.path.endsWith('.commit')) continue;
    final envelope = _decodeEnvelope(await file.readAsString());
    final payload = envelope['payload'] as String;
    if (sha256.convert(utf8.encode(payload)).toString() != envelope['sha256'])
      throw const FormatException('Commit corrotto');
    states.add(Map<String, dynamic>.from(jsonDecode(payload) as Map));
  }
  return states;
}

Future<void> compact(
  Set<String> live,
  List<Map<String, dynamic>> retained,
) async {
  _usage.clear();
  final tokens = retained.map((e) => e['token']).toSet();
  final cutoff = DateTime.now().subtract(const Duration(minutes: 1));
  await for (final file in (await _root()).list()) {
    if (file is! File) continue;
    // A grace interval protects fragments written outside an autosave lease.
    if (!(await file.lastModified()).isBefore(cutoff)) continue;
    final name = file.uri.pathSegments.last;
    if (RegExp(r'^[a-f0-9]{64}\.blob$').hasMatch(name) &&
        !live.contains(name.substring(0, 64))) {
      await file.delete();
    } else if (name.endsWith('.recovery')) {
      final envelope = _decodeEnvelope(await file.readAsString());
      final entry = jsonDecode(envelope['payload'] as String) as Map;
      if (!tokens.contains(entry['token'])) {
        _removeCachedRecovery(file.path);
        await file.delete();
      }
    }
  }
}

Future<void> stageLibrary(Map<String, dynamic> entry) async {
  final key = sha256.convert(utf8.encode(entry['path'] as String)).toString();
  final payload = jsonEncode(entry);
  await storage.writeFile(
    '${(await _root()).path}/$key.library',
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'payload': payload,
          'sha256': sha256.convert(utf8.encode(payload)).toString(),
        }),
      ),
    ),
  );
}

Future<List<Map<String, dynamic>>> libraryCandidates() async {
  final rows = <Map<String, dynamic>>[];
  await for (final file in (await _root()).list()) {
    if (file is! File || !file.path.endsWith('.library')) continue;
    try {
      final envelope = _decodeEnvelope(
        utf8.decode(await storage.readFile(file.path, maxBytes: 1024 * 1024)),
      );
      final payload = envelope['payload'] as String;
      if (sha256.convert(utf8.encode(payload)).toString() != envelope['sha256'])
        throw const FormatException('Indice appunto corrotto');
      rows.add(Map<String, dynamic>.from(jsonDecode(payload) as Map));
    } catch (_) {
      await file.rename('${file.path}.quarantine');
    }
  }
  return rows;
}

Future<void> forgetLibrary(String path) async {
  final key = sha256.convert(utf8.encode(path)).toString();
  final file = File('${(await _root()).path}/$key.library');
  if (await file.exists()) await file.delete();
}
