import 'package:flutter/material.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_library_card.dart';
import 'package:xournalpp/widgets/section_notes_list.dart';

/// Dedicated browsable screen for archived sections.
///
/// Users can inspect notes inside each archived section, open notes directly,
/// restore sections back to the home vine, or permanently delete a section
/// entry while keeping every document file intact in "All notes".
class ArchivedSectionsPage extends StatefulWidget {
  const ArchivedSectionsPage({
    super.key,
    required this.archivedSections,
    required this.recentFiles,
    required this.fallbackIcon,
    required this.onRestoreSection,
    required this.onDeleteSection,
    required this.onOpenNote,
    this.onNoteLongPress,
    this.onRefresh,
    this.followSystemBrightness = false,
  });

  final List<String> archivedSections;
  final List<Map<String, dynamic>> recentFiles;
  final IconData fallbackIcon;
  final Future<void> Function(String sectionName) onRestoreSection;
  final Future<bool> Function(String sectionName, int noteCount)
  onDeleteSection;
  final Future<void> Function(Map<String, dynamic> entry) onOpenNote;
  final Future<void> Function(Map<String, dynamic> entry)? onNoteLongPress;
  final Future<
    ({List<String> archivedSections, List<Map<String, dynamic>> recentFiles})
  >
  Function()?
  onRefresh;
  final bool followSystemBrightness;

  @override
  State<ArchivedSectionsPage> createState() => _ArchivedSectionsPageState();
}

class _ArchivedSectionsPageState extends State<ArchivedSectionsPage> {
  late List<String> _sections = List<String>.of(widget.archivedSections);
  late List<Map<String, dynamic>> _files = List<Map<String, dynamic>>.of(
    widget.recentFiles,
  );
  final Set<String> _expandedKeys = <String>{};
  final Set<String> _busyKeys = <String>{};

  Brightness _effectiveBrightness(BuildContext context) =>
      widget.followSystemBrightness
      ? MediaQuery.platformBrightnessOf(context)
      : Theme.of(context).brightness;

  List<Map<String, dynamic>> _notesForSection(String sectionName) {
    final key = ArchivedSections.normalizeKey(sectionName);
    final matches = _files.where((entry) {
      final rawTag = entry['tag'];
      if (rawTag is! String) return false;
      return ArchivedSections.normalizeKey(rawTag) == key;
    }).toList();
    return sortSectionNotesByModifiedDesc(matches);
  }

  void _toggleExpanded(String sectionName) {
    final key = ArchivedSections.normalizeKey(sectionName);
    setState(() {
      if (_expandedKeys.contains(key)) {
        _expandedKeys.remove(key);
      } else {
        _expandedKeys.add(key);
      }
    });
  }

  Future<void> _restore(String sectionName) async {
    final key = ArchivedSections.normalizeKey(sectionName);
    if (_busyKeys.contains(key)) return;
    final l10n = context.l10n;
    setState(() => _busyKeys.add(key));
    try {
      await widget.onRestoreSection(sectionName);
      if (!mounted) return;
      setState(() {
        _sections.removeWhere(
          (item) => ArchivedSections.normalizeKey(item) == key,
        );
        _expandedKeys.remove(key);
        _busyKeys.remove(key);
      });
      showAppSnackBar(
        context,
        content: Text(l10n.sectionRestoredNamed(sectionName)),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyKeys.remove(key));
      showAppSnackBar(
        context,
        content: Text(l10n.sectionRestoreFailed),
        isError: true,
      );
    }
  }

