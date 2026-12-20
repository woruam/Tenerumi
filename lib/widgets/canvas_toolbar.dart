import 'dart:async';
import 'stylus_menu_settings.dart';
import 'delete_page_dialog.dart';
import 'note_audio_panel.dart';
import 'note_flashcards_panel.dart';

import 'package:xournalpp/widgets/app_snack_bar.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';

import 'dart:ui';

import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';
import 'package:xournalpp/src/editing_tool.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/plugins/plugin_controller.dart';
import 'package:xournalpp/src/app_features.dart';
import 'package:xournalpp/plugins/plugin_manager_page.dart';

import 'layers_panel.dart';
import 'add_page_button.dart';
import 'pomodoro_progress_icon.dart';
import 'expand_page_dialog.dart';
import 'in_app_browser_dialog.dart';

class CanvasToolbar extends StatelessWidget implements PreferredSizeWidget {
  final GlobalKey penKey;
  final GlobalKey highlighterKey;
  final GlobalKey shapeKey;
  final GlobalKey eraserKey;
  final VoidCallback onPenTap;
  final VoidCallback onHighlighterTap;
  final VoidCallback onShapeTap;
  final VoidCallback onEraserTap;
  final VoidCallback onImportPdf;
  final Function(EditingTool) onToolSelect;
  final VoidCallback onPomodoroTap;
  final bool pomodoroActive;
  final ValueNotifier<double>? pomodoroProgress;
  final VoidCallback? onOpenFile;
  final VoidCallback? onNavigationTap;
  final bool openingFile;

  static const double toolbarHeight = 64.0;
  static const double toolbarMargin = 8.0;
  static const double toolIslandHeight = toolbarHeight - toolbarMargin * 2;

