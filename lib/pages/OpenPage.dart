import 'dart:async';

import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/src/app_brand.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';
import 'package:xournalpp/widgets/settings_section.dart';
import 'package:xournalpp/widgets/stylus_menu_settings.dart';
import 'package:xournalpp/src/workspace_session.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/src/recent_documents.dart';
import 'package:xournalpp/widgets/archived_sections_page.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';
import 'package:xournalpp/widgets/note_tag_picker.dart';
import 'package:xournalpp/widgets/app_info_dialog.dart';
import 'package:xournalpp/widgets/note_backup_dialog.dart';
import 'package:xournalpp/src/app_appearance.dart';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:xournalpp/src/stylus_profile.dart';
import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/controllers/note_audio_controller.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/globals.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/XppPageSize.dart';
import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:xournalpp/plugins/plugin_controller.dart';
import 'package:xournalpp/src/app_features.dart';
import 'package:xournalpp/plugins/plugin_manager_page.dart';
import 'package:xournalpp/src/autosave_store.dart';
import 'package:xournalpp/src/compat/audio_platform_stub.dart'
    if (dart.library.io) 'package:xournalpp/src/compat/audio_platform_io.dart';
import 'package:xournalpp/widgets/botanical_note_opening_overlay.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/progressive_document_page.dart';
import 'package:xournalpp/widgets/recovery_copies_dialog.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';
import 'package:xournalpp/widgets/section_vine.dart';

class OpenPage extends StatefulWidget {
  final bool restoreWorkspace;
  final bool followSystemBrightness;
  const OpenPage({
    super.key,
    this.restoreWorkspace = true,
    this.followSystemBrightness = false,
  });
  @override
  _OpenPageState createState() => _OpenPageState();
}

class _OpenPageState extends State<OpenPage> {
  List<dynamic> recentFiles = [];
  List<Map<String, dynamic>> recoveryFiles = [];
  List<Map<String, dynamic>> audioRecoveries = [];

  List<String> tags = ['Tutti', 'Appunti', 'Scuola', 'Lavoro'];
  List<String> _archivedSections = [];
  bool _tagsLoaded = false;
  bool _archivedLoaded = false;
  String selectedTag = 'Tutti';
  String? _addedSection;
  String? _archivingSection;
  _PendingSectionRemovalKind? _pendingRemovalKind;
  Completer<bool>? _pendingRemovalCompleter;
  bool _sectionActionInFlight = false;
  bool _archiveCommitInFlight = false;
  int _archiveGeneration = 0;
  Timer? _archiveSafetyTimer;
  bool _deletingNote = false;
  bool _openingFile = false;
  String? _openingEntryKey;
  BotanicalNoteOpeningSession? _openingSession;
  ProgressiveDocumentOpen? _activeProgressiveOpen;
  int _openGeneration = 0;
  int _activeWorkspaceRoutes = 0;
  bool _refreshPending = false;
  final ValueNotifier<bool> _metadataActive = ValueNotifier<bool>(true);
  String _searchQuery = '';
  bool _showSearch = false;
  bool _showSectionList = false;
  bool _searchOpenedFromHome = false;
  final TextEditingController _searchController = TextEditingController();

  Brightness _effectiveBrightness(BuildContext context) =>
      widget.followSystemBrightness
      ? MediaQuery.platformBrightnessOf(context)
      : Theme.of(context).brightness;

  List<String> _filterHomeSections(
    Iterable<String> availableTags,
    Iterable<String> archivedSections,
  ) {
    final result = <String>[];
    final seen = <String>{};
    for (final raw in availableTags) {
      final normalized = NoteTags.normalize(raw);
      final key = normalized.toLowerCase();
      if (normalized.isEmpty || key == 'tutti') continue;
      if (ArchivedSections.contains(archivedSections, normalized)) continue;
      if (seen.add(key)) result.add(normalized);
    }
    return result;
  }

  List<String> get _homeSections =>
      _filterHomeSections(tags, _archivedSections);

  String? _findSectionMatch(Iterable<String> sections, String name) {
    final key = ArchivedSections.normalizeKey(name);
    if (key.isEmpty) return null;
    for (final section in sections) {
      if (ArchivedSections.normalizeKey(section) == key) return section;
    }
    return null;
  }

  int _fileCountForSection(String sectionName) {
    final key = ArchivedSections.normalizeKey(sectionName);
    if (key.isEmpty) return 0;
    var count = 0;
    for (final file in recentFiles) {
      if (file is! Map) continue;
      final rawTag = file['tag'];
      if (rawTag is! String) continue;
      if (ArchivedSections.normalizeKey(rawTag) == key) count++;
    }
    return count;
  }

  Map<String, int> _computeSectionFileCounts() {
    final countsByKey = <String, int>{};
    for (final file in recentFiles) {
      if (file is! Map) continue;
      final rawTag = file['tag'];
      if (rawTag is! String) continue;
      final key = ArchivedSections.normalizeKey(rawTag);
      if (key.isEmpty || key == 'tutti') continue;
      countsByKey[key] = (countsByKey[key] ?? 0) + 1;
    }
    final result = <String, int>{};
    for (final section in _homeSections) {
      final normalized = NoteTags.normalize(section);
      final key = normalized.toLowerCase();
      result[normalized] = countsByKey[key] ?? 0;
    }
    return result;
  }

  List<Map<String, dynamic>> _recentFileMaps() => recentFiles
      .map(
        (fileData) => fileData is Map<String, dynamic>
            ? fileData
            : Map<String, dynamic>.from(fileData as Map),
      )
      .toList(growable: false);

