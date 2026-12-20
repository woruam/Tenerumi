import 'dart:typed_data';

import 'package:xournalpp/plugins/plugin_controller.dart';
import 'package:xournalpp/src/app_features.dart';

import 'dart:convert';
import 'dart:async';

import 'package:xournalpp/src/critical_data.dart';
import 'package:xournalpp/src/workspace_session.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_navigator.dart';
import 'package:xournalpp/widgets/saved_notes_dialog.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PipelineOwner, RenderProxyBox;
import 'package:provider/provider.dart';

import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/pages/CanvasPage.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/controllers/workspace_controller.dart';
import 'package:xournalpp/widgets/PomodoroTimer.dart';
import 'package:xournalpp/widgets/canvas_toolbar.dart';
import 'package:xournalpp/widgets/unified_toolbar.dart';
import 'package:xournalpp/widgets/split_screen_view.dart';
import 'package:xournalpp/widgets/unsaved_document_dialog.dart';

class WorkspacePage extends StatefulWidget {
  static const double tabRowHeight = 64.0;
  static const double tabRowMargin = 8.0;

  final XppFile? initialFile;
  final Matrix4? initialZoom;
  final bool autosaveEnabled;
  final RestoredWorkspace? restored;
  final Future<XppFile?> Function()? documentOpener;

  /// When true (used behind the opaque botanical opening veil), splits
  /// toolbar, primary page, and secondary visible pages across distinct frames
  /// to eliminate the single-frame push spike while keeping exact layout.
  final bool deferInitialMount;

  /// Fired once after the toolbar, primary page, and visible secondary pages
  /// have completed their first painted frame.
  final VoidCallback? onInitialReady;

  /// Optional signal that stays `true` while the botanical opening overlay is
  /// visible. Defers background session persistence and native PDF zoom detail
  /// texture creation until the reveal completes (lifecycle checkpoints still
  /// persist immediately).
  final ValueListenable<bool>? openingOverlayActive;

  /// Optional signal that stays `true` strictly while the botanical opening
  /// veil is active so secondary background work can defer until reveal.
  /// Paint suppression is intentionally bypassed because heavy ink layers are
  /// snapshotted in-memory inside [XppLayerStack], avoiding SoC clock drops
  /// and cold prewarm wake-up stalls.
  final ValueListenable<bool>? openingVeilOpaque;

  /// Optional guard preserved for caller compatibility.
  final bool Function()? canSuppressHiddenPaint;

  WorkspacePage({
    this.initialFile,
    this.initialZoom,
    this.documentOpener,
    this.restored,
    this.autosaveEnabled = true,
    this.deferInitialMount = false,
    this.onInitialReady,
    this.openingOverlayActive,
    this.openingVeilOpaque,
    this.canSuppressHiddenPaint,
  });