  const CanvasToolbar({
    Key? key,
    required this.penKey,
    required this.highlighterKey,
    required this.shapeKey,
    required this.eraserKey,
    required this.onPenTap,
    required this.onHighlighterTap,
    required this.onShapeTap,
    required this.onEraserTap,
    required this.onImportPdf,
    required this.onToolSelect,
    required this.onPomodoroTap,
    this.pomodoroActive = false,
    this.pomodoroProgress,
    this.onOpenFile,
    this.onNavigationTap,
    this.openingFile = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<CanvasController>();
    final stylusTool = ctrl.toolData[PointerDeviceKind.stylus];
    // Set di icone scelto dall'utente nelle impostazioni (outlined/rounded/sharp).
    final AppIcons icons = context.watch<ThemeController>().icons;
    final plugins = AppFeatures.plugins
        ? context.watch<PluginController?>()
        : null;
    final palette = BotanicalPalette.of(context);
    final bool pureBlack =
        palette.isDark &&
        (context.watch<ThemeController?>()?.pureBlack ?? false);
    final Color barBg = pureBlack ? Colors.black : palette.background;
    final String autosaveStatus = _autosaveStatusText(ctrl);
    final bool hasAutosaveAlert = ctrl.autosaveError != null;
    final bool isAutosaving = ctrl.autosaving;
    final String menuTooltip = hasAutosaveAlert
        ? 'Altre azioni · Autosalvataggio fallito'
        : isAutosaving
        ? 'Altre azioni · Autosalvataggio in corso'
        : 'Altre azioni e impostazioni documento';

    return AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: toolbarHeight,
      titleSpacing: 0,
      elevation: 0,
      backgroundColor: Colors.transparent,
      foregroundColor: palette.ink,
      iconTheme: IconThemeData(color: palette.ink),
      actions: [
        if (AppFeatures.plugins && plugins != null)
          IconButton(
            key: const ValueKey('plugin-manager'),
            tooltip: 'Plugin',
            icon: const Icon(Icons.extension_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    PluginManagerPage(plugins: plugins, canvas: ctrl),
              ),
            ),
          ),
        PopupMenuButton<String>(
          key: const ValueKey('document-settings'),
          tooltip: menuTooltip,
          position: PopupMenuPosition.under,
          constraints: const BoxConstraints(minWidth: 264, maxWidth: 340),
          icon: Semantics(
            label: hasAutosaveAlert || isAutosaving
                ? '$menuTooltip. $autosaveStatus'
                : menuTooltip,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.more_vert),
                if (hasAutosaveAlert || isAutosaving)
                  Positioned(
                    top: -1,
                    right: -1,
                    child: Container(
                      key: const ValueKey('document-menu-status-dot'),
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: hasAutosaveAlert
                            ? Theme.of(context).colorScheme.error
                            : palette.accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: barBg, width: 1.5),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          onSelected: (action) {
            if (action == 'layers') {
              final openLayers = onNavigationTap;
              if (openLayers != null) {
                openLayers();
              } else {
                showLayersPanel(context, ctrl);
              }
            } else if (action == 'autosave') {
              unawaited(_triggerAutosave(context, ctrl));
            } else if (action == 'save') {
              ctrl.saveFile(context);
            } else if (action == 'save-xopp') {
              ctrl.exportToXopp(context);
            } else if (action == 'export-pdf') {
              ctrl.exportToPdf(context);
            } else if (action == 'delete-page') {
              requestDeleteCurrentPage(context, ctrl);
            } else if (action == 'open') {
              onOpenFile?.call();
            } else if (action == 'stylus-menu') {
              showStylusMenuSettings(context, context.read<ThemeController>());
            } else if (action == 'expand-page') {
              showExpandPageDialog(context, ctrl);
            } else if (action == 'web-browser') {
              showInAppBrowserDialog(context);
            }
          },
          itemBuilder: (_) {
            final bool canOpenLayers =
                ctrl.file?.pages?.isNotEmpty == true && !ctrl.savingFile;
            final bool canExpandPage = ctrl.file?.pages?.isNotEmpty == true;
            final bool canOpenFile = onOpenFile != null && !openingFile;
            final Color autosaveColor = hasAutosaveAlert
                ? Theme.of(context).colorScheme.error
                : isAutosaving
                ? palette.accent
                : palette.inkMuted;
            final IconData autosaveIcon = hasAutosaveAlert
                ? Icons.error_outline
                : isAutosaving
                ? Icons.sync
                : Icons.cloud_done_outlined;
            return [
              PopupMenuItem<String>(
                key: const ValueKey('layers-manager'),
                value: 'layers',
                enabled: canOpenLayers,
                child: ListTile(
                  enabled: canOpenLayers,
                  leading: const Icon(Icons.layers_outlined),
                  title: const Text('Livelli'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                key: const ValueKey('autosave-status'),
                value: 'autosave',
                child: ListTile(
                  leading: Icon(autosaveIcon, color: autosaveColor),
                  title: const Text('Autosalvataggio'),
                  subtitle: Text(
                    autosaveStatus,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: autosaveColor, fontSize: 12),
                  ),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem<String>(
                value: 'stylus-menu',
                child: ListTile(
                  leading: Icon(Icons.touch_app_outlined),
                  title: Text('Menù circolare della penna'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                value: 'expand-page',
                enabled: canExpandPage,
                child: ListTile(
                  enabled: canExpandPage,
                  leading: const Icon(Icons.aspect_ratio_outlined),
                  title: const Text('Espandi pagina (destra / basso)'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              const PopupMenuItem<String>(
                value: 'web-browser',
                child: ListTile(
                  leading: Icon(Icons.travel_explore_outlined),
                  title: Text('Cerca sul Web / Browser'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                value: 'delete-page',
                enabled: ctrl.canDeletePage,
                child: ListTile(
                  enabled: ctrl.canDeletePage,
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Elimina pagina corrente'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem<String>(
                value: 'save',
                enabled: !ctrl.savingFile,
                child: ListTile(
                  enabled: !ctrl.savingFile,
                  leading: const Icon(Icons.save_outlined),
                  title: const Text('Salva'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                value: 'save-xopp',
                enabled: !ctrl.savingFile,
                child: ListTile(
                  enabled: !ctrl.savingFile,
                  leading: const Icon(Icons.save_as_outlined),
                  title: const Text('Salva come XOPP'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                value: 'export-pdf',
                enabled: !ctrl.savingFile,
                child: ListTile(
                  enabled: !ctrl.savingFile,
                  leading: const Icon(Icons.picture_as_pdf_outlined),
                  title: const Text('Esporta PDF'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
              PopupMenuItem<String>(
                value: 'open',
                enabled: canOpenFile,
                child: ListTile(
                  enabled: canOpenFile,
                  leading: const Icon(Icons.folder_open_outlined),
                  title: const Text('Apri file'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                ),
              ),
            ];
          },
        ),
        const SizedBox(width: toolbarMargin),
      ],
      flexibleSpace: ClipRect(
        child: Container(
          decoration: BoxDecoration(
            color: barBg,
            border: Border(
              bottom: BorderSide(color: palette.divider, width: 1),
            ),
          ),
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.bottomRight,
              child: CustomPaint(
                size: const Size(120, toolbarHeight),
                painter: _ToolbarBotanicalAccentPainter(palette: palette),
              ),
            ),
          ),
        ),
      ),
      title: Padding(
        padding: const EdgeInsets.symmetric(horizontal: toolbarMargin),
        child: SingleChildScrollView(
          key: const ValueKey('toolbar-scroll-area'),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: toolbarMargin),
          child: Row(
          children: [
            // --- ISOLA 1: STORIA & AUDIO ---
            _ToolIsland(
              key: const ValueKey('toolbar-island-history'),
              color: palette.surface,
              borderColor: palette.border,
              isDark: palette.isDark,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  NoteAudioButton(audio: ctrl.audio),
                  IconButton(
                    icon: Icon(icons.undo),
                    tooltip: 'Annulla',
                    color: ctrl.undoStack.isNotEmpty
                        ? palette.ink
                        : palette.inkMuted.withValues(alpha: 0.42),
                    onPressed: ctrl.undoStack.isNotEmpty ? ctrl.undo : null,
                  ),
                  IconButton(
                    icon: Icon(icons.redo),
                    tooltip: 'Ripristina',
                    color: ctrl.redoStack.isNotEmpty
                        ? palette.ink
                        : palette.inkMuted.withValues(alpha: 0.42),
                    onPressed: ctrl.redoStack.isNotEmpty ? ctrl.redo : null,
                  ),
                ],
              ),
            ),
            const SizedBox(width: toolbarMargin),

            // --- ISOLA 2: STRUMENTI INCHIOSTRO (FLOATING DOCK CORE) ---
            _ToolIsland(
              key: const ValueKey('toolbar-island-ink'),
              color: palette.surfaceRaised,
              borderColor: palette.border,
              elevated: true,
              isDark: palette.isDark,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ToolButton(
                    buttonKey: penKey,
                    name: 'Penna',
                    selected: stylusTool == EditingTool.STYLUS,
                    icon: Icon(icons.pen),
                    swatch: ctrl.penColor,
                    onPressed: () => stylusTool == EditingTool.STYLUS
                        ? onPenTap()
                        : onToolSelect(EditingTool.STYLUS),
                  ),
                  _ToolButton(
                    buttonKey: highlighterKey,
                    name: 'Evidenziatore',
                    selected: stylusTool == EditingTool.HIGHLIGHT,
                    icon: Icon(icons.highlighter),
                    swatch: ctrl.highlighterColor,
                    onPressed: () => stylusTool == EditingTool.HIGHLIGHT
                        ? onHighlighterTap()
                        : onToolSelect(EditingTool.HIGHLIGHT),
                  ),
                  _ToolButton(
                    buttonKey: shapeKey,
                    name: 'Forme Geometriche',
                    selected: ctrl.isShapeTool,
                    icon: Icon(icons.shapes),
                    onPressed: onShapeTap,
                  ),
                  _ToolButton(
                    buttonKey: eraserKey,
                    name: 'Gomma',
                    selected: stylusTool == EditingTool.ERASER,
                    icon: const FaIcon(FontAwesomeIcons.eraser),
                    onPressed: () => stylusTool == EditingTool.ERASER
                        ? onEraserTap()
                        : onToolSelect(EditingTool.ERASER),
                  ),
                  _ToolButton(
                    name: 'Lazo',
                    selected: stylusTool == EditingTool.SELECT,
                    icon: Icon(icons.lasso),
                    onPressed: () => onToolSelect(EditingTool.SELECT),
                  ),
                  _ToolButton(
                    name: 'Mano (Modalità Sicura)',
                    selected: stylusTool == EditingTool.MOVE,
                    icon: Icon(icons.hand),
                    onPressed: () => onToolSelect(EditingTool.MOVE),
                  ),
                ],
              ),
            ),
            const SizedBox(width: toolbarMargin),

            // --- ISOLA 3: AZIONI FOGLIO & PLUGIN ---
            _ToolIsland(
              key: const ValueKey('toolbar-island-page'),
              color: palette.surface,
              borderColor: palette.border,
              isDark: palette.isDark,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AddPageButton(controller: ctrl, icon: icons.addPage),
                  IconButton(
                    icon: const Icon(Icons.aspect_ratio_outlined),
                    tooltip: 'Espandi pagina (destra / basso)',
                    onPressed: ctrl.file?.pages?.isNotEmpty == true
                        ? () => showExpandPageDialog(context, ctrl)
                        : null,
                  ),
                  IconButton(
                    icon: const Icon(Icons.travel_explore_outlined),
                    tooltip: 'Cerca sul Web / Browser',
                    onPressed: () => showInAppBrowserDialog(context),
                  ),
                  IconButton(
                    icon: Icon(icons.pdf),
                    tooltip: 'Importa PDF',
                    color: palette.accent,
                    onPressed: onImportPdf,
                  ),
                  if (AppFeatures.plugins && plugins?.ankiEnabled == true) ...[
                    _ToolButton(
                      selected: stylusTool == EditingTool.FLASHCARD,
                      name: ctrl.capturingFlashcard
                          ? 'Preparazione flashcard…'
                          : stylusTool == EditingTool.FLASHCARD
                          ? ctrl.flashcardFront == null
                                ? '1. Seleziona il titolo'
                                : '2. Seleziona la risposta'
                          : 'Flashcard: doppia selezione',
                      icon: const Icon(Icons.crop_free),
                      onPressed: ctrl.capturingFlashcard || ctrl.savingFile
                          ? null
                          : stylusTool == EditingTool.FLASHCARD
                          ? ctrl.cancelFlashcard
                          : ctrl.beginFlashcard,
                    ),
                    IconButton(
                      tooltip: 'Flashcard dell’appunto',
                      icon: const Icon(Icons.style_outlined),
                      onPressed: () => showNoteFlashcards(context, ctrl),
                    ),
                    if (stylusTool == EditingTool.FLASHCARD)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Center(
                          child: Text(
                            ctrl.flashcardFront == null
                                ? '1 · Titolo'
                                : '2 · Risposta',
                          ),
                        ),
                      ),
                  ],
                  if (AppFeatures.plugins && plugins?.pomodoroEnabled == true)
                    IconButton(
                      icon: PomodoroProgressIcon(progress: pomodoroProgress),
                      tooltip: 'Pomodoro',
                      color: pomodoroActive ? palette.accent : palette.ink,
                      style: pomodoroActive
                          ? IconButton.styleFrom(
                              backgroundColor: palette.chipSelectedBg,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: BorderSide(
                                  color: palette.accent.withValues(alpha: 0.55),
                                ),
                              ),
                            )
                          : null,
                      onPressed: onPomodoroTap,
                    ),
                ],
              ),
            ),
            if (ctrl.savingFile) ...[
              const SizedBox(width: toolbarMargin),
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }

  static String _autosaveStatusText(CanvasController ctrl) {
    if (ctrl.autosaveError != null) {
      return 'Autosalvataggio fallito: ${ctrl.autosaveError}';
    }
    if (ctrl.autosaving) {
      return 'Autosalvataggio in corso…';
    }
    final last = ctrl.lastAutosave;
    if (last == null) {
      return 'Autosalvataggio attivo';
    }
    return 'Copia di recupero aggiornata alle ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}';
  }

  static Future<void> _triggerAutosave(
    BuildContext context,
    CanvasController ctrl,
  ) async {
    await ctrl.flushAutosave();
    if (!context.mounted) return;
    showAppSnackBar(
      context,
      content: Text(
        ctrl.autosaveError != null
            ? 'Autosalvataggio non riuscito: ${ctrl.autosaveError}'
            : 'Autosalvataggio attivo. Le modifiche sono recuperabili dalla schermata iniziale.',
      ),
      isError: ctrl.autosaveError != null,
    );
  }

  @override
  Size get preferredSize => const Size.fromHeight(toolbarHeight);
}

class _ToolIsland extends StatelessWidget {
  final Color color;
  final Color borderColor;
  final bool elevated;
  final bool isDark;
  final Widget child;

  const _ToolIsland({
    super.key,
    required this.color,
    required this.borderColor,
    required this.child,
    this.elevated = false,
    this.isDark = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: CanvasToolbar.toolIslandHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: borderColor, width: 1),
          boxShadow: elevated
              ? [
                  BoxShadow(
                    color: isDark
                        ? const Color(0x28000000)
                        : const Color(0x0E18281B),
                    blurRadius: 6,
                    offset: const Offset(0, 1.5),
                  ),
                ]
              : null,
        ),
        child: child,
      ),
    );
  }
}

/// Tool selection is independent of ink colour and exposed to accessibility.
class _ToolButton extends StatelessWidget {
  final Key? buttonKey;
  final String name;
  final bool selected;
  final Widget icon;
  final Color? swatch;
  final VoidCallback? onPressed;
  const _ToolButton({
    this.buttonKey,
    required this.name,
    required this.selected,
    required this.icon,
    this.swatch,
    required this.onPressed,
  });
  @override
  Widget build(BuildContext context) {
    final palette = BotanicalPalette.of(context);
    return Semantics(
      selected: selected,
      child: IconButton(
        key: buttonKey,
        tooltip: name,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onSurface,
          backgroundColor: selected ? palette.chipSelectedBg : null,
          side: BorderSide(
            color: selected ? palette.accent : Colors.transparent,
            width: 2,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            icon,
            if (swatch != null)
              Positioned(
                right: -4,
                bottom: -4,
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: palette.ink.withValues(alpha: 0.72),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.25),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Delicate low-contrast botanical stem and two tiny leaves etched behind the
/// far-right edge of the toolbar so the workspace echoes the home vine softly.
class _ToolbarBotanicalAccentPainter extends CustomPainter {
  final BotanicalPalette palette;

  const _ToolbarBotanicalAccentPainter({required this.palette});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stemColor = palette.stemMid.withValues(
      alpha: palette.isDark ? 0.16 : 0.22,
    );
    final leafColor = palette
        .leafVariant(0)
        .mid
        .withValues(alpha: palette.isDark ? 0.16 : 0.28);
    final stem = Path()
      ..moveTo(w * 0.18, h + 2)
      ..cubicTo(w * 0.42, h * 0.78, w * 0.70, h * 0.68, w * 0.96, h * 0.18);
    canvas.drawPath(
      stem,
      Paint()
        ..color = stemColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round,
    );

    void drawLeaf(Offset base, double dx, double dy, double width) {
      final tip = base + Offset(dx, dy);
      final perp = Offset(-dy, dx);
      final len = perp.distance;
      final n = len == 0 ? Offset.zero : perp / len * width;
      final mid = Offset.lerp(base, tip, 0.52)!;
      final leaf = Path()
        ..moveTo(base.dx, base.dy)
        ..quadraticBezierTo(mid.dx + n.dx, mid.dy + n.dy, tip.dx, tip.dy)
        ..quadraticBezierTo(mid.dx - n.dx, mid.dy - n.dy, base.dx, base.dy)
        ..close();
      canvas.drawPath(leaf, Paint()..color = leafColor);
    }

    drawLeaf(Offset(w * 0.64, h * 0.66), -14, -14, 5.5);
    drawLeaf(Offset(w * 0.84, h * 0.44), 12, -13, 5.0);
  }

  @override
  bool shouldRepaint(_ToolbarBotanicalAccentPainter oldDelegate) =>
      oldDelegate.palette.brightness != palette.brightness;
}