  Future<void> _delete(String sectionName, int noteCount) async {
    final key = ArchivedSections.normalizeKey(sectionName);
    if (_busyKeys.contains(key)) return;
    final l10n = context.l10n;
    setState(() => _busyKeys.add(key));
    try {
      final deleted = await widget.onDeleteSection(sectionName, noteCount);
      if (!mounted) return;
      setState(() {
        if (deleted) {
          _sections.removeWhere(
            (item) => ArchivedSections.normalizeKey(item) == key,
          );
          _expandedKeys.remove(key);
        }
        _busyKeys.remove(key);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyKeys.remove(key));
      showAppSnackBar(
        context,
        content: Text(l10n.sectionDeleteFailed),
        isError: true,
      );
    }
  }

  Widget _buildEmptyState(BotanicalPalette palette, AppLocalizations l10n) {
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
                Icons.archive_outlined,
                size: 38,
                color: palette.accent.withValues(alpha: 0.85),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              l10n.archivedSectionsEmptyTitle,
              key: const ValueKey('archive-empty-title'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.2,
                color: palette.ink,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Text(
                l10n.archivedSectionsEmptySubtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: palette.inkMuted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoteRow(
    Map<String, dynamic> entry,
    BotanicalPalette palette,
    AppLocalizations l10n,
  ) {
    final title = entry['name'] as String? ?? l10n.untitledDocument;
    final date = formatSectionNoteShortDate(entry);
    final preview = entry['preview'] is String ? entry['preview'] as String : null;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: SizedBox(
        width: 38,
        height: 46,
        child: DocumentPreviewImage(
          encoded: preview,
          fallbackIcon: widget.fallbackIcon,
          fit: BoxFit.cover,
        ),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: palette.ink, fontWeight: FontWeight.w500),
      ),
      subtitle: date == null
          ? null
          : Text(
              date,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: palette.inkMuted),
            ),
      trailing: Icon(Icons.chevron_right, color: palette.inkMuted, size: 20),
      onTap: () => widget.onOpenNote(entry),
      onLongPress: widget.onNoteLongPress == null
          ? null
          : () async {
              await widget.onNoteLongPress!(entry);
              final refresh = widget.onRefresh;
              if (refresh != null && mounted) {
                final updated = await refresh();
                if (!mounted) return;
                setState(() {
                  _sections = List<String>.of(updated.archivedSections);
                  _files = List<Map<String, dynamic>>.of(updated.recentFiles);
                });
              }
            },
    );
  }

  Widget _buildSectionCard({
    required String sectionName,
    required BotanicalPalette palette,
    required AppLocalizations l10n,
    required bool disableAnimations,
  }) {
    final key = ArchivedSections.normalizeKey(sectionName);
    final notes = _notesForSection(sectionName);
    final expanded = _expandedKeys.contains(key);
    final busy = _busyKeys.contains(key);

    final Widget details = expanded
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(height: 1, color: palette.divider),
              if (notes.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Text(
                    l10n.archivedSectionEmptyNotes,
                    style: TextStyle(fontSize: 13, color: palette.inkMuted),
                  ),
                )
              else
                for (var i = 0; i < notes.length; i++) ...[
                  _buildNoteRow(notes[i], palette, l10n),
                  if (i < notes.length - 1)
                    Divider(height: 1, indent: 68, color: palette.divider),
                ],
            ],
          )
        : const SizedBox.shrink();

    return Card(
      key: ValueKey('archived-section-$sectionName'),
      color: palette.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: busy ? null : () => _toggleExpanded(sectionName),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: palette.chipSelectedBg,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.eco_outlined,
                      size: 20,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          sectionName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.notesCount(notes.length),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    key: ValueKey('restore-section-$sectionName'),
                    onPressed: busy ? null : () => _restore(sectionName),
                    icon: const Icon(Icons.unarchive_outlined, size: 18),
                    label: Text(l10n.restoreSection),
                    style: TextButton.styleFrom(
                      foregroundColor: palette.accent,
                    ),
                  ),
                  IconButton(
                    key: ValueKey('delete-archived-section-$sectionName'),
                    tooltip: l10n.deleteSectionAction,
                    onPressed:
                        busy ? null : () => _delete(sectionName, notes.length),
                    icon: Icon(
                      Icons.delete_outline,
                      color: palette.inkMuted,
                      size: 20,
                    ),
                  ),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: palette.inkMuted,
                  ),
                ],
              ),
            ),
          ),
          if (disableAnimations)
            details
          else
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: details,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final brightness = _effectiveBrightness(context);
    final palette = BotanicalPalette.forBrightness(brightness);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    return Theme(
      data: palette.toThemeData(),
      child: Scaffold(
        backgroundColor: palette.background,
        appBar: AppBar(
          backgroundColor: palette.background,
          foregroundColor: palette.ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          shape: Border(bottom: BorderSide(color: palette.divider)),
          title: Text(
            l10n.archive,
            style: TextStyle(
              color: palette.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        body: _sections.isEmpty
            ? _buildEmptyState(palette, l10n)
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                itemCount: _sections.length + 1,
                separatorBuilder: (_, index) =>
                    SizedBox(height: index == 0 ? 14 : 10),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        l10n.notesStayInAllNotes,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: palette.inkMuted,
                        ),
                      ),
                    );
                  }
                  return _buildSectionCard(
                    sectionName: _sections[index - 1],
                    palette: palette,
                    l10n: l10n,
                    disableAnimations: disableAnimations,
                  );
                },
              ),
      ),
    );
  }
}
