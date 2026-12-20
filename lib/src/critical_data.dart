import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'document_limits.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'compat/critical_backend_stub.dart'
    if (dart.library.io) 'compat/critical_backend_io.dart'
    if (dart.library.js_interop) 'compat/critical_backend_web.dart'
    as backend;

/// A single commit contains library, tags, workspace and recovery pointers.
/// Preferences are only a migration input; immutable generations are retained.
abstract final class CriticalData {
  @visibleForTesting
  static bool inMemoryForTests = false;
  static final _memoryStates = <String, Map<String, dynamic>>{};
  static final _memoryBlobs = <String, Map<String, Uint8List>>{};
  static final _memoryRecoveries = <String, List<Map<String, dynamic>>>{};
  static Future<String> _namespace() async =>
      (await getApplicationDocumentsDirectory()).path;
  static Future<Map<String, dynamic>> _readState() async => inMemoryForTests
      ? Map<String, dynamic>.from(
          jsonDecode(jsonEncode(_memoryStates[await _namespace()] ?? {}))
              as Map,
        )
      : _readBackend();
  static Future<Map<String, dynamic>> _readBackend() async {
    final state = await backend.readState();
    for (final warning in backend.warnings) {
      if (!warnings.contains(warning)) warnings.add(warning);
    }
    backend.warnings.clear();
    return state;
  }