  @override
  _WorkspacePageState createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage>
    with WidgetsBindingObserver {
  Timer? _sessionTimer;
  final Set<CanvasController> _observed = {};
  bool _savingSession = false, _saveAgain = false, _checkpointPending = false;
  late WorkspaceController _ws;
  bool _allowPop = false;
  bool _popping = false;
  bool _sessionCleared = false;
  bool _canPopDirectly = false;
  bool _checkingClose = false;
  bool _openingFile = false;
  final Map<XppFile, TransformationController> _zoomControllers = {};

  // Chiavi per richiamare promptSaveIfUnsaved sullo stato di ogni CanvasPage.
  final Map<XppFile, GlobalKey<CanvasPageState>> canvasKeys = {};
  // PDF in attesa di import nelle schede appena create.
  final Map<XppFile, (String, Uint8List)> _pendingPdf = {};

  // ---------------- POMODORO GLOBALE ----------------
  // FIX: prima il pulsante Pomodoro della toolbar unificata era collegato a un
  // callback vuoto e il pannello viveva (invisibile) dentro le CanvasPage.
  // Ora il timer e' UNICO per tutta la workspace: sopravvive al cambio di
  // scheda e allo split-screen, e il pannello si puo' trascinare.
  bool _showPomodoro = false;
  final _pomodoroProgress = ValueNotifier<double>(0);
  bool _showNavigator = false;
  Offset _pomodoroPos = const Offset(
    12,
    WorkspacePage.tabRowHeight + 12,
  ); // distanza da (destra, alto)
  late int _mountStage;
  bool _readyNotified = false;
  late final ValueNotifier<bool> _deferSecondaryPages;
  bool _sessionDeferredUntilReveal = false;
  ValueListenable<bool>? _observedOverlayActive;
  ValueListenable<bool>? _observedVeilOpaque;
  late final ValueNotifier<bool> _suppressPaint;
  bool _suppressionEvaluated = false;
  UnifiedToolbar? _cachedToolbar;
  bool? _cachedToolbarPomodoroActive;
  bool? _cachedToolbarOpeningFile;

  @override
  void initState() {
    super.initState();
    _mountStage = widget.deferInitialMount ? 0 : 3;
    _deferSecondaryPages = ValueNotifier<bool>(widget.deferInitialMount);
    final overlayActive = widget.openingOverlayActive;
    if (overlayActive != null && overlayActive.value) {
      _observedOverlayActive = overlayActive;
      overlayActive.addListener(_handleOverlayActiveChanged);
    }
    final veilOpaque = widget.openingVeilOpaque;
    if (veilOpaque != null) {
      _observedVeilOpaque = veilOpaque;
      veilOpaque.addListener(_handleVeilOpaqueChanged);
    }
    // Always start unsuppressed so staged mount frames 0–3 (TabRow, toolbar,
    // page 0, secondary visible pages) paint on distinct frames instead of
    // stacking into a single heavy frame.
    _suppressPaint = ValueNotifier<bool>(false);
    final restored = widget.restored;
    _ws = WorkspaceController(
      autosaveEnabled: widget.autosaveEnabled,
      initialFile: restored?.files.firstOrNull ?? widget.initialFile,
    );
    if (restored == null &&
        widget.initialZoom != null &&
        _ws.documents.isNotEmpty) {
      final matrix = widget.initialZoom!.clone();
      final scale = matrix.getMaxScaleOnAxis();
      if (scale.isFinite &&
          scale >= .1 &&
          scale <= 10 &&
          matrix.entry(3, 3) == 1) {
        _zoomFor(_ws.documents.first).value = matrix;
      }
    }
    if (restored != null) {
      for (final file in restored.files.skip(1)) {
        _ws.addDocument(file);
      }
      _ws.primaryIndex = (restored.state['primary'] as int? ?? 0).clamp(
        0,
        _ws.documents.length - 1,
      );
      _ws.secondaryIndex = restored.state['secondary'] as int?;
      _ws.splitEnabled =
          restored.state['split'] == true && _ws.secondaryIndex != null;
      _ws.dividerRatio = (restored.state['divider'] as num? ?? .5)
          .toDouble()
          .clamp(.2, .8);
      if (restored.state['focus'] == 'secondary' && _ws.splitEnabled)
        _ws.activePanel = WorkspacePanel.secondary;
      for (var i = 0; i < restored.files.length; i++) {
        final file = restored.files[i], tab = restored.tabs[i];
        final ctrl = _ws.controllerFor(file);
        ctrl.setActivePage((tab['page'] as int? ?? 0));
        final values = tab['zoom'];
        if (values is List &&
            values.length == 16 &&
            values.every((v) => v is num && v.isFinite)) {
          final matrix = Matrix4.fromList(
            values.map((v) => (v as num).toDouble()).toList(),
          );
          final scale = matrix.getMaxScaleOnAxis();
          if (scale >= .1 && scale <= 10 && matrix.entry(3, 3) == 1) {
            _zoomFor(file).value = matrix;
          }
        }
      }
    }
    WidgetsBinding.instance.addObserver(this);
    _ws.addListener(_workspaceChanged);
    _workspaceChanged(notifyPop: false);
    if (_mountStage < 3 ||
        widget.onInitialReady != null ||
        _observedVeilOpaque?.value == true) {
      _scheduleNextMountStep();
    }
  }

  void _handleVeilOpaqueChanged() {
    // Once the veil enters prewarm/dissolve or is dismissed, resume painting
    // immediately and never re-suppress this route.
    if (_observedVeilOpaque?.value != true && _suppressPaint.value) {
      _suppressPaint.value = false;
    }
  }

  void _maybeEnterHiddenSuppression() {
    // Intentionally a no-op: skipping paint during 180-510 ms lets CPU/GPU
    // clocks drop and triggers a cold wake-up spike at prewarm (510 ms).
    // In-memory ink layer snapshots in XppLayerStack keep steady-state replay
    // fast without starving the raster thread.
    if (_suppressionEvaluated) return;
    _suppressionEvaluated = true;
  }

  void _notifyInitialReadyOnce() {
    if (_readyNotified) return;
    _readyNotified = true;
    widget.onInitialReady?.call();
  }

  void _scheduleNextMountStep() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _popping || _allowPop) return;
      if (_mountStage < 2) {
        setState(() => _mountStage++);
        _scheduleNextMountStep();
      } else if (_mountStage == 2) {
        // Flip only the VirtualPageColumn listenable so neither WorkspacePage
        // nor UnifiedToolbar rebuilds when mounting the secondary sliver.
        _mountStage = 3;
        _deferSecondaryPages.value = false;
        _scheduleNextMountStep();
      } else {
        // All staged frames (toolbar, page 0, secondary visible pages) have
        // already painted on distinct frames. Notify readiness first so a late
        // load clears openingVeilOpaque synchronously without ever detaching
        // or re-attaching layers.
        _notifyInitialReadyOnce();
        _maybeEnterHiddenSuppression();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  TransformationController _zoomFor(XppFile file) =>
      _zoomControllers.putIfAbsent(
        file,
        () => TransformationController()..addListener(_scheduleSession),
      );

  bool _computeCanPopDirectly() {
    if (_allowPop) return true;
    if (_popping ||
        _checkingClose ||
        _openingFile ||
        _savingSession ||
        _saveAgain ||
        _checkpointPending) {
      return false;
    }
    if (_ws.documents.length != 1) return false;
    final doc = _ws.documents.single;
    final ctrl = _ws.controllerFor(doc);
    if (ctrl.isDisposed || ctrl.file == null) return false;
    if (ctrl.hasUnsavedChanges) return false;
    if (ctrl.savingFile || ctrl.autosaving || ctrl.pdfImportPending) {
      return false;
    }
    if (ctrl.autosaveError != null) return false;
    if (ctrl.file?.requiresSaveCopy == true || ctrl.file?.recovered == true) {
      return false;
    }
    final audio = ctrl.audio;
    if (audio.recording ||
        audio.busy ||
        audio.cleaning ||
        audio.cursor.value.playing) {
      return false;
    }
    return true;
  }

  void _refreshPopDisposition({bool notify = true}) {
    if (_allowPop || _popping) return;
    final next = _computeCanPopDirectly();
    if (next == _canPopDirectly) return;
    if (notify && mounted) {
      setState(() => _canPopDirectly = next);
    } else {
      _canPopDirectly = next;
    }
  }

  void _onControllerChanged() {
    _refreshPopDisposition();
    _scheduleSession();
  }

  void _attachController(CanvasController ctrl) {
    ctrl.addListener(_onControllerChanged);
    ctrl.dirtyNotifier.addListener(_refreshPopDisposition);
    if (ctrl.file != null) {
      ctrl.audio.addListener(_refreshPopDisposition);
      ctrl.audio.cursor.addListener(_refreshPopDisposition);
    }
  }

  void _detachController(CanvasController ctrl) {
    if (ctrl.isDisposed) return;
    ctrl.removeListener(_onControllerChanged);
    ctrl.dirtyNotifier.removeListener(_refreshPopDisposition);
    if (ctrl.file != null) {
      ctrl.audio.removeListener(_refreshPopDisposition);
      ctrl.audio.cursor.removeListener(_refreshPopDisposition);
    }
  }

  void _workspaceChanged({bool notifyPop = true}) {
    final current = _ws.documents.map(_ws.controllerFor).toSet();
    for (final ctrl in _observed.difference(current)) {
      _detachController(ctrl);
    }
    for (final ctrl in current.difference(_observed)) {
      _attachController(ctrl);
    }
    _observed
      ..clear()
      ..addAll(current);
    _refreshPopDisposition(notify: notifyPop);
    _scheduleSession();
  }

  void _handleOverlayActiveChanged() {
    final active = _observedOverlayActive;
    if (active == null || active.value) return;
    active.removeListener(_handleOverlayActiveChanged);
    _observedOverlayActive = null;
    if (_sessionDeferredUntilReveal && mounted && !_allowPop && !_popping) {
      _sessionDeferredUntilReveal = false;
      _scheduleSession();
    }
  }

  void _scheduleSession() {
    if (_allowPop || _popping) return;
    if (_observedOverlayActive?.value == true) {
      // Avoid firing the 600 ms session save (and its two PopScope setStates)
      // right on top of the 850 ms reveal/dissolve. Lifecycle pauses and
      // explicit saves still checkpoint immediately.
      _sessionDeferredUntilReveal = true;
      return;
    }
    _sessionTimer?.cancel();
    _sessionTimer = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(_persistSession()),
    );
  }

