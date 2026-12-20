import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xournalpp/controllers/theme_controller.dart';
import 'package:xournalpp/src/XppFile.dart';
import 'package:xournalpp/widgets/XppPageStack.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';

/// Builds a crisp opaque transition for opening documents so switching from
/// the library to a readable page does not pay the ~300 ms Material fade/zoom
/// blend while still respecting reduced-motion preferences.
///
/// When [instantEnter] is true, the forward presentation renders immediately at
/// full opacity (no fade delay) while keeping the reverse transition intact for
/// back navigation and predictive back gestures.
PageRoute<T> buildFastDocumentRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool instant = false,
  bool instantEnter = false,
}) {
  final disableAnimations =
      instant || MediaQuery.maybeDisableAnimationsOf(context) == true;
  final forwardDuration = (disableAnimations || instantEnter)
      ? Duration.zero
      : const Duration(milliseconds: 80);
  final reverseDuration = disableAnimations
      ? Duration.zero
      : const Duration(milliseconds: 80);
  return PageRouteBuilder<T>(
    opaque: true,
    transitionDuration: forwardDuration,
    reverseTransitionDuration: reverseDuration,
    pageBuilder: (routeContext, _, _) => builder(routeContext),
    transitionsBuilder: (_, animation, _, child) {
      if (disableAnimations) return child;
      // Keep FadeTransition mounted so reverse pops and predictive back
      // gestures animate smoothly; with transitionDuration == Duration.zero,
      // forward push starts at opacity 1.0 immediately (no fade delay or layer).
      return FadeTransition(opacity: animation, child: child);
    },
  );
}

/// Strictly read-only viewer shown while a large `.xopp` document finishes
/// streaming, validating, and hashing in the background isolate.
///
/// Header heights (`64 dp` toolbar + `64 dp` floating tab row) and initial page
/// coordinates (`left: 16`, `top: 24`, `width: viewport - 32`) intentionally
/// match `WorkspacePage` + `CanvasPage` + `VirtualPageColumn` so swapping in
/// the full interactive workspace produces zero layout shift.
///
/// This widget intentionally has NO `CanvasController`, NO `WorkspaceController`,
/// NO `PointerListener`, and NO save/export/autosave/session/recents wiring so
/// a partial document can never be edited, saved, exported, or persisted.
class ProgressiveDocumentPage extends StatefulWidget {
  const ProgressiveDocumentPage({
    super.key,
    required this.preview,
    required this.onCancel,
    this.onZoomChanged,
  });

  final XppPagePreview preview;
  final VoidCallback onCancel;
  final ValueChanged<Matrix4>? onZoomChanged;

  @override
  State<ProgressiveDocumentPage> createState() =>
      _ProgressiveDocumentPageState();
}

class _ProgressiveDocumentPageState extends State<ProgressiveDocumentPage> {
  static const double _kToolbarHeight = 64.0;
  static const double _kTabRowHeight = 64.0;
  static const double _kTabRowMargin = 8.0;
  static const double _kPageHorizontalInset = 16.0;
  static const double _kPageTopInset = 24.0;
  static const double _kMinScale = 0.1;
  static const double _kMaxScale = 10.0;

  final TransformationController _zoom = TransformationController();

  void _handleZoomChanged() {
    widget.onZoomChanged?.call(_zoom.value.clone());
  }

  @override
  void initState() {
    super.initState();
    _zoom.addListener(_handleZoomChanged);
  }

