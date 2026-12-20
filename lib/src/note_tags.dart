import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'globals.dart';
import 'recent_documents.dart';
import 'critical_data.dart';

/// Small, local tag catalog. Existing library tags are included on migration.
abstract final class NoteTags {
  static const defaults = ['Appunti', 'Scuola', 'Lavoro'];

  /// CriticalData key storing normalized lowercase names of deleted sections
  /// so they are not resurrected from [defaults] or [RecentDocuments].
  static const String deletedKey = 'deleted_note_tags';

  static final _whitespace = RegExp(r'\s+');
  static String normalize(String value) =>
      value.trim().replaceAll(_whitespace, ' ');

  static ({List<String> tags, bool corrupted}) _sanitizeCatalog(Object? raw) {
    if (raw == null) return (tags: <String>[], corrupted: false);
    if (raw is! List) return (tags: <String>[], corrupted: true);
    final corrupted = raw.any((e) => e is! String);
    return (tags: raw.whereType<String>().toList(), corrupted: corrupted);
  }

  static ({List<String> keys, bool corrupted}) _sanitizeDeleted(Object? raw) {
    if (raw == null) return (keys: <String>[], corrupted: false);
    if (raw is! List) return (keys: <String>[], corrupted: true);
    final corrupted = raw.any((e) => e is! String);
    final keys = <String>[];
    final seen = <String>{};
    for (final value in raw.whereType<String>()) {
      final key = normalize(value).toLowerCase();
      if (key.isNotEmpty && key != 'tutti' && seen.add(key)) {
        keys.add(key);
      }
    }
    return (keys: keys, corrupted: corrupted);
  }

  /// Resolves a note's stored tag against currently active [availableTags].
  ///
  /// Returns the matching canonical tag (case-insensitive) when present.
  /// Otherwise falls back to `'Appunti'` if `'Appunti'` is still active,
  /// or `null` when `'Appunti'` has been deleted (notes remain untouched in
  /// "Tutti gli appunti").
  static String? resolveOrphanTag(
    String? rawTag,
    Iterable<String> availableTags,
  ) {
    final normalized = normalize(rawTag ?? 'Appunti').toLowerCase();
    String? fallback;
    for (final tag in availableTags) {
      final lower = tag.toLowerCase();
      if (lower == normalized) return tag;
      if (lower == 'appunti') fallback = tag;
    }
    return fallback;
  }

  static Future<List<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final rawCatalog =
        await CriticalData.read(PreferencesKeys.kNoteTags) ??
        prefs.get(PreferencesKeys.kNoteTags);
    final catalogResult = _sanitizeCatalog(rawCatalog);
    if (catalogResult.corrupted) {
      await CriticalData.quarantine(
        PreferencesKeys.kNoteTags,
        jsonEncode(rawCatalog),
      );
      await CriticalData.write(PreferencesKeys.kNoteTags, catalogResult.tags);
    }

    final rawDeleted =
        await CriticalData.read(deletedKey) ?? prefs.get(deletedKey);
    final deletedResult = _sanitizeDeleted(rawDeleted);
    if (deletedResult.corrupted) {
      await CriticalData.quarantine(deletedKey, jsonEncode(rawDeleted));
      await CriticalData.write(deletedKey, deletedResult.keys);
    }
    final deletedSet = deletedResult.keys.toSet();

