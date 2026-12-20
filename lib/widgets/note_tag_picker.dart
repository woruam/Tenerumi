import 'package:flutter/material.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/src/archived_sections.dart';
import 'package:xournalpp/src/note_tags.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';

class NoteTagPicker extends StatelessWidget {
  const NoteTagPicker({
    super.key,
    required this.tags,
    required this.value,
    required this.onChanged,
    required this.onCreate,
    this.hintText,
    this.helperText,
  });

  final List<String> tags;
  final String? value;
  final ValueChanged<String> onChanged;
  final VoidCallback onCreate;
  final String? hintText;
  final String? helperText;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final uniqueTags = <String>[];
    final seen = <String>{};
    for (final tag in tags) {
      if (tag.isNotEmpty && seen.add(tag)) {
        uniqueTags.add(tag);
      }
    }
    final String? safeValue =
        (value != null && uniqueTags.contains(value)) ? value : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (uniqueTags.isEmpty)
          Container(
            key: const ValueKey('note-tag-empty'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.noSectionsAvailable,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (helperText != null && helperText!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    helperText!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          )
        else
          DropdownButtonFormField<String>(
            key: ValueKey('note-tag-${safeValue ?? 'none'}'),
            initialValue: safeValue,
            isExpanded: true,
            hint: hintText == null
                ? null
                : Text(hintText!, maxLines: 1, overflow: TextOverflow.ellipsis),
            decoration: InputDecoration(
              labelText: 'Tag',
              helperText: helperText,
              helperMaxLines: 2,
            ),
            items: uniqueTags
                .map(
                  (tag) => DropdownMenuItem(
                    value: tag,
                    child: Text(
                      tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: (tag) {
              if (tag != null) onChanged(tag);
            },
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add),
            label: const Text('Crea tag'),
          ),
        ),
      ],
    );
  }
}

Future<String?> showCreateNoteTagDialog(
  BuildContext context, {
  bool isSection = false,
  Brightness? brightness,
  Iterable<String> existingSections = const [],
  Iterable<String> archivedSections = const [],
  Future<String> Function(String archivedName)? onRestoreArchived,
  Future<String> Function(String name)? onCreateTag,
}) async {
  final l10n = context.l10n;
  final effectiveBrightness = brightness ?? Theme.of(context).brightness;
  final controller = TextEditingController();
  String? error;
  String? archivedConflict;
  var saving = false;
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, update) {
        final dialog = AlertDialog(
          title: Text(isSection ? l10n.newSection : 'Crea tag'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 40,
                onChanged: (_) {
                  if (archivedConflict != null || error != null) {
                    update(() {
                      archivedConflict = null;
                      error = null;
                    });
                  }
                },
                decoration: InputDecoration(
                  labelText: isSection ? l10n.sectionNameLabel : 'Nome del tag',
                  hintText: isSection ? l10n.sectionNameHint : 'Es. Università',
                  errorText: error,
                  errorMaxLines: 2,
                ),
              ),
              if (archivedConflict != null && onRestoreArchived != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('create-tag-restore-archived'),
                    onPressed: saving
                        ? null
                        : () async {
                            final nameToRestore = archivedConflict!;
                            update(() {
                              saving = true;
                              error = null;
                            });
                            try {
                              final restored = await onRestoreArchived(
                                nameToRestore,
                              );
                              if (dialogContext.mounted) {
                                Navigator.pop(dialogContext, restored);
                              }
                            } catch (_) {
                              if (dialogContext.mounted) {
                                update(() {
                                  saving = false;
                                  error = l10n.sectionRestoreFailed;
                                });
                              }
                            }
                          },
                    icon: const Icon(Icons.unarchive_outlined, size: 18),
                    label: Text(l10n.restoreSection),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(dialogContext),
              child: Text(isSection ? l10n.cancel : 'Annulla'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final normalized = NoteTags.normalize(controller.text);
                      if (normalized.isEmpty ||
                          normalized.length > 40 ||
                          normalized.toLowerCase() == 'tutti') {
                        update(() {
                          error = l10n.sectionNameInvalid;
                          archivedConflict = null;
                        });
                        return;
                      }
                      final archivedMatch = ArchivedSections.findMatch(
                        archivedSections,
                        normalized,
                      );
                      if (archivedMatch != null) {
                        update(() {
                          archivedConflict = archivedMatch;
                          error = l10n.sectionAlreadyArchived(archivedMatch);
                        });
                        return;
                      }
                      if (isSection &&
                          ArchivedSections.contains(
                            existingSections,
                            normalized,
                          )) {
                        update(() {
                          archivedConflict = null;
                          error = l10n.sectionAlreadyExists;
                        });
                        return;
                      }
                      update(() {
                        saving = true;
                        error = null;
                        archivedConflict = null;
                      });
                      try {
                        final tag = onCreateTag != null
                            ? await onCreateTag(normalized)
                            : await NoteTags.create(normalized);
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, tag);
                        }
                      } catch (failure) {
                        if (dialogContext.mounted) {
                          update(() {
                            saving = false;
                            error = failure is FormatException
                                ? (isSection
                                      ? l10n.sectionNameInvalid
                                      : failure.message)
                                : (isSection
                                      ? l10n.sectionSaveFailed
                                      : 'Impossibile salvare il tag');
                          });
                        }
                      }
                    },
              child: Text(isSection ? l10n.create : 'Crea'),
            ),
          ],
        );
        if (!isSection) return dialog;
        final palette = BotanicalPalette.forBrightness(effectiveBrightness);
        return Theme(data: palette.toThemeData(), child: dialog);
      },
    ),
  );
  // The closing route still uses the controller during its exit transition.
  WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  return result;
}
