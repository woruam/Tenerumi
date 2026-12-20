import 'dart:convert';

import 'critical_data.dart';
import 'note_tags.dart';

/// Persistent catalog of archived sections, stored separately from active tags
/// and document files so archiving never deletes or modifies notes.
abstract final class ArchivedSections {
  static const String storageKey = 'archived_sections';

  /// Normalizes a section name for case-insensitive matching.
  static String normalizeKey(String name) =>
      NoteTags.normalize(name).toLowerCase();

  /// Returns `true` when [name] matches any entry in [archived]
  /// (whitespace-normalized, case-insensitive).
  static bool contains(Iterable<String> archived, String name) {
    final key = normalizeKey(name);
    if (key.isEmpty) return false;
    return archived.any((item) => normalizeKey(item) == key);
  }

  /// Returns the canonical stored name if [name] is present in [archived].
  static String? findMatch(Iterable<String> archived, String name) {
    final key = normalizeKey(name);
    if (key.isEmpty) return null;
    for (final item in archived) {
      if (normalizeKey(item) == key) return item;
    }
    return null;
  }

  static List<String> _sanitize(Object? raw) {
    if (raw is! List) return <String>[];
    final result = <String>[];
    final seen = <String>{};
    for (final value in raw) {
      if (value is! String) continue;
      final normalized = NoteTags.normalize(value);
      final key = normalized.toLowerCase();
      if (normalized.isEmpty || key == 'tutti') continue;
      if (seen.add(key)) {
        result.add(normalized);
      }
    }
    return result;
  }

  /// Loads all archived section names, deduplicated case-insensitively.
  /// Quarantines malformed data instead of crashing or discarding it.
  static Future<List<String>> load() async {
    final raw = await CriticalData.read(storageKey);
    if (raw == null) return <String>[];
    if (raw is! List || raw.any((e) => e is! String)) {
      await CriticalData.quarantine(storageKey, jsonEncode(raw));
      final valid = _sanitize(raw);
      await CriticalData.write(storageKey, valid);
      return valid;
    }
    return _sanitize(raw);
  }

  /// Loads the archived section keys in normalized lowercase form.
  static Future<Set<String>> loadKeys() async =>
      (await load()).map(normalizeKey).toSet();

  /// Returns whether [name] is currently archived (case-insensitive).
  static Future<bool> isArchived(String name) async =>
      contains(await load(), name);

  /// Persists [name] as archived without touching any notes or tags.
  /// Returns the canonical stored section name.
  static Future<String> archive(String name) async {
    final normalized = NoteTags.normalize(name);
    final key = normalized.toLowerCase();
    if (normalized.isEmpty || normalized.length > 40 || key == 'tutti') {
      throw const FormatException(
        'Inserisci una sezione da 1 a 40 caratteri (“Tutti” è riservato).',
      );
    }
    return CriticalData.transaction((state) async {
      final current = _sanitize(state[storageKey]);
      final existing = findMatch(current, normalized);
      if (existing != null) {
        state[storageKey] = current;
        return existing;
      }
      current.add(normalized);
      state[storageKey] = current;
      return normalized;
    });
  }

  /// Removes [name] from the archive (case-insensitive).
  /// Returns `true` if an entry was removed.
  static Future<bool> restore(String name) async {
    final key = normalizeKey(name);
    if (key.isEmpty) return false;
    return CriticalData.transaction((state) async {
      final current = _sanitize(state[storageKey]);
      final before = current.length;
      current.removeWhere((item) => normalizeKey(item) == key);
      final removed = current.length != before;
      if (removed) {
        state[storageKey] = current;
      }
      return removed;
    });
  }
}