    final tags = <String>[];
    final seen = <String>{};
    for (final value in [
      ...defaults,
      ...catalogResult.tags,
      ...(await RecentDocuments.list())
          .map((entry) => entry['tag'])
          .whereType<String>(),
    ]) {
      final tag = normalize(value);
      final lower = tag.toLowerCase();
      if (tag.isNotEmpty &&
          lower != 'tutti' &&
          !deletedSet.contains(lower) &&
          seen.add(lower)) {
        tags.add(tag);
      }
    }
    return tags;
  }

  static Future<String> create(String value) async {
    final tag = normalize(value);
    final lower = tag.toLowerCase();
    if (tag.isEmpty || tag.length > 40 || lower == 'tutti') {
      throw const FormatException(
        'Inserisci un nome da 1 a 40 caratteri diverso da “Tutti”.',
      );
    }
    final tags = await load();
    final existing = tags
        .where((item) => item.toLowerCase() == lower)
        .firstOrNull;
    if (existing != null) return existing;

    final defaultMatch = defaults
        .where((item) => item.toLowerCase() == lower)
        .firstOrNull;
    final created = defaultMatch ?? tag;
    final prefs = await SharedPreferences.getInstance();

    await CriticalData.transaction((state) async {
      final rawCatalog =
          state[PreferencesKeys.kNoteTags] ??
          prefs.get(PreferencesKeys.kNoteTags);
      final catalogResult = _sanitizeCatalog(rawCatalog);
      if (catalogResult.corrupted) {
        await CriticalData.quarantine(
          PreferencesKeys.kNoteTags,
          jsonEncode(rawCatalog),
        );
      }

      final rawDeleted = state[deletedKey] ?? prefs.get(deletedKey);
      final deletedResult = _sanitizeDeleted(rawDeleted);
      if (deletedResult.corrupted) {
        await CriticalData.quarantine(deletedKey, jsonEncode(rawDeleted));
      }

      final updatedDeleted = deletedResult.keys
          .where((item) => item != lower)
          .toList();
      final deletedSet = updatedDeleted.toSet();

      final current = <String>[];
      final seen = <String>{};
      for (final item in catalogResult.tags) {
        final norm = normalize(item);
        final itemLower = norm.toLowerCase();
        if (norm.isNotEmpty &&
            itemLower != 'tutti' &&
            !deletedSet.contains(itemLower) &&
            seen.add(itemLower)) {
          current.add(norm);
        }
      }

      for (final candidate in [...tags, if (defaultMatch == null) created]) {
        final norm = normalize(candidate);
        final itemLower = norm.toLowerCase();
        if (norm.isNotEmpty &&
            itemLower != 'tutti' &&
            !defaults.any((d) => d.toLowerCase() == itemLower) &&
            !deletedSet.contains(itemLower) &&
            seen.add(itemLower)) {
          current.add(norm);
        }
      }

      state[PreferencesKeys.kNoteTags] = current;
      state[deletedKey] = updatedDeleted;
    });
    return created;
  }

  /// Deletes ONLY the section [name] from the catalog and records a tombstone
  /// so it does not resurrect from [defaults] or [RecentDocuments].
  ///
  /// Existing notes, `.xopp` files, autosaves, recoveries and `recentFiles`
  /// entries are never modified or deleted; they remain visible in
  /// "Tutti gli appunti". Calling [create] with the same name later removes
  /// the tombstone and recreates the section cleanly.
  static Future<void> deleteSection(String name) async {
    final tag = normalize(name);
    final lower = tag.toLowerCase();
    if (tag.isEmpty || lower == 'tutti') {
      throw const FormatException(
        'Inserisci un nome di sezione valido diverso da “Tutti”.',
      );
    }
    final prefs = await SharedPreferences.getInstance();
    await CriticalData.transaction((state) async {
      final rawCatalog =
          state[PreferencesKeys.kNoteTags] ??
          prefs.get(PreferencesKeys.kNoteTags);
      final catalogResult = _sanitizeCatalog(rawCatalog);
      if (catalogResult.corrupted) {
        await CriticalData.quarantine(
          PreferencesKeys.kNoteTags,
          jsonEncode(rawCatalog),
        );
      }

      final rawDeleted = state[deletedKey] ?? prefs.get(deletedKey);
      final deletedResult = _sanitizeDeleted(rawDeleted);
      if (deletedResult.corrupted) {
        await CriticalData.quarantine(deletedKey, jsonEncode(rawDeleted));
      }

      final updatedCatalog = catalogResult.tags
          .where((item) => normalize(item).toLowerCase() != lower)
          .toList();
      final updatedDeleted = <String>[
        ...deletedResult.keys,
        if (!deletedResult.keys.contains(lower)) lower,
      ];

      state[PreferencesKeys.kNoteTags] = updatedCatalog;
      state[deletedKey] = updatedDeleted;
    });
  }
}