  static Future<void> _writeState(Map<String, dynamic> state) async {
    if (inMemoryForTests) {
      _memoryStates[await _namespace()] = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(state)) as Map,
      );
    } else {
      await backend.writeState(state);
    }
  }

  static Future<void>? _queue;
  static Future<void>? _blobsQueue;
  @visibleForTesting
  static void resetTestQueue() {
    _queue = null;
    _blobsQueue = null;
    _lastCollection = null;
    _collecting = false;
    _pendingGc = null;
    _queueGeneration++;
    backend.clearCaches();
  }

  /// Keep a complete graph leased from first fragment through metadata commit.
  static Future<T> blobTransaction<T>(Future<T> Function() fn) {
    final result = (_blobsQueue ?? Future.value()).then((_) => fn());
    final completed = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _blobsQueue = completed;
    unawaited(
      completed.then((_) {
        if (identical(_blobsQueue, completed)) _blobsQueue = null;
      }),
    );
    return result;
  }

  static Future<bool> hasBlob(String hash) async {
    if (inMemoryForTests)
      return _memoryBlobs[await _namespace()]?.containsKey(hash) == true;
    return backend.hasBlob(hash);
  }

  static Future<T> withBlobSession<T>(
    Future<T> Function(CriticalBlobSession session) fn,
  ) {
    if (inMemoryForTests) return fn(CriticalBlobSession._(true, null));
    return backend.withBlobSession(
      (session) => fn(CriticalBlobSession._(false, session)),
    );
  }

  static DateTime? _lastCollection;
  static bool _collecting = false;
  static int _queueGeneration = 0;
  static Future<void>? _pendingGc;
  static final _references = <String, List<String>>{};

  @visibleForTesting
  static bool get debugIsCollecting => _collecting;

  @visibleForTesting
  static Future<void>? get pendingGarbageCollection => _pendingGc;

  /// Schedules background garbage collection without blocking saves or autosaves.
  /// Persists the last GC timestamp in the backend so repeated short sessions
  /// still collect eligible orphans once the interval has elapsed.
  static void scheduleGarbageCollection() {
    if (inMemoryForTests || _collecting || _pendingGc != null) return;
    final now = DateTime.now();
    if (_lastCollection != null &&
        now.difference(_lastCollection!) < const Duration(seconds: 30)) {
      return;
    }
    final generation = _queueGeneration;
    late final Future<void> job;
    job = () async {
      try {
        if (generation != _queueGeneration || inMemoryForTests || _collecting) {
          return;
        }
        if (_lastCollection == null) {
          final persisted = await backend.readGcTimestamp();
          if (generation != _queueGeneration ||
              inMemoryForTests ||
              _collecting) {
            return;
          }
          _lastCollection = persisted;
        }
        final currentNow = DateTime.now();
        if (_lastCollection != null &&
            currentNow.difference(_lastCollection!) <
                const Duration(seconds: 30)) {
          return;
        }
        await collectGarbage();
      } finally {
        if (generation == _queueGeneration && identical(_pendingGc, job)) {
          _pendingGc = null;
        }
      }
    }();
    _pendingGc = job;
    unawaited(job);
  }

  static Future<void> collectGarbage({bool force = false}) {
    final generation = _queueGeneration;
    return blobTransaction(() async {
      if (generation != _queueGeneration || inMemoryForTests) return;
      final now = DateTime.now();
      if (!force &&
          _lastCollection != null &&
          now.difference(_lastCollection!) < const Duration(seconds: 30)) {
        return;
      }
      _collecting = true;
      try {
        await _queue;
        if (generation != _queueGeneration || inMemoryForTests) return;
        final roots = await backend.retainedStates();
          final sidecars = await backend.stagedRecoveries();
          final current = await _readState();
          final dismissed = current['dismissedRecoveries'] is List
              ? current['dismissedRecoveries'] as List
              : <Object>[];
          final tokens = <String>{};
          void references(Object? v) {
            if (v is Map) {
              if (v['token'] is String) tokens.add(v['token'] as String);
              for (final value in v.values) {
                references(value);
              }
            }
            if (v is List) {
              for (final value in v) {
                references(value);
              }
            }
          }

          for (final state in roots) {
            references(state);
          }
          sidecars.sort(
            (a, b) => ((b['generation'] as int?) ?? 0).compareTo(
              (a['generation'] as int?) ?? 0,
            ),
          );
          final counts = <String, int>{};
          final retained = <Map<String, dynamic>>[];
          for (final entry in sidecars) {
            final key = entry['key'] as String?;
            final count = counts[key] ?? 0;
            if (tokens.contains(entry['token']) ||
                (!dismissed.contains(entry['token']) && count < 2)) {
              retained.add(entry);
              counts[key ?? 'legacy'] = count + 1;
            }
          }
          final live = <String>{};
          final pending = <String>[];
          final hashPattern = RegExp(r'^[a-f0-9]{64}$');
          void hashes(Object? v) {
            if (v is String) {
              final h = v.startsWith('blob:') ? v.substring(5) : v;
              if (hashPattern.hasMatch(h)) pending.add(h);
            }
            if (v is Map) {
              for (final value in v.values) {
                hashes(value);
              }
            }
            if (v is List) {
              for (final value in v) {
                hashes(value);
              }
            }
          }

          for (final root in [...roots, ...retained]) {
            hashes(root);
          }
          while (pending.isNotEmpty) {
            final hash = pending.removeLast();
            if (live.contains(hash) || !await hasBlob(hash)) continue;
            live.add(hash);
            final cached = _references[hash];
            if (cached != null) {
              pending.addAll(cached);
              continue;
            }

            final bytes = await getBlob(
              hash,
            ); // A corrupt graph aborts collection.
            final discovered = <String>[];
            if (bytes.isNotEmpty && bytes.length <= 32 * 1024 * 1024) {
              if (bytes.first == 123) {
                void collectJsonRefs(Object? v) {
                  if (v is String) {
                    final h = v.startsWith('blob:') ? v.substring(5) : v;
                    if (hashPattern.hasMatch(h)) discovered.add(h);
                  } else if (v is Map) {
                    for (final value in v.values) {
                      collectJsonRefs(value);
                    }
                  } else if (v is List) {
                    for (final value in v) {
                      collectJsonRefs(value);
                    }
                  }
                }

                collectJsonRefs(jsonDecode(utf8.decode(bytes)));
              } else if (bytes.first == 60) {
                final text = utf8.decode(bytes);
                for (final m in _xmlBlobRefPattern.allMatches(text)) {
                  discovered.add(m[1]!);
                }
              }
            }
            _references[hash] = discovered;
            pending.addAll(discovered);
          }
          _references.removeWhere((key, _) => !live.contains(key));
          await backend.compact(live, retained);
          final stillPresent = {
            ...tokens,
            ...(await backend.stagedRecoveries()).map((e) => e['token']),
          };
          if (dismissed.any((token) => !stillPresent.contains(token))) {
            await transaction((state) async {
              state['dismissedRecoveries'] =
                  ((state['dismissedRecoveries'] as List?) ?? [])
                      .where(stillPresent.contains)
                      .toList();
            });
          }
          if (generation == _queueGeneration) {
            _lastCollection = now;
            await backend.writeGcTimestamp(now);
          }
        } catch (error) {
          if (generation == _queueGeneration) {
            _lastCollection = now;
            final warning = 'Pulizia recuperi rinviata: $error';
            if (!warnings.contains(warning)) warnings.add(warning);
          }
        } finally {
          if (generation == _queueGeneration) _collecting = false;
        }
      });
  }
  static final List<String> warnings = [];
  static Future<T> transaction<T>(Future<T> Function(Map<String, dynamic>) fn) {
    final result = (_queue ?? Future.value()).then((_) async {
      final state = await _readState();
      final answer = await fn(state);
      await _writeState(state);
      return answer;
    });
    final completed = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _queue = completed;
    unawaited(
      completed.then((_) {
        if (identical(_queue, completed)) _queue = null;
      }),
    );
    return result;
  }

  static Future<Map<String, dynamic>> readSnapshot() async {
    await _queue;
    return _readState();
  }

  static Future<Object?> read(String key) async {
    await _queue;
    return (await _readState())[key];
  }

  static Future<void> write(String key, Object? value) =>
      transaction((state) async {
        state[key] = value;
      });

  static Future<List<String>> stringListFromState(
    Map<String, dynamic> state,
    String key, {
    bool persistRepair = true,
  }) async {
    final value = state[key];
    if (value == null) return [];
    if (value is List && value.every((e) => e is String)) {
      return value.cast<String>();
    }
    await quarantine(key, jsonEncode(value));
    final valid = value is List
        ? value.whereType<String>().toList()
        : <String>[];
    if (persistRepair) {
      await write(key, valid);
    } else {
      state[key] = valid;
    }
    return valid;
  }

  static Future<List<String>> stringList(String key) async {
    return stringListFromState(await readSnapshot(), key);
  }

  static Future<List<Map<String, dynamic>>> recordsFromState(
    Map<String, dynamic> state,
    String key,
    bool Function(Map<String, dynamic>) valid, {
    bool persistRepair = true,
  }) async {
    final initial = state[key];
    var value = initial;

    if (value == null) {
      final raw = (await SharedPreferences.getInstance()).get(key);
      if (raw != null) {
        try {
          if (raw is! String)
            throw const FormatException('Indice non testuale');
          if (raw.length > 16 * 1024 * 1024)
            throw const FormatException('Indice troppo grande');
          validateDocumentJsonText(raw);
          value = jsonDecode(raw);
        } catch (_) {
          await quarantine(key, raw is String ? raw : jsonEncode(raw));
          value = <Object>[];
        }
      } else {
        value = <Object>[];
      }
    }
    final result = <Map<String, dynamic>>[];
    var altered = false;
    if (value is List) {
      for (final record in value) {
        try {
          final entry = Map<String, dynamic>.from(record as Map);
          if (!valid(entry)) throw const FormatException('Record invalido');
          result.add(entry);
        } catch (_) {
          altered = true;
          await quarantine(key, jsonEncode(record));
        }
      }
    } else {
      altered = true;
      await quarantine(key, jsonEncode(value));
    }
    // Migration is a durable commit. The legacy original remains untouched.
    if (initial == null || altered) {
      if (persistRepair) {
        await write(key, result);
      } else {
        state[key] = result;
      }
    }
    return result;
  }

  static Future<List<Map<String, dynamic>>> records(
    String key,
    bool Function(Map<String, dynamic>) valid,
  ) async {
    return recordsFromState(await readSnapshot(), key, valid);
  }

  static Future<void> quarantine(String key, String raw) async {
    final warning =
        'Metadati danneggiati ($key): originale conservato nel recupero.';
    if (!warnings.contains(warning)) warnings.add(warning);
    if (!inMemoryForTests) await backend.quarantine(raw);
  }

  static final _blobHashPattern = RegExp(r'^[a-f0-9]{64}$');
  static final _xmlBlobRefPattern = RegExp(r'osipp-blob="([a-f0-9]{64})"');

  static void _recordReferences(String key, Uint8List bytes) {
    final refs = <String>[];
    if (bytes.isNotEmpty && bytes.length <= 32 * 1024 * 1024) {
      if (bytes.first == 123) {
        try {
          void scan(Object? v) {
            if (v is String && _blobHashPattern.hasMatch(v)) refs.add(v);
            if (v is Map) {
              for (final child in v.values) {
                scan(child);
              }
            }
            if (v is List) {
              for (final child in v) {
                scan(child);
              }
            }
          }

          scan(jsonDecode(utf8.decode(bytes)));
        } catch (_) {}
      } else if (bytes.first == 60) {
        for (final match in _xmlBlobRefPattern.allMatches(utf8.decode(bytes))) {
          refs.add(match[1]!);
        }
      }
    }
    _references[key] = refs;
  }

  static Future<String> putBlob(Uint8List bytes) async {
    if (!inMemoryForTests) {
      final key = await backend.putBlob(bytes);
      _recordReferences(key, bytes);
      return key;
    }
    final key = sha256.convert(bytes).toString();
    (_memoryBlobs[await _namespace()] ??= {})[key] = bytes;
    return key;
  }

  static Future<Uint8List> getBlob(String key) async => inMemoryForTests
      ? _memoryBlobs[await _namespace()]![key]!
      : backend.getBlob(key);
  static final _memoryLibrary = <String, Map<String, Map<String, dynamic>>>{};
  static Future<void> stageLibrary(Map<String, dynamic> entry) async {
    if (inMemoryForTests) {
      (_memoryLibrary[await _namespace()] ??= {})[entry['path'] as String] =
          Map.of(entry);
    } else {
      await backend.stageLibrary(entry);
    }
  }

  static Future<List<Map<String, dynamic>>> libraryCandidates() async =>
      inMemoryForTests
      ? (_memoryLibrary[await _namespace()]?.values.toList() ?? [])
      : backend.libraryCandidates();
  static Future<void> forgetLibrary(String path) async {
    if (inMemoryForTests) {
      _memoryLibrary[await _namespace()]?.remove(path);
    } else {
      await backend.forgetLibrary(path);
    }
  }

  static Future<void> stageRecovery(Map<String, dynamic> entry) async {
    if (inMemoryForTests) {
      (_memoryRecoveries[await _namespace()] ??= []).add(Map.of(entry));
    } else {
      await backend.stageRecovery(entry);
    }
  }

  static Future<List<Map<String, dynamic>>> stagedRecoveries() async =>
      inMemoryForTests
      ? List.of(_memoryRecoveries[await _namespace()] ?? [])
      : backend.stagedRecoveries();
}

/// Write-scoped handle that reuses the resolved storage root for one commit.
class CriticalBlobSession {
  CriticalBlobSession._(this._inMemory, this._backend);
  final bool _inMemory;
  final backend.BlobSession? _backend;
  String? _namespaceCache;

  Future<String> _resolveNamespace() async =>
      _namespaceCache ??= await CriticalData._namespace();

  Future<Set<String>> hasBlobs(Iterable<String> hashes) async {
    final unique = hashes is Set<String> ? hashes : hashes.toSet();
    if (unique.isEmpty) return <String>{};
    if (_inMemory) {
      final blobs = CriticalData._memoryBlobs[await _resolveNamespace()];
      if (blobs == null) return <String>{};
      return {
        for (final hash in unique)
          if (blobs.containsKey(hash)) hash,
      };
    }
    return _backend!.hasBlobs(unique);
  }

  Future<String> putBlob(Uint8List bytes) async {
    if (!_inMemory) {
      final key = await _backend!.putBlob(bytes);
      CriticalData._recordReferences(key, bytes);
      return key;
    }
    final key = sha256.convert(bytes).toString();
    (CriticalData._memoryBlobs[await _resolveNamespace()] ??= {})[key] = bytes;
    return key;
  }
}