  String? _emptyTemplate(XppFile file) {
    if (file.sourcePath != null ||
        file.pdfAttachments.isNotEmpty ||
        file.recordings.isNotEmpty ||
        file.flashcards.isNotEmpty ||
        file.pages?.length != 1 ||
        file.pages!.any(
          (p) => p.layers!.any((l) => l.content?.isNotEmpty == true),
        ))
      return null;
    final bytes = file.toUint8List();
    return bytes != null && bytes.length < 32000 ? base64Encode(bytes) : null;
  }

  Future<void> _persistSession({bool checkpoint = false}) async {
    if (_allowPop || _popping) return;
    if (_savingSession) {
      _checkpointPending |= checkpoint;
      _saveAgain = true;
      _refreshPopDisposition();
      return;
    }
    _savingSession = true;
    _refreshPopDisposition();
    try {
      checkpoint |= _checkpointPending;
      _checkpointPending = false;
      if (!mounted || _allowPop) return;
      await WorkspaceSession.save({
        'primary': _ws.primaryIndex,
        'secondary': _ws.secondaryIndex,
        'split': _ws.splitEnabled,
        'divider': _ws.dividerRatio,
        'focus': _ws.activePanel.name,
        'tabs': [
          for (final f in _ws.documents)
            {
              'template': _emptyTemplate(f),
              'id': f.documentId,
              'key': f.recoveryKey,
              'localId': f.localId,
              'recoveryOnly': f.recovered,
              'path': f.sourcePath,
              'title': f.title,
              'tag': f.tag,
              'page': _ws.controllerFor(f).activePageIndex,
              'zoom': _zoomFor(f).value.storage.toList(),
              'blank':
                  f.sourcePath == null &&
                  f.pdfAttachments.isEmpty &&
                  f.recordings.isEmpty &&
                  f.pages?.length == 1 &&
                  f.pages!.every(
                    (p) => p.layers!.every((l) => l.content?.isEmpty != false),
                  ),
            },
        ],
      });
      if (checkpoint) {
        for (final file in List<XppFile>.of(_ws.documents)) {
          if (!mounted || _allowPop || !_ws.documents.contains(file)) break;
          final ctrl = _ws.controllerFor(file);
          await ctrl.audio.suspend();
          await ctrl.flushAutosave();
        }
      }
    } catch (error) {
      if (mounted && !_allowPop)
        showAppSnackBar(
          context,
          content: Text('Ripristino schede non disponibile: $error'),
          isError: true,
        );
    } finally {
      _savingSession = false;
      if (_saveAgain && mounted && !_allowPop && !_popping) {
        _saveAgain = false;
        _refreshPopDisposition();
        unawaited(_persistSession(checkpoint: _checkpointPending));
      } else {
        _refreshPopDisposition();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_allowPop || _popping) return;
    if (state == AppLifecycleState.paused) {
      _sessionTimer?.cancel();
      unawaited(_persistSession(checkpoint: true));
    } else if (state == AppLifecycleState.inactive) {
      _sessionTimer?.cancel();
      unawaited(_persistSession(checkpoint: false));
    }
  }

  GlobalKey<CanvasPageState> _keyFor(XppFile f) =>
      canvasKeys.putIfAbsent(f, () => GlobalKey<CanvasPageState>());

  void _addNewDocument() {
    final XppFile f = XppFile.empty()
      ..title = "Nuovo Documento ${_ws.documents.length + 1}";
    _ws.addDocument(f);
    _ws.setPrimary(_ws.documents.length - 1);
  }

  Future<void> _openFile() async {
    if (_openingFile || _checkingClose || _allowPop || _popping) return;
    setState(() {
      _openingFile = true;
      _canPopDirectly = false;
    });
    try {
      final file = widget.documentOpener != null
          ? await widget.documentOpener!()
          : await openSavedNote(context);
      if (!mounted || file == null || _allowPop || _popping) return;
      final existing = _ws.documents
          .where((f) => f.sourcePath != null && f.sourcePath == file.sourcePath)
          .firstOrNull;
      if (existing != null) {
        _ws.setPrimary(_ws.documents.indexOf(existing));
        return;
      }
      _ws.addDocument(file);
      _ws.setPrimary(_ws.documents.indexOf(file));
    } catch (error) {
      // The compatibility picker reports cancellation as this sentinel.
      if (mounted && error != 'No file selected.') {
        showAppSnackBar(
          context,
          content: Text('Impossibile aprire il file: $error'),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _openingFile = false;
          _canPopDirectly = _computeCanPopDirectly();
        });
      }
    }
  }