  @override
  void dispose() {
    _archiveGeneration++;
    _archiveSafetyTimer?.cancel();
    _archiveSafetyTimer = null;
    final pendingCompleter = _pendingRemovalCompleter;
    _pendingRemovalKind = null;
    _pendingRemovalCompleter = null;
    _archiveCommitInFlight = false;
    _completePendingRemoval(pendingCompleter, false);
    _openGeneration++;
    _activeProgressiveOpen?.cancel();
    _activeProgressiveOpen = null;
    _openingSession?.dismissImmediate();
    _openingSession = null;
    _metadataActive.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _showNoteActions(Map<String, dynamic> entry) async {
    if (_deletingNote) return;
    final l10n = context.l10n;
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              entry['name'] as String? ?? l10n.newNote,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.label_outline),
            title: Text(l10n.changeTag),
            onTap: () => Navigator.pop(sheetContext, 'tag'),
          ),
          ListTile(
            leading: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: Text(l10n.delete),
            onTap: () => Navigator.pop(sheetContext, 'delete'),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'tag') await _editNoteTag(entry);
    if (action == 'delete') await _confirmDeleteNote(entry);
  }

  Future<void> _confirmDeleteNote(Map<String, dynamic> entry) async {
    if (_deletingNote) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.deleteNoteConfirmTitle),
        content: Text(
          l10n.deleteNoteConfirmMessage(
            entry['name'] as String? ?? l10n.newNote,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _deletingNote) return;
    _deletingNote = true;
    try {
      await RecentDocuments.delete(entry);
      if (mounted)
        showAppSnackBar(context, content: Text(l10n.noteDeleted));
    } catch (_) {
      if (mounted)
        showAppSnackBar(
          context,
          content: Text(l10n.deleteNoteFailed),
          isError: true,
        );
    } finally {
      _deletingNote = false;
      if (mounted) await _loadRecentFiles();
    }
  }

  @override
  void initState() {
    super.initState();
    _loadRecentFiles();
    if (widget.restoreWorkspace) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreWorkspace());
    }
  }

  Future<void> _restoreWorkspace() async {
    RestoredWorkspace? restored;
    try {
      restored = await WorkspaceSession.restore();
    } catch (error) {
      CriticalData.warnings.add('Sessione non disponibile: $error');
      if (mounted) setState(() {});
      return;
    }
    if (!mounted ||
        restored == null ||
        ModalRoute.of(context)?.isCurrent != true)
      return;
    _refreshPending = false;
    _metadataActive.value = false;
    _activeWorkspaceRoutes++;
    final route = MaterialPageRoute<void>(
      builder: (_) => WorkspacePage(restored: restored),
    );
    try {
      unawaited(Navigator.of(context).push<void>(route));
      await route.completed;
    } finally {
      await _finishWorkspaceRoute();
    }
  }

  Future<void> _finishWorkspaceRoute() async {
    _activeWorkspaceRoutes = _activeWorkspaceRoutes > 0
        ? _activeWorkspaceRoutes - 1
        : 0;
    if (!mounted || _activeWorkspaceRoutes > 0) return;
    if (_openingFile) {
      _refreshPending = true;
      return;
    }
    _refreshPending = false;
    _metadataActive.value = true;
    await _loadRecentFiles();
  }

  void _finishPendingOpen({required bool opened}) {
    if (!mounted || opened) return;
    final shouldRefresh = _refreshPending && _activeWorkspaceRoutes == 0;
    if (_activeWorkspaceRoutes == 0) {
      _refreshPending = false;
      _metadataActive.value = true;
    }
    _openingSession?.dismissImmediate();
    _openingSession = null;
    _activeProgressiveOpen = null;
    setState(() {
      _openingFile = false;
      _openingEntryKey = null;
    });
    if (shouldRefresh) {
      unawaited(_loadRecentFiles());
    }
  }

  void _cancelPendingOpen() {
    _openGeneration++;
    final progressive = _activeProgressiveOpen;
    _activeProgressiveOpen = null;
    progressive?.cancel();
    final session = _openingSession;
    _openingSession = null;
    session?.dismissImmediate();
    if (!mounted) return;
    final shouldRefresh = _refreshPending && _activeWorkspaceRoutes == 0;
    if (_activeWorkspaceRoutes == 0) {
      _refreshPending = false;
      _metadataActive.value = true;
    }
    if (_openingFile || _openingEntryKey != null) {
      setState(() {
        _openingFile = false;
        _openingEntryKey = null;
      });
    }
    if (shouldRefresh) {
      unawaited(_loadRecentFiles());
    }
  }

  void _finishOpeningReveal(BotanicalNoteOpeningSession session) {
    if (!identical(_openingSession, session)) return;
    _openingSession = null;
    final shouldRefresh = _refreshPending && _activeWorkspaceRoutes == 0;
    if (!mounted) return;
    if (_openingFile || _openingEntryKey != null) {
      setState(() {
        _openingFile = false;
        _openingEntryKey = null;
      });
    }
    if (shouldRefresh) {
      _refreshPending = false;
      _metadataActive.value = true;
      unawaited(_loadRecentFiles());
    }
  }

  void _trackOpeningReveal(
    BotanicalNoteOpeningSession session,
    Route<void>? route, {
    bool staged = false,
  }) {
    if (staged) {
      session.watchRoute(route);
      unawaited(
        session.done.whenComplete(() => _finishOpeningReveal(session)),
      );
      return;
    }
    unawaited(
      session
          .revealAfterRouteReady(route: route)
          .whenComplete(() => _finishOpeningReveal(session)),
    );
  }

  Future<void> _loadRecentFiles() async {
    try {
      final files = await RecentDocuments.list();
      final recoveries = await AutosaveStore.list();
      final availableTags = await NoteTags.load();
      final archived = await ArchivedSections.load();
      if (!mounted) return;
      final homeSections = _filterHomeSections(availableTags, archived);
      setState(() {
        recoveryFiles = recoveries;
        recentFiles = files;
        tags = ['Tutti', ...availableTags];
        _archivedSections = archived;
        _tagsLoaded = true;
        _archivedLoaded = true;
        if (selectedTag != 'Tutti' &&
            _findSectionMatch(homeSections, selectedTag) == null) {
          selectedTag = 'Tutti';
        }
        for (final file in recentFiles) {
          final rawTag = file['tag'] as String?;
          final currentTag = rawTag == null ? '' : NoteTags.normalize(rawTag);
          if (currentTag.isEmpty) {
            file['tag'] = null;
            continue;
          }
          final canonical = _findSectionMatch(availableTags, currentTag);
          file['tag'] = canonical ?? currentTag;
        }
      });
      if (!mounted || !_metadataActive.value) return;
      List<Map<String, dynamic>> stagedAudio = [];
      try {
        if (nativeAudioAvailable) {
          final raw = await AndroidNoteAudioBackend.channel.invokeMethod<List>(
            'orphans',
          );
          stagedAudio = (raw ?? [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) => e['noteId'] is String && e['count'] is int)
              .toList();
        }
      } catch (_) {}
      if (!mounted || !_metadataActive.value) return;
      if (stagedAudio.isNotEmpty || audioRecoveries.isNotEmpty) {
        setState(() {
          audioRecoveries = stagedAudio;
        });
      }
    } catch (error) {
      CriticalData.warnings.add('Impossibile aprire la libreria: $error');
      if (mounted) {
        setState(() {
          _tagsLoaded = true;
          _archivedLoaded = true;
        });
      }
    }
  }

  Future<String?> _createTag(
    BuildContext dialogContext, {
    bool isSection = false,
  }) async {
    final previousHome = _homeSections;
    final tag = await showCreateNoteTagDialog(
      dialogContext,
      isSection: isSection,
      brightness: isSection ? _effectiveBrightness(context) : null,
      existingSections: previousHome,
      archivedSections: _archivedSections,
      onRestoreArchived: _restoreSectionFromArchive,
    );
    if (tag == null) return null;
    final available = await NoteTags.load();
    final archived = await ArchivedSections.load();
    if (!mounted) return null;
    final updatedHome = _filterHomeSections(available, archived);
    setState(() {
      if (isSection &&
          _findSectionMatch(previousHome, tag) == null &&
          _findSectionMatch(updatedHome, tag) != null) {
        _addedSection = _findSectionMatch(updatedHome, tag);
      }
      tags = ['Tutti', ...available];
      _archivedSections = archived;
      _tagsLoaded = true;
      _archivedLoaded = true;
    });
    return tag;
  }

  Future<void> _showSectionActions(String sectionName) async {
    if (_sectionActionInFlight || _archivingSection != null) return;
    final l10n = context.l10n;
    final normalized = NoteTags.normalize(sectionName);
    if (normalized.isEmpty || normalized.toLowerCase() == 'tutti') return;
    final count = _fileCountForSection(normalized);
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
            child: Text(
              normalized,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              l10n.notesCount(count),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          ListTile(
            key: const ValueKey('section-action-archive'),
            leading: const Icon(Icons.archive_outlined),
            title: Text(l10n.archiveAction),
            onTap: () => Navigator.pop(sheetContext, 'archive'),
          ),
          ListTile(
            key: const ValueKey('section-action-delete'),
            leading: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: Text(l10n.delete),
            onTap: () => Navigator.pop(sheetContext, 'delete'),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'archive') await _archiveSection(normalized);
    if (action == 'delete') await _confirmDeleteSection(normalized);
  }

  void _showArchivedSnackBar(String sectionName) {
    if (!mounted) return;
    final l10n = context.l10n;
    showAppSnackBar(
      context,
      content: Text(l10n.sectionArchivedNamed(sectionName)),
      action: SnackBarAction(
        label: l10n.restoreSection,
        onPressed: () {
          unawaited(
            _restoreSectionFromArchive(sectionName).catchError((_) {
              if (mounted) {
                showAppSnackBar(
                  context,
                  content: Text(l10n.sectionRestoreFailed),
                  isError: true,
                );
              }
              return sectionName;
            }),
          );
        },
      ),
    );
  }

  Future<void> _archiveSection(String sectionName) async {
    if (_sectionActionInFlight || _archivingSection != null) return;
    final l10n = context.l10n;
    final normalized = NoteTags.normalize(sectionName);
    if (normalized.isEmpty ||
        normalized.toLowerCase() == 'tutti' ||
        ArchivedSections.contains(_archivedSections, normalized)) {
      return;
    }

    final count = _fileCountForSection(normalized);
    if (count > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.archiveSectionConfirmTitle(normalized)),
          content: Text(l10n.archiveSectionConfirmMessage(normalized, count)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.archiveAction),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    if (_sectionActionInFlight || _archivingSection != null) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations || _showSectionList) {
      await _commitArchiveSection(normalized);
      return;
    }

    final target = _findSectionMatch(_homeSections, normalized) ?? normalized;
    await _startSectionRemovalFall(
      target: target,
      kind: _PendingSectionRemovalKind.archive,
    );
  }

  void _completePendingRemoval(Completer<bool>? completer, bool result) {
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
  }

  Future<bool> _startSectionRemovalFall({
    required String target,
    required _PendingSectionRemovalKind kind,
  }) {
    _archiveSafetyTimer?.cancel();
    _archiveSafetyTimer = null;
    _archiveGeneration++;
    final generation = _archiveGeneration;
    final completer = Completer<bool>();
    _pendingRemovalKind = kind;
    _pendingRemovalCompleter = completer;
    _archiveSafetyTimer = Timer(
      FallingSectionLeaf.duration + const Duration(milliseconds: 350),
      () {
        if (!mounted ||
            generation != _archiveGeneration ||
            _archivingSection != target ||
            _archiveCommitInFlight) {
          return;
        }
        unawaited(_finalizePendingSectionRemoval(target, generation));
      },
    );
    setState(() {
      _sectionActionInFlight = true;
      _archivingSection = target;
    });
    return completer.future;
  }

  void _onArchiveAnimationEnd() {
    final target = _archivingSection;
    if (target == null || _archiveCommitInFlight) return;
    unawaited(_finalizePendingSectionRemoval(target, _archiveGeneration));
  }

  Future<void> _awaitOrFinalizePendingRemoval() async {
    final target = _archivingSection;
    if (target == null) return;
    if (_archiveCommitInFlight) {
      final pending = _pendingRemovalCompleter;
      if (pending != null) {
        await pending.future;
      }
      return;
    }
    await _finalizePendingSectionRemoval(target, _archiveGeneration);
  }

  Future<bool> _finalizePendingSectionRemoval(
    String target,
    int generation, {
    bool allowAfterPop = false,
  }) async {
    if ((!mounted && !allowAfterPop) ||
        generation != _archiveGeneration ||
        _archiveCommitInFlight ||
        _archivingSection != target) {
      return false;
    }
    final kind = _pendingRemovalKind ?? _PendingSectionRemovalKind.archive;
    final completer = _pendingRemovalCompleter;
    _archiveSafetyTimer?.cancel();
    _archiveSafetyTimer = null;
    _archiveCommitInFlight = true;
    var succeeded = false;
    try {
      if (kind == _PendingSectionRemovalKind.archive) {
        final canonical = await ArchivedSections.archive(target);
        succeeded = true;
        if (!mounted || generation != _archiveGeneration) {
          _completePendingRemoval(completer, succeeded);
          return succeeded;
        }
        setState(() {
          if (!ArchivedSections.contains(_archivedSections, canonical)) {
            _archivedSections = [..._archivedSections, canonical];
          }
          if (ArchivedSections.normalizeKey(selectedTag) ==
              ArchivedSections.normalizeKey(canonical)) {
            selectedTag = 'Tutti';
          }
          if (_addedSection != null &&
              ArchivedSections.normalizeKey(_addedSection!) ==
                  ArchivedSections.normalizeKey(canonical)) {
            _addedSection = null;
          }
          _archivingSection = null;
          _pendingRemovalKind = null;
          _pendingRemovalCompleter = null;
          _sectionActionInFlight = false;
        });
        _showArchivedSnackBar(canonical);
      } else {
        await NoteTags.deleteSection(target);
        succeeded = true;
        List<String> available;
        List<String> archived;
        try {
          available = await NoteTags.load();
          archived = await ArchivedSections.load();
        } catch (_) {
          available = tags
              .where(
                (t) =>
                    t != 'Tutti' &&
                    ArchivedSections.normalizeKey(t) !=
                        ArchivedSections.normalizeKey(target),
              )
              .toList();
          archived = _archivedSections;
        }
        if (!mounted || generation != _archiveGeneration) {
          _completePendingRemoval(completer, succeeded);
          return succeeded;
        }
        final homeSections = _filterHomeSections(available, archived);
        setState(() {
          tags = ['Tutti', ...available];
          _archivedSections = archived;
          _tagsLoaded = true;
          _archivedLoaded = true;
          if (_addedSection != null &&
              ArchivedSections.normalizeKey(_addedSection!) ==
                  ArchivedSections.normalizeKey(target)) {
            _addedSection = null;
          }
          if (selectedTag != 'Tutti' &&
              _findSectionMatch(homeSections, selectedTag) == null) {
            selectedTag = 'Tutti';
          }
          _archivingSection = null;
          _pendingRemovalKind = null;
          _pendingRemovalCompleter = null;
          _sectionActionInFlight = false;
        });
        showAppSnackBar(context, content: Text(context.l10n.sectionDeleted));
      }
      _completePendingRemoval(completer, succeeded);
      return succeeded;
    } catch (_) {
      if (!mounted || generation != _archiveGeneration) {
        _completePendingRemoval(completer, succeeded);
        return succeeded;
      }
      setState(() {
        _archivingSection = null;
        _pendingRemovalKind = null;
        _pendingRemovalCompleter = null;
        _sectionActionInFlight = false;
      });
      if (kind == _PendingSectionRemovalKind.archive) {
        showAppSnackBar(
          context,
          content: Text(context.l10n.sectionArchiveFailed),
          isError: true,
        );
      } else {
        showAppSnackBar(
          context,
          content: Text(context.l10n.sectionDeleteFailed),
          isError: true,
        );
      }
      _completePendingRemoval(completer, succeeded);
      return succeeded;
    } finally {
      _archiveCommitInFlight = false;
    }
  }

  Future<void> _commitArchiveSection(String normalized) async {
    if (_sectionActionInFlight) return;
    setState(() => _sectionActionInFlight = true);
    try {
      final canonical = await ArchivedSections.archive(normalized);
      if (!mounted) return;
      setState(() {
        if (!ArchivedSections.contains(_archivedSections, canonical)) {
          _archivedSections = [..._archivedSections, canonical];
        }
        if (ArchivedSections.normalizeKey(selectedTag) ==
            ArchivedSections.normalizeKey(canonical)) {
          selectedTag = 'Tutti';
        }
        if (_addedSection != null &&
            ArchivedSections.normalizeKey(_addedSection!) ==
                ArchivedSections.normalizeKey(canonical)) {
          _addedSection = null;
        }
      });
      _showArchivedSnackBar(canonical);
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text(context.l10n.sectionArchiveFailed),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sectionActionInFlight = false);
      } else {
        _sectionActionInFlight = false;
      }
    }
  }

  Future<String> _restoreSectionFromArchive(String sectionName) async {
    final normalized = NoteTags.normalize(sectionName);
    await ArchivedSections.restore(normalized);
    final available = await NoteTags.load();
    final archived = await ArchivedSections.load();
    if (!mounted) return normalized;
    final restored =
        _findSectionMatch(available, normalized) ?? normalized;
    setState(() {
      tags = ['Tutti', ...available];
      _archivedSections = archived;
      _tagsLoaded = true;
      _archivedLoaded = true;
    });
    return restored;
  }

  Future<bool> _confirmDeleteSection(
    String sectionName, {
    bool alsoRemoveFromArchive = false,
  }) async {
    if (_sectionActionInFlight || _archivingSection != null) return false;
    final l10n = context.l10n;
    final normalized = NoteTags.normalize(sectionName);
    if (normalized.isEmpty || normalized.toLowerCase() == 'tutti') return false;
    final count = _fileCountForSection(normalized);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.deleteSectionConfirmTitle(normalized)),
        content: Text(l10n.deleteSectionConfirmMessage(normalized, count)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _sectionActionInFlight ||
        _archivingSection != null) {
      return false;
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final vineMatch = _findSectionMatch(_homeSections, normalized);
    if (!alsoRemoveFromArchive &&
        !disableAnimations &&
        !_showSectionList &&
        vineMatch != null) {
      return _startSectionRemovalFall(
        target: vineMatch,
        kind: _PendingSectionRemovalKind.delete,
      );
    }
    setState(() => _sectionActionInFlight = true);
    try {
      await NoteTags.deleteSection(normalized);
      if (alsoRemoveFromArchive) {
        await ArchivedSections.restore(normalized);
      }
      final available = await NoteTags.load();
      final archived = await ArchivedSections.load();
      if (!mounted) return true;
      final homeSections = _filterHomeSections(available, archived);
      setState(() {
        tags = ['Tutti', ...available];
        _archivedSections = archived;
        _tagsLoaded = true;
        _archivedLoaded = true;
        if (_addedSection != null &&
            ArchivedSections.normalizeKey(_addedSection!) ==
                ArchivedSections.normalizeKey(normalized)) {
          _addedSection = null;
        }
        if (selectedTag != 'Tutti' &&
            _findSectionMatch(homeSections, selectedTag) == null) {
          selectedTag = 'Tutti';
        }
      });
      showAppSnackBar(context, content: Text(l10n.sectionDeleted));
      return true;
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text(l10n.sectionDeleteFailed),
          isError: true,
        );
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _sectionActionInFlight = false);
      } else {
        _sectionActionInFlight = false;
      }
    }
  }

  Future<void> _openArchivePage() async {
    if (_archivingSection != null) {
      await _awaitOrFinalizePendingRemoval();
      if (!mounted) return;
    }
    final icons = context.read<ThemeController>().icons;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ArchivedSectionsPage(
          archivedSections: List<String>.of(_archivedSections),
          recentFiles: _recentFileMaps(),
          fallbackIcon: icons.file,
          followSystemBrightness: widget.followSystemBrightness,
          onRestoreSection: (name) async {
            await _restoreSectionFromArchive(name);
          },
          onDeleteSection: (name, _) =>
              _confirmDeleteSection(name, alsoRemoveFromArchive: true),
          onOpenNote: _openRecentEntry,
          onNoteLongPress: _showNoteActions,
          onRefresh: () async {
            await _loadRecentFiles();
            return (
              archivedSections: List<String>.of(_archivedSections),
              recentFiles: _recentFileMaps(),
            );
          },
        ),
      ),
    );
    if (mounted) await _loadRecentFiles();
  }

  Future<void> _deleteRecoveryEntry(Map<String, dynamic> entry) async {
    final key = entry['key'];
    if (key is! String || key.isEmpty) {
      throw StateError('Missing recovery key');
    }
    await AutosaveStore.remove(key);
    if (mounted) await _loadRecentFiles();
  }

  Future<void> _restoreRecoveryEntry(Map<String, dynamic> entry) async {
    if (_openingFile) return;
    final l10n = context.l10n;
    _metadataActive.value = false;
    setState(() => _openingFile = true);
    bool opened = false;
    try {
      final file = await AutosaveStore.restore(entry);
      if (mounted) {
        opened = true;
        setState(() => _openingFile = false);
        _openFile(file);
      }
    } catch (error) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text(l10n.recoveryFailed(error)),
          isError: true,
        );
      }
    } finally {
      _finishPendingOpen(opened: opened);
    }
  }

  Future<void> _openRecoveryCopiesDialog(BotanicalPalette palette) async {
    if (recoveryFiles.isEmpty) return;
    final selected = await showRecoveryCopiesDialog(
      context,
      entries: recoveryFiles,
      palette: palette,
      onDelete: _deleteRecoveryEntry,
    );
    if (selected == null || !mounted) return;
    await _restoreRecoveryEntry(selected);
  }

  void _openSection(String tag) {
    if (_archivingSection != null) {
      unawaited(_awaitOrFinalizePendingRemoval());
    }
    if (!_showSectionList || selectedTag != tag) {
      clearAppSnackBars(ScaffoldMessenger.maybeOf(context));
    }
    setState(() {
      selectedTag = tag;
      _showSectionList = true;
      _showSearch = false;
      _searchOpenedFromHome = false;
      _searchQuery = '';
      _searchController.clear();
    });
  }

  void _returnToHome() {
    if (_showSectionList ||
        _showSearch ||
        _searchOpenedFromHome ||
        selectedTag != 'Tutti') {
      clearAppSnackBars(ScaffoldMessenger.maybeOf(context));
    }
    setState(() {
      _showSectionList = false;
      _showSearch = false;
      _searchOpenedFromHome = false;
      selectedTag = 'Tutti';
      _searchQuery = '';
      _searchController.clear();
    });
  }

  Future<bool> _isMissingDocumentError(String path, Object error) async {
    if (error is FormatException) return false;
    try {
      return !await FilePickerCross.exists(path);
    } catch (_) {
      return false;
    }
  }

  Future<void> _openRecentEntry(Map<String, dynamic> fileData) async {
    if (_openingFile) return;
    final l10n = context.l10n;
    final String? savedPath = fileData['path'] as String?;
    final String entryKey = SectionNotesList.entryKey(fileData);
    final bool hasSavedPath = savedPath != null && savedPath.isNotEmpty;
    final fallbackIcon = context.read<ThemeController>().icons.file;
    final brightness = _effectiveBrightness(context);
    final generation = ++_openGeneration;
    _metadataActive.value = false;
    BotanicalNoteOpeningSession? session;
    setState(() {
      _openingFile = true;
      _openingEntryKey = entryKey;
    });
    if (hasSavedPath) {
      session = BotanicalNoteOpeningSession.start(
        context: context,
        brightness: brightness,
        data: BotanicalNoteOpeningData(
          title: fileData['name'] as String? ?? l10n.untitledDocument,
          encodedPreview: fileData['preview'] is String
              ? fileData['preview'] as String
              : null,
          fallbackIcon: fallbackIcon,
        ),
      );
      _openingSession = session;
    }
    bool opened = false;
    ProgressiveDocumentOpen? progressive;
    try {
      if (hasSavedPath) {
        FilePickerCross? fpc;
        try {
          fpc = await FilePickerCross.fromInternalPathWithHash(path: savedPath);
        } catch (error) {
          if (generation != _openGeneration) return;
          final isMissing = await _isMissingDocumentError(savedPath, error);
          if (generation != _openGeneration) return;
          if (isMissing) {
            session?.dismissImmediate();
            if (mounted) {
              showAppSnackBar(
                context,
                content: Text(l10n.physicalFileNotFound),
                isError: true,
              );
            }
            return;
          }
          rethrow;
        }
        if (generation != _openGeneration) return;
        if (fpc.toUint8List().isEmpty &&
            !(await FilePickerCross.exists(savedPath))) {
          if (generation != _openGeneration) return;
          session?.dismissImmediate();
          if (mounted) {
            showAppSnackBar(
              context,
              content: Text(l10n.physicalFileNotFound),
              isError: true,
            );
          }
          return;
        }
        if (generation != _openGeneration) return;

        // OpenPage waits for the complete validated document behind the
        // botanical veil; skipping the unused page-1 preview avoids copying
        // strokes and PDF attachments across isolates on the UI thread.
        final handle = XppFile.openProgressive(fpc, emitPreview: false);
        progressive = handle;
        _activeProgressiveOpen = handle;

        final XppFile loadedFile = await handle.complete;
        if (generation != _openGeneration || handle.isCancelled) return;

        loadedFile.title = fileData['name'];
        if (fileData['localId'] is String) {
          loadedFile.localId = fileData['localId'] as String;
        }
        loadedFile.tag = fileData['tag'] as String? ?? loadedFile.tag;

        session?.ensureCoveredNow();
        if (!mounted || generation != _openGeneration || handle.isCancelled) {
          return;
        }

        opened = true;
        _activeProgressiveOpen = null;
        final bool staged = session != null && !session.disableAnimations;
        final route = _openFile(
          loadedFile,
          instantEnter: session != null,
          deferInitialMount: staged,
          onInitialReady: staged ? session.markReadyToReveal : null,
          openingOverlayActive: staged ? session.activeListenable : null,
          openingVeilOpaque: staged ? session.veilOpaqueListenable : null,
          canSuppressHiddenPaint: staged
              ? () => session!.canSuppressHiddenPaint
              : null,
        );
        if (session != null) {
          _trackOpeningReveal(session, route, staged: staged);
        } else {
          setState(() {
            _openingFile = false;
            _openingEntryKey = null;
          });
        }
      } else {
        final fileToOpen = XppFile.empty()
          ..title = fileData['name']
          ..tag = fileData['tag'] as String?;
        opened = true;
        setState(() {
          _openingFile = false;
          _openingEntryKey = null;
        });
        _openFile(fileToOpen);
      }
    } on ProgressiveOpenCancelledException {
      progressive?.cancel();
      session?.dismissImmediate();
    } catch (e) {
      progressive?.cancel();
      session?.dismissImmediate();
      if (mounted && generation == _openGeneration) {
        showAppSnackBar(
          context,
          content: Text(l10n.fileReadError),
          isError: true,
        );
      }
    } finally {
      if (generation == _openGeneration) {
        if (!opened) {
          session?.dismissImmediate();
        }
        _finishPendingOpen(opened: opened);
      } else if (!opened) {
        session?.dismissImmediate();
      }
    }
  }

  Future<void> _editNoteTag(Map<String, dynamic> entry) async {
    final l10n = context.l10n;
    final rawCurrentTag = entry['tag'] as String?;
    final currentTag =
        rawCurrentTag == null ? '' : NoteTags.normalize(rawCurrentTag);
    final initialSections = _homeSections;
    String? chosen = _findSectionMatch(initialSections, currentTag);
    final String? helperText =
        (currentTag.isNotEmpty && chosen == null)
            ? l10n.currentSectionArchivedNote(currentTag)
            : null;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) {
          final activeSections = _homeSections;
          final safeChosen =
              chosen == null ? null : _findSectionMatch(activeSections, chosen!);
          return AlertDialog(
            title: Text(l10n.changeTag),
            content: SizedBox(
              width: 360,
              child: NoteTagPicker(
                tags: activeSections,
                value: safeChosen,
                hintText:
                    activeSections.isEmpty ? null : l10n.selectSectionHint,
                helperText: helperText,
                onChanged: (tag) => update(() => chosen = tag),
                onCreate: () async {
                  final tag = await _createTag(dialogContext);
                  if (dialogContext.mounted && tag != null) {
                    update(() => chosen = tag);
                  }
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: safeChosen == null
                    ? null
                    : () => Navigator.pop(dialogContext, safeChosen),
                child: Text(l10n.save),
              ),
            ],
          );
        },
      ),
    );
    if (result == null) return;
    try {
      await RecentDocuments.setTag(entry, result);
      if (!mounted) return;
      setState(() => selectedTag = result);
      await _loadRecentFiles();
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text(l10n.updateTagFailed),
          isError: true,
        );
      }
    }
  }

  Route<void>? _openFile(
    XppFile file, {
    Route<void>? replaceRoute,
    Matrix4? initialZoom,
    bool instantEnter = false,
    bool deferInitialMount = false,
    VoidCallback? onInitialReady,
    ValueListenable<bool>? openingOverlayActive,
    ValueListenable<bool>? openingVeilOpaque,
    bool Function()? canSuppressHiddenPaint,
  }) {
    if (!mounted) return null;
    _refreshPending = false;
    _metadataActive.value = false;
    _activeWorkspaceRoutes++;
    final route = buildFastDocumentRoute<void>(
      context: context,
      instant: replaceRoute != null,
      instantEnter: instantEnter,
      builder: (context) => WorkspacePage(
        initialFile: file,
        initialZoom: initialZoom,
        deferInitialMount: deferInitialMount,
        onInitialReady: onInitialReady,
        openingOverlayActive: openingOverlayActive,
        openingVeilOpaque: openingVeilOpaque,
        canSuppressHiddenPaint: canSuppressHiddenPaint,
      ),
    );
    if (replaceRoute != null && replaceRoute.isActive) {
      Navigator.of(context).replace(oldRoute: replaceRoute, newRoute: route);
    } else {
      unawaited(Navigator.push<void>(context, route));
    }
    unawaited(route.completed.whenComplete(_finishWorkspaceRoute));
    return route;
  }

  Future<void> _openDeviceFile() async {
    if (_openingFile) return;
    _metadataActive.value = false;
    final generation = ++_openGeneration;
    setState(() {
      _openingFile = true;
    });
    bool opened = false;
    BotanicalNoteOpeningSession? session;
    final l10n = context.l10n;
    final fallbackIcon = context.read<ThemeController>().icons.file;
    final brightness = _effectiveBrightness(context);

    void startSession(String? selectedName) {
      if (session != null || !mounted || generation != _openGeneration) return;
      final started = BotanicalNoteOpeningSession.start(
        context: context,
        brightness: brightness,
        data: BotanicalNoteOpeningData(
          title: XppFile.titleFromPath(selectedName),
          fallbackIcon: fallbackIcon,
        ),
      );
      session = started;
      _openingSession = started;
    }

    try {
      // No opening animation while the system file picker is open.
      final rawFile = await FilePickerCross.importFromStorage(
        type: FileTypeCross.custom,
        fileExtension: 'xopp,pdf',
        preferHash: true,
        onSelected: startSession,
      );
      if (!mounted || generation != _openGeneration) return;
      startSession(rawFile.path);
      final file = await XppFile.fromFilePickerCross(
        rawFile,
        (_) {},
        (_) => FilePickerCross.importFromStorage(
          type: FileTypeCross.custom,
          fileExtension: 'pdf',
        ),
      );
      if (!mounted || generation != _openGeneration) return;
      session?.ensureCoveredNow();
      if (!mounted || generation != _openGeneration) return;
      opened = true;
      final bool staged = session != null && !session!.disableAnimations;
      final route = _openFile(
        file,
        instantEnter: session != null,
        deferInitialMount: staged,
        onInitialReady: staged ? session!.markReadyToReveal : null,
        openingOverlayActive: staged ? session!.activeListenable : null,
        openingVeilOpaque: staged ? session!.veilOpaqueListenable : null,
        canSuppressHiddenPaint: staged
            ? () => session!.canSuppressHiddenPaint
            : null,
      );
      if (session != null) {
        _trackOpeningReveal(session!, route, staged: staged);
      } else {
        setState(() {
          _openingFile = false;
        });
      }
    } catch (error) {
      session?.dismissImmediate();
      if (mounted &&
          generation == _openGeneration &&
          error != 'No file selected.') {
        showAppSnackBar(
          context,
          content: Text(l10n.fileOpenFailed(error)),
          isError: true,
        );
      }
    } finally {
      if (generation == _openGeneration) {
        if (!opened) {
          session?.dismissImmediate();
        }
        _finishPendingOpen(opened: opened);
      } else if (!opened) {
        session?.dismissImmediate();
      }
    }
  }

  // --- FINESTRA DI DIALOGO PER CREARE LA NOTA (con scelta del modello) ---
  Future<void> _showNewNoteDialog() async {
    TextEditingController titleController = TextEditingController();
    // I modelli di pagina disponibili. La funzione costruisce lo sfondo alla
    // dimensione giusta al momento della creazione del file.
    final List<_NoteTemplate> templates = [
      _NoteTemplate(
        'Bianco',
        (s) => XppBackgroundSolidPlain(color: Colors.white, size: s),
      ),
      _NoteTemplate(
        'Righe',
        (s) => XppBackgroundSolidLined(color: Colors.white, size: s),
      ),
      _NoteTemplate(
        'Quadretti',
        (s) => XppBackgroundSolidGraph(color: Colors.white, size: s),
      ),
      _NoteTemplate(
        'Puntini',
        (s) => XppBackgroundSolidDot(color: Colors.white, size: s),
      ),
      _NoteTemplate('Carta di Smith', (s) => XppBackgroundSmith(size: s)),
      _NoteTemplate('Nothing Dark', (s) => XppBackgroundNothingDark(size: s)),
      _NoteTemplate('Nothing Light', (s) => XppBackgroundNothingLight(size: s)),
    ];
    int selectedTemplate = 1; // default: Righe (come prima)
    bool infinite = false;
    final initialSections = _homeSections;
    String? noteTag;
    if (selectedTag != 'Tutti') {
      noteTag = _findSectionMatch(initialSections, selectedTag);
    }
    if (noteTag == null && selectedTag == 'Tutti') {
      noteTag =
          _findSectionMatch(initialSections, 'Appunti') ??
          initialSections.firstOrNull;
    }
    final l10n = context.l10n;

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final activeSections = _homeSections;
            final safeNoteTag =
                noteTag == null
                    ? null
                    : _findSectionMatch(activeSections, noteTag!);
            return AlertDialog(
              title: Text(
                l10n.newNote,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: titleController,
                        autofocus: true,
                        decoration: InputDecoration(
                          labelText: l10n.documentTitleLabel,
                          hintText: l10n.documentTitleHint,
                          prefixIcon: const Icon(Icons.edit_note_rounded),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      NoteTagPicker(
                        tags: activeSections,
                        value: safeNoteTag,
                        hintText: activeSections.isEmpty
                            ? null
                            : l10n.selectSectionHint,
                        onChanged: (tag) => setDialogState(() => noteTag = tag),
                        onCreate: () async {
                          final tag = await _createTag(dialogContext);
                          if (dialogContext.mounted && tag != null) {
                            setDialogState(() => noteTag = tag);
                          }
                        },
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.infiniteCanvas),
                        subtitle: Text(l10n.infiniteCanvasSubtitle),
                        value: infinite,
                        onChanged: (value) =>
                            setDialogState(() => infinite = value),
                      ),
                      Text(
                        l10n.pageModelHeader,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey,
                        ),
                      ),
                      const SizedBox(height: 8),
                      // Anteprime in miniatura dei modelli: il rendering usa lo
                      // stesso painter delle pagine vere, quindi cio' che vedi
                      // e' cio' che ottieni.
                      SizedBox(
                        height: 118,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: templates.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 10),
                          itemBuilder: (context, i) {
                            final bool sel = i == selectedTemplate;
                            final cs = Theme.of(context).colorScheme;
                            return InkWell(
                              onTap: () =>
                                  setDialogState(() => selectedTemplate = i),
                              borderRadius: BorderRadius.circular(10),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 66,
                                    height: 90,
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: sel
                                            ? cs.primary
                                            : Colors.grey.withOpacity(0.35),
                                        width: sel ? 2.5 : 1,
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        FittedBox(
                                          fit: BoxFit.cover,
                                          child: SizedBox(
                                            width: 66,
                                            height: 90,
                                            child: templates[i]
                                                .builder(
                                                  XppPageSize(
                                                    width: 66,
                                                    height: 90,
                                                  ),
                                                )
                                                .render(),
                                          ),
                                        ),
                                        if (sel)
                                          Positioned(
                                            top: 4,
                                            right: 4,
                                            child: Container(
                                              padding: const EdgeInsets.all(2),
                                              decoration: BoxDecoration(
                                                color: cs.primary,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Icon(
                                                Icons.check,
                                                size: 10,
                                                color: cs.onPrimary,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    l10n.paperTemplateName(templates[i].name),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: sel
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    l10n.cancel,
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
                ElevatedButton(
                  onPressed: () {
                    String title = titleController.text.trim();
                    if (title.isEmpty) title = l10n.untitledDocument;

                    final activeSections = _homeSections;
                    final resolvedTag =
                        noteTag == null
                            ? null
                            : _findSectionMatch(activeSections, noteTag!);

                    Navigator.pop(dialogContext);

                    final _NoteTemplate chosen = templates[selectedTemplate];
                    final newFile = XppFile.empty(
                      title: title,
                      tag: resolvedTag,
                      template: (s) => chosen.builder(s),
                    );
                    newFile.pages!.first.infinite = infinite;
                    final targetSection = resolvedTag ?? 'Tutti';
                    if (!_showSectionList) {
                      _openSection(targetSection);
                    } else {
                      setState(() => selectedTag = targetSection);
                    }
                    _openFile(newFile);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  ),
                  child: Text(l10n.createSheet),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // --- POPUP DELLE IMPOSTAZIONI (TEMA, ICONE E PENNA) ---
  Future<void> _showSettingsDialog() async {
    // 1. Carichiamo le impostazioni attuali salvate in memoria
    final ThemeController theme = context.read<ThemeController>();
    final prefs = await SharedPreferences.getInstance();
    String buttonDown = prefs.getString('buttonDownAction') ?? 'eraser';
    String buttonUp = prefs.getString('buttonUpAction') ?? 'select';
    var stylusProfile = StylusProfile.fromPreference(
      prefs.getString(StylusProfile.preferenceKey),
    );
    bool touchDrawing = prefs.getBool(PreferencesKeys.kTouchDrawing) ?? false;

    // Colori predefiniti in stile Nothing (accesi su fondo nero).
    final List<Color> colors = [
      ThemeController.kDefaultAccent,
      Colors.red,
      const Color(0xFF00FF00),
      const Color(0xFF00FFFF),
      const Color(0xFFFF00FF),
      Colors.yellowAccent,
      Colors.white,
      Colors.orangeAccent,
    ];

    await showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.5),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final cs = Theme.of(context).colorScheme;
            final l10n = AppLocalizations(theme.locale);
            return AlertDialog(
              backgroundColor: AppAppearance.panel,
              title: Text(
                l10n.settings,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              content: SingleChildScrollView(
                // Evita errori di overflow se lo schermo è piccolo
                child: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SettingsSection(
                        id: 'appearance',
                        title: l10n.appearance,
                        subtitle: l10n.appearanceSubtitle,
                        icon: Icons.palette_outlined,
                        children: [
                          // Material You: usa i colori dello sfondo di Android.
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.dynamicColors),
                            subtitle: Text(
                              l10n.dynamicColorsSubtitle,
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: theme.useDynamicColor,
                            onChanged: (v) {
                              theme.setDynamicColor(v);
                              setDialogState(() {});
                            },
                          ),
                          // Nero puro: sfondi #000 per schermi OLED.
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.pureBlack),
                            subtitle: Text(
                              l10n.pureBlackSubtitle,
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: theme.pureBlack,
                            onChanged: (v) {
                              theme.setPureBlack(v);
                              setDialogState(() {});
                            },
                          ),
                          const SizedBox(height: 8),
                          Opacity(
                            opacity: theme.useDynamicColor ? 0.35 : 1,
                            child: IgnorePointer(
                              ignoring: theme.useDynamicColor,
                              child: Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  // Colori manuali predefiniti
                                  ...colors.map((color) {
                                    final bool sel =
                                        !theme.useDynamicColor &&
                                        theme.accent.value == color.value;
                                    return InkWell(
                                      onTap: () {
                                        theme.setAccent(color);
                                        setDialogState(() {});
                                      },
                                      child: CircleAvatar(
                                        backgroundColor: color,
                                        radius: 22,
                                        child: sel
                                            ? Icon(
                                                Icons.check,
                                                color:
                                                    color.computeLuminance() >
                                                        0.5
                                                    ? Colors.black
                                                    : Colors.white,
                                              )
                                            : null,
                                      ),
                                    );
                                  }).toList(),
                                  // Colore personalizzato: apre la ruota dei colori.
                                  InkWell(
                                    onTap: () async {
                                      Color picked = theme.accent;
                                      final bool? ok = await showDialog<bool>(
                                        context: context,
                                        builder: (context) => AlertDialog(
                                          title: Text(l10n.customColor),
                                          content: SingleChildScrollView(
                                            child: ColorPicker(
                                              pickerColor: picked,
                                              onColorChanged: (c) => picked = c,
                                              enableAlpha: false,
                                              labelTypes: const [],
                                              pickerAreaBorderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(context, false),
                                              child: Text(l10n.cancel),
                                            ),
                                            ElevatedButton(
                                              onPressed: () =>
                                                  Navigator.pop(context, true),
                                              child: Text(l10n.apply),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (ok == true) {
                                        theme.setAccent(picked);
                                        setDialogState(() {});
                                      }
                                    },
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: const SweepGradient(
                                          colors: [
                                            Colors.red,
                                            Colors.orange,
                                            Colors.yellow,
                                            Colors.green,
                                            Colors.cyan,
                                            Colors.blue,
                                            Colors.purple,
                                            Colors.red,
                                          ],
                                        ),
                                        border: Border.all(
                                          color: cs.outline.withOpacity(0.4),
                                        ),
                                      ),
                                      child: const Icon(
                                        Icons.colorize,
                                        size: 20,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          Text(
                            l10n.iconStyle,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: AppIconStyle.values.map((style) {
                              final labels = [
                                l10n.iconStyleLine,
                                l10n.iconStyleRounded,
                                l10n.iconStyleSharp,
                              ];
                              return ChoiceChip(
                                label: Text(labels[style.index]),
                                selected: theme.iconStyle == style,
                                onSelected: (_) {
                                  theme.setIconStyle(style);
                                  setDialogState(() {});
                                },
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                      SettingsSection(
                        id: 'language',
                        title: l10n.languageSectionTitle,
                        subtitle: l10n.languageSectionSubtitle,
                        icon: Icons.language_outlined,
                        children: [
                          RadioListTile<String>(
                            key: const ValueKey('language-option-en'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.languageEnglish),
                            value: 'en',
                            groupValue: theme.languageCode,
                            onChanged: (v) async {
                              if (v != null) {
                                await theme.setLanguage(v);
                                setDialogState(() {});
                              }
                            },
                          ),
                          RadioListTile<String>(
                            key: const ValueKey('language-option-it'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.languageItalian),
                            value: 'it',
                            groupValue: theme.languageCode,
                            onChanged: (v) async {
                              if (v != null) {
                                await theme.setLanguage(v);
                                setDialogState(() {});
                              }
                            },
                          ),
                        ],
                      ),
                      SettingsSection(
                        id: 'pen',
                        title: l10n.penAndGestures,
                        subtitle: l10n.penAndGesturesSubtitle,
                        icon: Icons.edit_outlined,
                        children: [
                          ListTile(
                            key: const ValueKey('stylus-menu-settings'),
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.touch_app_outlined),
                            title: Text(l10n.stylusRadialMenu),
                            subtitle: Text(l10n.stylusRadialMenuSubtitle),
                            onTap: () async {
                              await showStylusMenuSettings(context, theme);
                              if (context.mounted) setDialogState(() {});
                            },
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.drawWithFingers),
                            subtitle: Text(l10n.drawWithFingersSubtitle),
                            value: touchDrawing,
                            onChanged: (value) async {
                              await prefs.setBool(
                                PreferencesKeys.kTouchDrawing,
                                value,
                              );
                              if (context.mounted)
                                setDialogState(() => touchDrawing = value);
                            },
                          ),
                          Text(
                            l10n.stylusButtons,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 12),

                          DropdownButton<StylusProfile>(
                            key: const ValueKey('stylus-profile-setting'),
                            isExpanded: true,
                            value: stylusProfile,
                            items: [
                              DropdownMenuItem(
                                value: StylusProfile.automatic,
                                child: Text(l10n.stylusProfileAuto),
                              ),
                              DropdownMenuItem(
                                value: StylusProfile.singleButton,
                                child: Text(l10n.stylusProfileSingle),
                              ),
                              DropdownMenuItem(
                                value: StylusProfile.twoButtons,
                                child: Text(l10n.stylusProfileTwo),
                              ),
                            ],
                            onChanged: (value) async {
                              if (value == null) return;
                              await prefs.setString(
                                StylusProfile.preferenceKey,
                                value.name,
                              );
                              if (context.mounted)
                                setDialogState(() => stylusProfile = value);
                            },
                          ),
                          const SizedBox(height: 12),
                          Text(
                            stylusProfile == StylusProfile.singleButton
                                ? l10n.stylusSideButton
                                : l10n.stylusButton1,
                            style: const TextStyle(fontSize: 14),
                          ),
                          DropdownButton<String>(
                            isExpanded: true,
                            value: buttonDown,
                            items: [
                              DropdownMenuItem(
                                value: 'eraser',
                                child: Text(l10n.actionEraser),
                              ),
                              DropdownMenuItem(
                                value: 'select',
                                child: Text(l10n.actionLasso),
                              ),
                              DropdownMenuItem(
                                value: 'highlighter',
                                child: Text(l10n.actionHighlighter),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setDialogState(() => buttonDown = v);
                                prefs.setString(
                                  'buttonDownAction',
                                  v,
                                ); // Salva in memoria!
                              }
                            },
                          ),

                          if (stylusProfile.supportsSecondaryButton) ...[
                            const SizedBox(height: 16),

                            Text(
                              l10n.stylusButton2,
                              style: const TextStyle(fontSize: 14),
                            ),
                            DropdownButton<String>(
                              isExpanded: true,
                              value: buttonUp,
                              items: [
                                DropdownMenuItem(
                                  value: 'eraser',
                                  child: Text(l10n.actionEraser),
                                ),
                                DropdownMenuItem(
                                  value: 'select',
                                  child: Text(l10n.actionLasso),
                                ),
                                DropdownMenuItem(
                                  value: 'highlighter',
                                  child: Text(l10n.actionHighlighter),
                                ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setDialogState(() => buttonUp = v);
                                  prefs.setString(
                                    'buttonUpAction',
                                    v,
                                  ); // Salva in memoria!
                                }
                              },
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(
                            stylusProfile.usesTemporaryButton
                                ? l10n.stylusSingleTip
                                : l10n.stylusTwoTip,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade500,
                            ),
                          ),
                        ],
                      ),
                      SettingsSection(
                        id: 'pages',
                        title: l10n.pagesAndNavigation,
                        subtitle: l10n.pagesAndNavigationSubtitle,
                        icon: Icons.description_outlined,
                        children: [
                          SwitchListTile(
                            key: const ValueKey('page-scrollbar-setting'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.pageScrollbar),
                            subtitle: Text(l10n.pageScrollbarSubtitle),
                            value: theme.showPageScrollbar,
                            onChanged: (value) {
                              theme.setPageScrollbar(value);
                              setDialogState(() {});
                            },
                          ),
                          ListTile(
                            key: const ValueKey('page-border-color-setting'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.currentPageBorderColor),
                            trailing: Icon(
                              Icons.circle,
                              color: theme.currentPageBorderColor,
                            ),
                            onTap: () async {
                              Color picked = theme.currentPageBorderColor;
                              final apply = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: Text(l10n.currentPageBorderColor),
                                  content: SingleChildScrollView(
                                    child: ColorPicker(
                                      pickerColor: picked,
                                      onColorChanged: (color) => picked = color,
                                      enableAlpha: false,
                                      labelTypes: const [],
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: Text(l10n.cancel),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: Text(l10n.apply),
                                    ),
                                  ],
                                ),
                              );
                              if (apply == true) {
                                await theme.setCurrentPageBorderColor(picked);
                                if (context.mounted) setDialogState(() {});
                              }
                            },
                          ),
                        ],
                      ),
                      if (AppFeatures.manualBackup)
                        SettingsSection(
                          id: 'backup',
                          title: l10n.backupAndRestore,
                          subtitle: l10n.backupAndRestoreSubtitle,
                          icon: Icons.backup_outlined,
                          children: [
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.backup_outlined),
                              title: Text(l10n.createBackup),
                              subtitle: Text(l10n.createBackupSubtitle),
                              onTap: () async {
                                Navigator.pop(context);
                                await showNoteBackupDialog(
                                  this.context,
                                  restore: false,
                                );
                                if (mounted) await _loadRecentFiles();
                              },
                            ),
                            ListTile(
                              key: const ValueKey('restore-backup'),
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.restore_outlined),
                              title: Text(l10n.restoreBackup),
                              subtitle: Text(l10n.restoreBackupSubtitle),
                              onTap: () async {
                                Navigator.pop(context);
                                await showNoteBackupDialog(
                                  this.context,
                                  restore: true,
                                );
                                if (mounted) await _loadRecentFiles();
                              },
                            ),
                          ],
                        ),
                      SettingsSection(
                        id: 'about',
                        title: l10n.about,
                        subtitle: l10n.aboutSubtitle,
                        icon: Icons.info_outline,
                        children: [
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Image.asset(
                              AppBrand.logo,
                              width: 40,
                              height: 40,
                              cacheWidth: 120,
                            ),
                            title: Text(l10n.aboutTenerumi),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => showTenerumiAppInfo(context),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.close),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_showSectionList,
    onPopInvokedWithResult: (didPop, result) {
      if (!didPop && _showSectionList) {
        if (_openingFile) {
          _cancelPendingOpen();
        }
        _returnToHome();
      } else if (didPop) {
        if (_openingFile) {
          _cancelPendingOpen();
        }
        if (_archivingSection != null && !_archiveCommitInFlight) {
          unawaited(
            _finalizePendingSectionRemoval(
              _archivingSection!,
              _archiveGeneration,
              allowAfterPop: true,
            ),
          );
        }
      }
    },
    child: _buildScaffold(context),
  );

  Widget _buildOpenFileAppBarButton({
    required BotanicalPalette palette,
    required AppLocalizations l10n,
    required bool compact,
  }) {
    if (compact) {
      return IconButton(
        key: const ValueKey('home-open-file'),
        onPressed: _openingFile ? null : _openDeviceFile,
        tooltip: l10n.openFile,
        icon: Icon(Icons.folder_open_outlined, color: palette.ink),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      child: OutlinedButton(
        key: const ValueKey('home-open-file'),
        onPressed: _openingFile ? null : _openDeviceFile,
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.ink,
          backgroundColor: palette.surfaceRaised.withValues(
            alpha: palette.isDark ? 0.65 : 0.85,
          ),
          side: BorderSide(color: palette.actionButtonBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          minimumSize: const Size(0, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
        child: Text(
          l10n.openFile,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            color: palette.ink,
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar({
    required BotanicalPalette palette,
    required AppLocalizations l10n,
    required AppIcons icons,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: TextField(
        controller: _searchController,
        autofocus: true,
        style: TextStyle(color: palette.ink),
        onChanged: (val) => setState(() => _searchQuery = val),
        decoration: InputDecoration(
          hintText: l10n.searchNotes,
          hintStyle: TextStyle(color: palette.inkMuted),
          prefixIcon: Icon(icons.search, size: 20, color: palette.inkMuted),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: Icon(Icons.clear, size: 18, color: palette.inkMuted),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                )
              : null,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: palette.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: palette.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: palette.accent, width: 1.5),
          ),
          filled: true,
          fillColor: palette.surfaceRaised,
        ),
      ),
    );
  }

  Widget _buildEmptyState({
    required BotanicalPalette palette,
    required AppLocalizations l10n,
    required AppIcons icons,
  }) {
    final bool hasSearch = _searchQuery.trim().isNotEmpty;
    if (recentFiles.isEmpty || !hasSearch) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: palette.surface,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.border),
                ),
                child: Icon(
                  icons.folder,
                  size: 40,
                  color: palette.accent.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                l10n.noDocumentsHere,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.2,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.tapPlusToStart,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: palette.inkMuted),
              ),
            ],
          ),
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off_rounded,
              size: 56,
              color: palette.inkMuted.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 14),
            Text(
              l10n.noResultsFound,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: palette.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _searchQuery.trim().isEmpty
                  ? l10n.tapPlusToStart
                  : l10n.noResultsFoundSubtitle(_searchQuery),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: palette.inkMuted),
            ),
            if (_searchQuery.trim().isNotEmpty) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
                icon: const Icon(Icons.clear, size: 16),
                label: Text(l10n.clearSearch),
                style: OutlinedButton.styleFrom(
                  foregroundColor: palette.ink,
                  side: BorderSide(color: palette.actionButtonBorder),
                  shape: const StadiumBorder(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    // Set di icone scelto dall'utente (linea/tonde/nette).
    final AppIcons icons = context.watch<ThemeController>().icons;
    final l10n = context.l10n;
    final Brightness brightness = _effectiveBrightness(context);
    final BotanicalPalette palette = BotanicalPalette.forBrightness(brightness);
    final ThemeData libraryTheme = palette.toThemeData();
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isWide = screenWidth >= 600;
    final bool isCompactBar = screenWidth < 450;

    final bool isSectionView = _showSectionList;
    final bool isHomeView = !_showSectionList;

    final selectedKey = ArchivedSections.normalizeKey(selectedTag);
    final baseFiltered = selectedTag == 'Tutti'
        ? recentFiles
        : recentFiles.where((f) {
            final rawTag = f['tag'];
            if (rawTag is! String) return false;
            return ArchivedSections.normalizeKey(rawTag) == selectedKey;
          }).toList();
    final query = _searchQuery.trim().toLowerCase();
    final filteredFiles = query.isEmpty
        ? baseFiltered
        : baseFiltered.where((f) {
            final name = (f['name'] as String? ?? '').toLowerCase();
            final tag = (f['tag'] as String? ?? '').toLowerCase();
            return name.contains(query) || tag.contains(query);
          }).toList();

    return Theme(
      data: libraryTheme,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Scaffold(
        backgroundColor: palette.background,
        // --- 1. APPBAR ---
        appBar: AppBar(
          backgroundColor: palette.background,
          foregroundColor: palette.ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleSpacing: isHomeView ? null : (isCompactBar ? 0 : 4),
          shape: isSectionView
              ? Border(bottom: BorderSide(color: palette.divider))
              : const Border(),
          leading: isHomeView
              ? null
              : IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: l10n.backToSections,
                  onPressed: _returnToHome,
                ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                AppBrand.logo,
                width: isSectionView ? (isWide ? 32 : 28) : 32,
                height: isSectionView ? (isWide ? 32 : 28) : 32,
                cacheWidth: 96,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  AppBrand.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: isSectionView
                        ? FontWeight.w500
                        : FontWeight.bold,
                    fontSize: isSectionView ? (isWide ? 21 : 18) : null,
                    letterSpacing: isSectionView ? -0.1 : 0.3,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          ),
          centerTitle: false,
          actions: [
            if (AppFeatures.plugins)
              if (context.watch<PluginController?>()
                  case final PluginController plugins)
                IconButton(
                  tooltip: l10n.pluginsTooltip,
                  icon: const Icon(Icons.extension_outlined),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PluginManagerPage(plugins: plugins),
                    ),
                  ),
                ),
            IconButton(
              icon: Icon(_showSearch ? Icons.close : icons.search),
              tooltip: _showSearch ? l10n.close : l10n.searchNotes,
              onPressed: () {
                if (isHomeView) {
                  clearAppSnackBars(ScaffoldMessenger.maybeOf(context));
                  setState(() {
                    selectedTag = 'Tutti';
                    _showSectionList = true;
                    _showSearch = true;
                    _searchOpenedFromHome = true;
                    _searchQuery = '';
                    _searchController.clear();
                  });
                } else if (_showSearch && _searchOpenedFromHome) {
                  _returnToHome();
                } else {
                  setState(() {
                    _showSearch = !_showSearch;
                    if (!_showSearch) {
                      _searchQuery = '';
                      _searchController.clear();
                    }
                  });
                }
              },
            ),
            if (isSectionView)
              _buildOpenFileAppBarButton(
                palette: palette,
                l10n: l10n,
                compact: isCompactBar,
              ),
            // --- COLLEGAMENTO AL TASTO IMPOSTAZIONI ---
            IconButton(
              icon: Icon(icons.settings),
              tooltip: l10n.settings,
              onPressed:
                  _showSettingsDialog, // Apre il menu di personalizzazione!
            ),
          ],
        ),

        // --- 2. DRAWER (Il menù laterale) ---
        drawer: Drawer(
          backgroundColor: palette.surface,
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              DrawerHeader(
                decoration: BoxDecoration(
                  color: palette.surface,
                  border: Border(bottom: BorderSide(color: palette.divider)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Image.asset(
                      AppBrand.logo,
                      width: 56,
                      height: 56,
                      cacheWidth: 168,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      AppBrand.name,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: palette.ink,
                      ),
                    ),
                  ],
                ),
              ),
              ListTile(
                key: const ValueKey('drawer-archive'),
                leading: Icon(Icons.archive_outlined, color: palette.ink),
                title: Text(
                  l10n.archive,
                  style: TextStyle(color: palette.ink),
                ),
                subtitle: Text(
                  l10n.archiveSubtitle,
                  style: TextStyle(color: palette.inkMuted),
                ),
                trailing: _archivedSections.isEmpty
                    ? null
                    : Text(
                        '${_archivedSections.length}',
                        style: TextStyle(
                          color: palette.inkMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                onTap: () {
                  Navigator.pop(context);
                  unawaited(_openArchivePage());
                },
              ),
              if (recoveryFiles.isNotEmpty)
                ListTile(
                  key: const ValueKey('drawer-recovery-copies'),
                  leading: Icon(Icons.restore, color: palette.accent),
                  title: Text(
                    recoveryCopiesTitle(l10n),
                    style: TextStyle(color: palette.ink),
                  ),
                  subtitle: Text(
                    l10n.restoreAutoCopySubtitle,
                    style: TextStyle(color: palette.inkMuted),
                  ),
                  trailing: Text(
                    '${recoveryFiles.length}',
                    style: TextStyle(
                      color: palette.inkMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_openRecoveryCopiesDialog(palette));
                  },
                ),
              ListTile(
                leading: Icon(icons.info, color: palette.ink),
                title: Text(
                  l10n.appInfoTitle,
                  style: TextStyle(color: palette.ink),
                ),
                onTap: () {
                  Navigator.pop(context);
                  showTenerumiAppInfo(context);
                },
              ),
            ],
          ),
        ),

        // --- 3. BODY ---
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isSectionView) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isWide ? 24 : 18,
                  isWide ? 20 : 14,
                  isWide ? 24 : 18,
                  isWide ? 14 : 10,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        selectedTag == 'Tutti' ? l10n.allNotes : selectedTag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'serif',
                          fontFamilyFallback: const [
                            'Georgia',
                            'Palatino',
                            'Times New Roman',
                          ],
                          fontSize: isWide ? 36 : 28,
                          fontWeight: FontWeight.w400,
                          letterSpacing: -0.4,
                          height: 1.15,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      l10n.notesCount(filteredFiles.length),
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: isWide ? 16 : 14,
                        fontWeight: FontWeight.w400,
                        color: palette.inkMuted,
                      ),
                    ),
                    if (recoveryFiles.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        key: const ValueKey('section-recovery-copies'),
                        tooltip: recoveryCopiesTitle(l10n),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        onPressed: () =>
                            unawaited(_openRecoveryCopiesDialog(palette)),
                        icon: Badge.count(
                          count: recoveryFiles.length,
                          backgroundColor: palette.accent,
                          textColor: palette.fabForeground,
                          child: Icon(
                            Icons.restore,
                            size: 19,
                            color: palette.inkMuted,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: palette.divider),
              if (_showSearch)
                _buildSearchBar(palette: palette, l10n: l10n, icons: icons),
            ] else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: TextButton.icon(
                        key: const ValueKey('home-all-notes'),
                        onPressed: () => _openSection('Tutti'),
                        icon: const Icon(
                          Icons.format_list_bulleted_rounded,
                          size: 18,
                        ),
                        label: Text(
                          l10n.allNotes,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: palette.accent,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: TextButton.icon(
                        key: const ValueKey('home-open-file'),
                        onPressed: _openingFile ? null : _openDeviceFile,
                        icon: const Icon(Icons.folder_open_outlined, size: 18),
                        label: Text(
                          l10n.openFile,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: palette.accent,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (CriticalData.warnings.isNotEmpty)
              MaterialBanner(
                backgroundColor: palette.surface,
                content: Text(
                  CriticalData.warnings.join('\n'),
                  style: TextStyle(color: palette.ink),
                ),
                actions: [
                  TextButton(
                    onPressed: () =>
                        setState(() => CriticalData.warnings.clear()),
                    child: Text(l10n.understood),
                  ),
                ],
              ),
            if (audioRecoveries.isNotEmpty)
              ListTile(
                tileColor: palette.surface,
                leading: Icon(Icons.mic, color: palette.accent),
                title: Text(
                  l10n.audioToRecoverTitle(audioRecoveries.length),
                  style: TextStyle(color: palette.ink),
                ),
                subtitle: Text(
                  l10n.audioToRecoverSubtitle,
                  style: TextStyle(color: palette.inkMuted),
                ),
                onTap: () async {
                  final entry = await showDialog<Map<String, dynamic>>(
                    context: context,
                    builder: (context) => SimpleDialog(
                      title: Text(l10n.recoverAudio),
                      children: [
                        for (final e in audioRecoveries)
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(context, e),
                            child: Text(
                              '${e['count']} segmenti — ${e['noteId']}',
                            ),
                          ),
                      ],
                    ),
                  );
                  if (entry == null || !mounted) return;
                  final file = XppFile.empty(title: l10n.recoveredAudioTitle)
                    ..localId = entry['noteId'] as String;
                  _openFile(file);
                },
              ),
            if (isHomeView)
              Expanded(
                child: (_tagsLoaded && _archivedLoaded)
                    ? SectionVine(
                        sections: _homeSections,
                        fileCounts: _computeSectionFileCounts(),
                        addedSection: _addedSection,
                        addLabel: l10n.newSection,
                        archivingSection: _archivingSection,
                        onArchiveAnimationEnd: _onArchiveAnimationEnd,
                        onSectionLongPress: _showSectionActions,
                        onAdd: () async {
                          if (_sectionActionInFlight ||
                              _archivingSection != null) {
                            return;
                          }
                          await _createTag(context, isSection: true);
                        },
                        onSelect: (tag) {
                          if (_archivingSection != null &&
                              ArchivedSections.normalizeKey(tag) ==
                                  ArchivedSections.normalizeKey(
                                    _archivingSection!,
                                  )) {
                            return;
                          }
                          _openSection(tag);
                        },
                      )
                    : ColoredBox(color: palette.background),
              )
            else
              Expanded(
                child: SectionNotesList(
                  entries: filteredFiles
                      .map(
                        (fileData) => fileData is Map<String, dynamic>
                            ? fileData
                            : Map<String, dynamic>.from(fileData as Map),
                      )
                      .toList(growable: false),
                  fallbackIcon: icons.file,
                  metadataActiveListenable: _metadataActive,
                  openingEntryKey: _openingEntryKey,
                  onTapEntry: _openRecentEntry,
                  onLongPressEntry: _showNoteActions,
                  emptyState: _buildEmptyState(
                    palette: palette,
                    l10n: l10n,
                    icons: icons,
                  ),
                ),
              ),
          ],
        ),
        floatingActionButton: isSectionView
            ? FloatingActionButton.extended(
                onPressed: _showNewNoteDialog,
                backgroundColor: palette.fabBackground,
                foregroundColor: palette.fabForeground,
                elevation: 2,
                highlightElevation: 4,
                shape: const StadiumBorder(),
                icon: Icon(icons.add),
                label: Text(l10n.newNoteFab),
              )
            : FloatingActionButton.extended(
                onPressed: _showNewNoteDialog,
                backgroundColor: palette.fabBackground,
                foregroundColor: palette.fabForeground,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                icon: Icon(icons.add),
                label: Text(l10n.newNoteFab),
              ),
          ),
        ],
      ),
    );
  }
}

/// Modello di pagina selezionabile nel dialogo "Nuovo Appunto".
class _NoteTemplate {
  final String name;
  final XppBackground Function(XppPageSize size) builder;
  const _NoteTemplate(this.name, this.builder);
}

enum _PendingSectionRemovalKind { archive, delete }