  @override
  void dispose() {
    _zoom.removeListener(_handleZoomChanged);
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeCtrl = context.watch<ThemeController?>();
    final icons = themeCtrl?.icons;
    final palette = BotanicalPalette.forBrightness(
      MediaQuery.platformBrightnessOf(context),
    );
    final bool pureBlack = palette.isDark && (themeCtrl?.pureBlack ?? false);
    final Color barBg = pureBlack ? Colors.black : palette.background;
    final Color deskColor = pureBlack
        ? Colors.black
        : palette.isDark
        ? palette.background
        : palette.surface;
    final page = widget.preview.page;
    final pageSize = page.pageSize;

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) widget.onCancel();
      },
      child: Theme(
        data: pureBlack
            ? palette.toThemeData().copyWith(
                scaffoldBackgroundColor: Colors.black,
              )
            : palette.toThemeData(),
        child: Scaffold(
          backgroundColor: deskColor,
          // Matches UnifiedToolbar preferredSize (CanvasToolbar.toolbarHeight)
          // with no extra bottom bar so the canvas starts at the exact same Y offset.
          appBar: AppBar(
            toolbarHeight: _kToolbarHeight,
            automaticallyImplyLeading: false,
            backgroundColor: barBg,
            foregroundColor: palette.ink,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            shape: Border(bottom: BorderSide(color: palette.divider, width: 1)),
            actions: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: Column(
            children: [
              // Matches WorkspacePage._buildTabRow (height: 64 dp = 8 margin +
              // 48 floating pill + 8 margin).
              // The progress indicator overlays the bottom edge inside the pill
              // clip instead of adding layout height so the page never shifts
              // downward when the interactive workspace replaces this preview.
              ColoredBox(
                color: deskColor,
                child: SafeArea(
                  top: false,
                  bottom: false,
                  minimum: const EdgeInsets.all(_kTabRowMargin),
                  child: SizedBox(
                    height: _kTabRowHeight - _kTabRowMargin * 2,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: pureBlack
                            ? palette.surface
                            : palette.surfaceRaised,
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
                        child: Stack(
                          children: [
                            Row(
                              children: [
                                IconButton(
                                  icon: Icon(
                                    icons?.back ?? Icons.arrow_back_outlined,
                                  ),
                                  color: palette.ink,
                                  onPressed: () {
                                    widget.onCancel();
                                    if (Navigator.of(context).canPop()) {
                                      Navigator.of(context).pop();
                                    }
                                  },
                                ),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Container(
                                      width: 156,
                                      height: double.infinity,
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 2,
                                        vertical: 6,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.chipSelectedBg,
                                        borderRadius: BorderRadius.circular(11),
                                        border: Border.all(
                                          color: palette.accent.withValues(
                                            alpha: 0.42,
                                          ),
                                        ),
                                      ),
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        widget.preview.title,
                                        overflow: TextOverflow.ellipsis,
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontFamily: 'Inter',
                                          fontSize: 13.5,
                                          color: palette.ink,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: LinearProgressIndicator(
                                minHeight: 2,
                                color: palette.accent,
                                backgroundColor: Colors.transparent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: pageSize == null
                    ? const SizedBox.shrink()
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final displayWidth = max(
                            1.0,
                            constraints.maxWidth - (_kPageHorizontalInset * 2),
                          );
                          final displayHeight = displayWidth / pageSize.ratio;
                          return InteractiveViewer(
                            transformationController: _zoom,
                            constrained: false,
                            minScale: _kMinScale,
                            maxScale: _kMaxScale,
                            boundaryMargin: EdgeInsets.zero,
                            child: SizedBox(
                              width: displayWidth + (_kPageHorizontalInset * 2),
                              height: displayHeight + (_kPageTopInset * 2),
                              child: Stack(
                                children: [
                                  Positioned(
                                    top: _kPageTopInset,
                                    left: _kPageHorizontalInset,
                                    width: displayWidth,
                                    height: displayHeight,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        boxShadow: [
                                          BoxShadow(
                                            color: palette.isDark
                                                ? Colors.black.withValues(
                                                    alpha: 0.42,
                                                  )
                                                : const Color(0xFF18281B)
                                                      .withValues(alpha: 0.11),
                                            blurRadius: palette.isDark
                                                ? 12
                                                : 14,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      child: Card(
                                        key: const ValueKey(
                                          'progressive-preview-page-card',
                                        ),
                                        shape: const RoundedRectangleBorder(),
                                        clipBehavior: Clip.hardEdge,
                                        elevation: 0,
                                        margin: EdgeInsets.zero,
                                        color: Colors.white,
                                        child: AspectRatio(
                                          aspectRatio: pageSize.ratio,
                                          child: FittedBox(
                                            child: AbsorbPointer(
                                              child: XppPageStack(
                                                page: page,
                                                renderPdfBackground: true,
                                              ),
                                            ),
                                          ),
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
            ],
          ),
        ),
      ),
    );
  }
}