  // Apre un PDF in una scheda separata, senza toccare i documenti gia' aperti.
  void _openPdfInNewTab(String pdfPath, String title, Uint8List pickedBytes) {
    final XppFile f = XppFile.empty(
      template: (size) => XppBackgroundSolidPlain(size: size),
    )..title = title;
    _pendingPdf[f] = (pdfPath, pickedBytes);
    _ws.addDocument(f);
    _ws.setPrimary(_ws.documents.length - 1);
  }

  Future<void> _closeDocument(int index) async {
    if (_checkingClose ||
        _allowPop ||
        _popping ||
        index < 0 ||
        index >= _ws.documents.length)
      return;
    if (_ws.documents.length <= 1) {
      await _exitWorkspace();
      return;
    }
    _checkingClose = true;
    _refreshPopDisposition();
    try {
      final XppFile f = _ws.documents[index];
      final ctrl = _ws.controllerFor(f);
      final bool canClose = await confirmDocumentClose(context, ctrl);
      if (!canClose || !mounted) return;
      _detachController(ctrl);
      _observed.remove(ctrl);
      canvasKeys.remove(f);
      _zoomControllers.remove(f)?.dispose();
      _pendingPdf.remove(f);
      _ws.removeDocument(f);
    } finally {
      _checkingClose = false;
      _refreshPopDisposition();
    }
  }

