import 'package:flutter/material.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_library_card.dart';

/// Displays local autosave recovery copies in a modal dialog so users can
/// restore or delete them without occupying a persistent banner inside sections.
///
/// Returns the selected entry when the user chooses to restore it, or `null`
/// when the dialog is dismissed.
Future<Map<String, dynamic>?> showRecoveryCopiesDialog(
  BuildContext context, {
  required List<Map<String, dynamic>> entries,
  required BotanicalPalette palette,
  required Future<void> Function(Map<String, dynamic> entry) onDelete,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (dialogContext) => Theme(
      data: palette.toThemeData(),
      child: RecoveryCopiesDialog(
        entries: entries,
        palette: palette,
        onDelete: onDelete,
      ),
    ),
  );
}

String recoveryCopiesTitle(AppLocalizations l10n) =>
    l10n.isItalian ? 'Copie di recupero' : 'Recovery copies';

String _recoveryDateLabel(Map<String, dynamic> entry) {
  final raw = entry['modifiedAt'] ??
      (entry['time'] is int
          ? DateTime.fromMillisecondsSinceEpoch(
              entry['time'] as int,
              isUtc: true,
            ).toIso8601String()
          : null);
  return documentModifiedLabel(raw);
}

class RecoveryCopiesDialog extends StatefulWidget {
  const RecoveryCopiesDialog({
    super.key,
    required this.entries,
    required this.palette,
    required this.onDelete,
  });

  final List<Map<String, dynamic>> entries;
  final BotanicalPalette palette;
  final Future<void> Function(Map<String, dynamic> entry) onDelete;

  @override
  State<RecoveryCopiesDialog> createState() => _RecoveryCopiesDialogState();
}

class _RecoveryCopiesDialogState extends State<RecoveryCopiesDialog> {
  late final List<Map<String, dynamic>> _entries = List.of(widget.entries);
  bool _deleting = false;

  Future<void> _confirmDelete(Map<String, dynamic> entry) async {
    if (_deleting) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (confirmContext) => AlertDialog(
        backgroundColor: widget.palette.surface,
        title: Text(
          l10n.deleteRecoveryCopy,
          style: TextStyle(color: widget.palette.ink),
        ),
        content: Text(
          l10n.deleteRecoveryCopyConfirm,
          style: TextStyle(color: widget.palette.inkMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(confirmContext, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(confirmContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      await widget.onDelete(entry);
      if (!mounted) return;
      setState(() {
        _entries.remove(entry);
        _deleting = false;
      });
      if (_entries.isEmpty) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _deleting = false);
      showAppSnackBar(
        context,
        content: Text(l10n.recoveryFailed(error)),
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = widget.palette;

    return AlertDialog(
      backgroundColor: palette.surface,
      title: Text(
        recoveryCopiesTitle(l10n),
        style: TextStyle(color: palette.ink, fontWeight: FontWeight.w600),
      ),
      content: SizedBox(
        width: 400,
        child: _entries.isEmpty
            ? Text(
                l10n.noDocumentsHere,
                style: TextStyle(color: palette.inkMuted),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _entries.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: palette.divider),
                  itemBuilder: (context, index) {
                    final entry = _entries[index];
                    final title =
                        entry['title'] as String? ?? l10n.untitledDocument;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      leading: SizedBox(
                        width: 42,
                        height: 54,
                        child: DocumentPreviewImage(
                          encoded: entry['preview'] is String
                              ? entry['preview'] as String
                              : null,
                          fallbackIcon: Icons.restore,
                        ),
                      ),
                      title: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.ink),
                      ),
                      subtitle: Text(
                        '${l10n.restoreAutoCopySubtitle}\n${_recoveryDateLabel(entry)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.inkMuted,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: _deleting
                          ? null
                          : () => Navigator.pop(context, entry),
                      trailing: IconButton(
                        key: ValueKey(
                          'delete-recovery-${entry['key'] ?? index}',
                        ),
                        tooltip: l10n.deleteRecoveryCopy,
                        icon: Icon(
                          Icons.delete_outline,
                          color: palette.inkMuted,
                        ),
                        onPressed: _deleting
                            ? null
                            : () => _confirmDelete(entry),
                      ),
                    );
                  },
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _deleting ? null : () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