  void _clearSessionOnce() {
    if (_sessionCleared) return;
    _sessionCleared = true;
    _sessionTimer?.cancel();
    unawaited(
      WorkspaceSession.save(null).catchError((Object error) {
        final warning = 'Impossibile cancellare la sessione: $error';
        if (!CriticalData.warnings.contains(warning)) {
          CriticalData.warnings.add(warning);
        }
      }),
    );
  }

  void _handleDidPop() {
    _allowPop = true;
    _popping = true;
    _clearSessionOnce();
  }

  void _performPop() {
    if (_popping || !mounted) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route != null && !route.isCurrent) return;
    if (!navigator.canPop()) return;
    _allowPop = true;
    _popping = true;
    _clearSessionOnce();
    navigator.pop();
  }

  Future<void> _exitWorkspace({bool checkDocuments = true}) async {
    if (_checkingClose || _allowPop || _popping) return;
    if (!checkDocuments || _computeCanPopDirectly()) {
      _performPop();
      return;
    }
    _checkingClose = true;
    _refreshPopDisposition();
    try {
      final allowed = await _ws.confirmCloseAll(
        (controller) => confirmDocumentClose(context, controller),
      );
      if (!allowed || !mounted) return;
      _performPop();
    } finally {
      _checkingClose = false;
      if (!_allowPop && !_popping) _refreshPopDisposition();
    }
  }

  @override
  void didUpdateWidget(covariant WorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.openingVeilOpaque != widget.openingVeilOpaque) {
      _observedVeilOpaque?.removeListener(_handleVeilOpaqueChanged);
      _observedVeilOpaque = widget.openingVeilOpaque;
      _observedVeilOpaque?.addListener(_handleVeilOpaqueChanged);
      _handleVeilOpaqueChanged();
    }
  }

  @override
  void dispose() {
    _observedOverlayActive?.removeListener(_handleOverlayActiveChanged);
    _observedOverlayActive = null;
    _observedVeilOpaque?.removeListener(_handleVeilOpaqueChanged);
    _observedVeilOpaque = null;
    _suppressPaint.dispose();
    _deferSecondaryPages.dispose();
    _pomodoroProgress.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _sessionTimer?.cancel();
    _ws.removeListener(_workspaceChanged);
    for (final ctrl in _observed) {
      _detachController(ctrl);
    }
    _observed.clear();
    for (final zoom in _zoomControllers.values) {
      zoom.dispose();
    }
    _ws.dispose();
    super.dispose();
  }

  UnifiedToolbar _toolbarWidget() {
    if (_cachedToolbar == null ||
        _cachedToolbarPomodoroActive != _showPomodoro ||
        _cachedToolbarOpeningFile != _openingFile) {
      _cachedToolbarPomodoroActive = _showPomodoro;
      _cachedToolbarOpeningFile = _openingFile;
      _cachedToolbar = UnifiedToolbar(
        onNavigationTap: () =>
            setState(() => _showNavigator = !_showNavigator),
        onPomodoroTap: () =>
            setState(() => _showPomodoro = !_showPomodoro),
        pomodoroActive: _showPomodoro,
        pomodoroProgress: _pomodoroProgress,
        onOpenPdfInNewTab: _openPdfInNewTab,
        onOpenFile: _openFile,
        openingFile: _openingFile,
      );
    }
    return _cachedToolbar!;
  }

  @override
  Widget build(BuildContext context) {
    final themeCtrl = context.watch<ThemeController?>();
    final AppIcons icons =
        themeCtrl?.icons ?? const AppIcons(AppIconStyle.outlined);
    final palette = BotanicalPalette.forBrightness(
      MediaQuery.platformBrightnessOf(context),
    );
    final bool pureBlack = palette.isDark && (themeCtrl?.pureBlack ?? false);
    final workspaceTheme = palette.toThemeData(pureBlack: pureBlack);
    final Color barBg = pureBlack ? Colors.black : palette.background;
    final Color deskColor = pureBlack
        ? Colors.black
        : palette.isDark
        ? palette.background
        : palette.surface;
    final pomodoroEnabled =
        AppFeatures.plugins &&
        context.watch<PluginController?>()?.pomodoroEnabled == true;
    if (!pomodoroEnabled) _showPomodoro = false;
    return Theme(
      data: workspaceTheme,
      child: ChangeNotifierProvider<WorkspaceController>.value(
        value: _ws,
        child: Consumer<WorkspaceController>(
          builder: (context, ws, _) {
            // Indice secondario valido solo se diverso dal primario (evita doppia GlobalKey).
            final int? secIdx =
                (ws.secondaryIndex != null &&
                    ws.secondaryIndex! != ws.primaryIndex &&
                    ws.secondaryIndex! >= 0 &&
                    ws.secondaryIndex! < ws.documents.length)
                ? ws.secondaryIndex
                : null;
            final bool canSplit =
                ws.splitEnabled && secIdx != null && ws.documents.length >= 2;

            return PopScope(
              canPop: _allowPop || _canPopDirectly,
              onPopInvokedWithResult: (didPop, result) {
                if (didPop) {
                  _handleDidPop();
                } else {
                  _exitWorkspace();
                }
              },
              child: _maybeSuppressPaint(
                Scaffold(
                backgroundColor: barBg,
                // TOOLBAR UNICA GLOBALE: comanda sempre il pannello con focus.
                // Durante il montaggio scaglionato sotto velo mantiene altezza
                // identica (CanvasToolbar.toolbarHeight) per zero layout shift.
                appBar: _mountStage >= 1
                    ? _toolbarWidget()
                    : PreferredSize(
                        preferredSize: const Size.fromHeight(
                          CanvasToolbar.toolbarHeight,
                        ),
                        child: ColoredBox(color: barBg),
                      ),
                body: ColoredBox(
                  color: deskColor,
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          _buildTabRow(
                            context,
                            ws,
                            palette,
                            icons: icons,
                            pureBlack: pureBlack,
                            deskColor: deskColor,
                          ),
                          Expanded(
                            child: _mountStage >= 2
                                ? (canSplit
                                      ? SplitScreenView(
                                          primaryWidget: _buildPanel(
                                            ws.primaryIndex,
                                            WorkspacePanel.primary,
                                          ),
                                          secondaryWidget: _buildPanel(
                                            secIdx,
                                            WorkspacePanel.secondary,
                                          ),
                                        )
                                      : _buildPanel(
                                          ws.primaryIndex,
                                          WorkspacePanel.primary,
                                        ))
                                : ColoredBox(color: deskColor),
                          ),
                        ],
                      ),
                      if (_showNavigator)
                        Positioned(
                          top: WorkspacePage.tabRowHeight,
                          bottom: 0,
                          right: 0,
                          width: MediaQuery.sizeOf(context).width < 380
                              ? MediaQuery.sizeOf(context).width * .85
                              : 320,
                          child: DocumentNavigator(
                            key: ObjectKey(ws.active),
                            controller: ws.active,
                            onClose: () =>
                                setState(() => _showNavigator = false),
                          ),
                        ),
                      // ---- Pannello Pomodoro (globale, trascinabile, sempre vivo) ----
                      if (AppFeatures.plugins && pomodoroEnabled)
                        _buildPomodoroOverlay(context),
                    ],
                  ),
                ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _maybeSuppressPaint(Widget child) {
    if (widget.openingVeilOpaque == null) return child;
    return _CoveredPaintSuppressor(
      suppressListenable: _suppressPaint,
      child: child,
    );
  }

  Widget _buildPomodoroOverlay(BuildContext context) {
    return Positioned(
      top: _pomodoroPos.dy,
      right: _pomodoroPos.dx,
      child: Offstage(
        offstage: !_showPomodoro,
        child: GestureDetector(
          // Trascina il pannello dove vuoi: cosi' non copre mai gli appunti.
          onPanUpdate: (details) {
            final Size screen = MediaQuery.of(context).size;
            setState(() {
              _pomodoroPos = Offset(
                (_pomodoroPos.dx - details.delta.dx).clamp(
                  0.0,
                  screen.width - 260,
                ),
                (_pomodoroPos.dy + details.delta.dy).clamp(
                  0.0,
                  screen.height - 220,
                ),
              );
            });
          },
          child: PomodoroTimer(
            progress: _pomodoroProgress,
            onClose: () => setState(() => _showPomodoro = false),
            onPhaseComplete: (finished, next) {
              if (!mounted) return;
              showAppSnackBar(
                context,
                content: Text(
                  finished == PomodoroPhase.work
                      ? "Sessione finita! Tempo di pausa."
                      : "Pausa finita! Si torna a lavorare.",
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTabRow(
    BuildContext context,
    WorkspaceController ws,
    BotanicalPalette palette, {
    required AppIcons icons,
    bool pureBlack = false,
    required Color deskColor,
  }) {
    const double margin = WorkspacePage.tabRowMargin;
    const double pillHeight = WorkspacePage.tabRowHeight - margin * 2;
    final Color pillBg = pureBlack ? palette.surface : palette.surfaceRaised;
    return ColoredBox(
      key: const ValueKey('workspace-tab-bar-area'),
      color: deskColor,
      child: SafeArea(
        top: false,
        bottom: false,
        minimum: const EdgeInsets.all(margin),
        child: SizedBox(
          height: pillHeight,
          child: DecoratedBox(
            key: const ValueKey('workspace-floating-tab-bar'),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.border, width: 1),
              boxShadow: [
                BoxShadow(
                  color: palette.isDark
                      ? const Color(0x52000000)
                      : const Color(0x1418281B),
                  blurRadius: palette.isDark ? 10 : 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(icons.back),
                    color: palette.ink,
                    tooltip: 'Torna alla libreria',
                    onPressed: _exitWorkspace,
                  ),
                  Expanded(
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      itemCount: ws.documents.length,
                      itemBuilder: (context, index) {
                        final bool active = index == ws.primaryIndex;
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => ws.setPrimary(index),
                          child: Container(
                            width: 156,
                            margin: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 6,
                            ),
                            padding: const EdgeInsets.only(left: 10, right: 4),
                            decoration: BoxDecoration(
                              color: active
                                  ? palette.chipSelectedBg
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(
                                color: active
                                    ? palette.accent.withValues(alpha: 0.42)
                                    : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              children: [
                                if (active) ...[
                                  CustomPaint(
                                    size: const Size(11, 11),
                                    painter: _TabLeafMarkPainter(
                                      color: palette.accent,
                                      veinColor: palette.isDark
                                          ? palette.chipSelectedBg
                                          : palette.surfaceRaised.withValues(
                                              alpha: 0.85,
                                            ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Expanded(
                                  child: Text(
                                    ws.documents[index].title ?? "Documento",
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontFamily: 'Inter',
                                      fontSize: 13.5,
                                      color: active
                                          ? palette.ink
                                          : palette.inkMuted,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                                Tooltip(
                                  message: 'Chiudi scheda',
                                  child: InkWell(
                                    onTap: () => _closeDocument(index),
                                    borderRadius: BorderRadius.circular(50),
                                    child: Padding(
                                      padding: const EdgeInsets.all(6.0),
                                      child: Icon(
                                        icons.close,
                                        size: 15,
                                        color: active
                                            ? palette.ink.withValues(
                                                alpha: 0.78,
                                              )
                                            : palette.inkMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  IconButton(
                    icon: Icon(ws.splitEnabled ? icons.splitActive : icons.split),
                    color: ws.splitEnabled ? palette.accent : palette.inkMuted,
                    style: ws.splitEnabled
                        ? IconButton.styleFrom(
                            backgroundColor: palette.chipSelectedBg,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: palette.accent.withValues(alpha: 0.45),
                              ),
                            ),
                          )
                        : null,
                    tooltip: "Dividi Schermo",
                    onPressed: () => ws.toggleSplit(),
                  ),
                  IconButton(
                    icon: Icon(icons.add),
                    color: palette.ink,
                    tooltip: 'Nuova scheda',
                    onPressed: _addNewDocument,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel(int index, WorkspacePanel panel) {
    final XppFile file =
        _ws.documents[index.clamp(0, _ws.documents.length - 1)];
    // Il PDF in attesa va consumato UNA volta sola: se il pannello viene
    // ricostruito (es. attivando/disattivando lo split) non va re-importato.
    final pending = _pendingPdf.remove(file);
    return CanvasPage(
      key: _keyFor(file),
      file: file,
      zoomController: _zoomFor(file),
      controller: _ws.controllerFor(
        file,
      ), // controller posseduto dal WorkspaceController
      showInternalToolbar: false, // la toolbar e' unica e globale
      onFocus: () =>
          _ws.focus(panel), // tocco -> questo pannello prende il focus
      pdfToImportPath: pending?.$1,
      pdfToImportBytes: pending?.$2,
      onOpenPdfInNewTab: _openPdfInNewTab,
      deferSecondaryPagesListenable: _deferSecondaryPages,
      deferPdfDetailListenable: widget.openingOverlayActive,
      deferVectorPaintWhileCaching: widget.openingVeilOpaque,
    );
  }
}

/// Subtle botanical leaf mark used next to the active workspace tab title.
class _TabLeafMarkPainter extends CustomPainter {
  final Color color;
  final Color veinColor;

  const _TabLeafMarkPainter({required this.color, required this.veinColor});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final leaf = Path()
      ..moveTo(w * 0.14, h * 0.88)
      ..cubicTo(w * 0.05, h * 0.42, w * 0.36, h * 0.08, w * 0.90, h * 0.10)
      ..cubicTo(w * 0.92, h * 0.62, w * 0.58, h * 0.95, w * 0.14, h * 0.88)
      ..close();
    canvas.drawPath(leaf, Paint()..color = color);
    canvas.drawLine(
      Offset(w * 0.16, h * 0.84),
      Offset(w * 0.72, h * 0.28),
      Paint()
        ..color = veinColor
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_TabLeafMarkPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.veinColor != veinColor;
}

/// Skips painting its subtree while [suppressListenable] is `true`, keeping
/// mounting, layout, tickers, post-frame callbacks, and element identity live.
/// Toggling the listenable only calls [RenderObject.markNeedsPaint] (zero
/// widget rebuild or relayout).
class _CoveredPaintSuppressor extends SingleChildRenderObjectWidget {
  const _CoveredPaintSuppressor({
    required this.suppressListenable,
    required super.child,
  });

  final ValueListenable<bool> suppressListenable;

  @override
  _RenderCoveredPaintSuppressor createRenderObject(BuildContext context) =>
      _RenderCoveredPaintSuppressor(suppressListenable);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCoveredPaintSuppressor renderObject,
  ) {
    renderObject.suppressListenable = suppressListenable;
  }
}

class _RenderCoveredPaintSuppressor extends RenderProxyBox {
  _RenderCoveredPaintSuppressor(this._suppressListenable)
    : _suppressed = _suppressListenable.value;

  ValueListenable<bool> _suppressListenable;
  bool _suppressed;

  set suppressListenable(ValueListenable<bool> value) {
    if (identical(_suppressListenable, value)) return;
    if (attached) {
      _suppressListenable.removeListener(_handleChanged);
    }
    _suppressListenable = value;
    if (attached) {
      _suppressListenable.addListener(_handleChanged);
    }
    _handleChanged();
  }

  void _handleChanged() {
    final bool next = _suppressListenable.value;
    if (_suppressed == next) return;
    _suppressed = next;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _suppressListenable.addListener(_handleChanged);
    _suppressed = _suppressListenable.value;
  }

  @override
  void detach() {
    _suppressListenable.removeListener(_handleChanged);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_suppressed) return;
    super.paint(context, offset);
  }
}
