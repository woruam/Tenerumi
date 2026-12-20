import 'dart:math' as math;
import 'dart:ui' show PathMetric, Tangent, lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/falling_section_leaf.dart';

/// Botanical vine navigation widget representing user sections as alternating
/// tenerumi/vine leaves along a sinuous stem.
class SectionVine extends StatefulWidget {
  const SectionVine({
    super.key,
    required this.sections,
    this.addLabel = 'Nuova sezione',
    this.addedSection,
    this.fileCounts = const <String, int>{},
    this.onSectionLongPress,
    this.archivingSection,
    this.onArchiveAnimationEnd,
    required this.onAdd,
    required this.onSelect,
  });

  /// Section names to display on the vine (excluding any global "Tutti" item).
  final List<String> sections;

  /// Label shown on the top-right button attached to the vine tip.
  final String addLabel;

  /// Newly created section name to animate and scroll into view when changed.
  final String? addedSection;

  /// Note count per section name, used to scale leaves moderately while
  /// keeping readability, attachments, tendrils and separation intact.
  final Map<String, int> fileCounts;

  /// Called when the user long-presses a section leaf.
  final ValueChanged<String>? onSectionLongPress;

  /// Section name whose leaf should play the falling/archiving animation.
  final String? archivingSection;

  /// Called at most once when the [archivingSection] fall animation completes.
  final VoidCallback? onArchiveAnimationEnd;

  /// Called when the user presses the add-section button.
  final VoidCallback onAdd;

  /// Called when the user taps a section leaf.
  final ValueChanged<String> onSelect;

  @override
  State<SectionVine> createState() => _SectionVineState();
}

class _SectionVineState extends State<SectionVine>
    with TickerProviderStateMixin {
  static const double _maxVineWidth = 640.0;
  static const double _baseWidth = 448.0;
  static const double _baseHeight = 480.0;
  static const Duration _growthDuration = Duration(milliseconds: 460);
  static const Duration _reflowDuration = Duration(milliseconds: 420);
  static const Duration _scrollDuration = Duration(milliseconds: 380);
  static const Curve _reflowCurve = Curves.easeInOutCubic;
  static const int _stemResampleCount = 96;

  late final ScrollController _scrollController;
  late final AnimationController _growthController;
  late final AnimationController _reflowController;
  late final Listenable _stemRepaint;

  String? _animatingSection;
  int? _pendingRevealIndex;
  bool _disableAnimations = false;
  _VineLayout? _lastLayout;
  List<String> _lastSections = const <String>[];
  int _lastCount = -1;
  List<int> _lastLeafCounts = const <int>[];
  double _lastScale = 1.0;
  double _lastViewportHeight = 0.0;
  double _lastAvailableVirtualHeight = -1.0;
  int _layoutComputeCount = 0;

  _VineReflowTransition? _reflowTransition;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _growthController = AnimationController(
      vsync: this,
      duration: _growthDuration,
      value: 1.0,
    );
    _growthController.addStatusListener(_handleGrowthStatus);
    _reflowController = AnimationController(
      vsync: this,
      duration: _reflowDuration,
      value: 1.0,
    );
    _reflowController.addStatusListener(_handleReflowStatus);
    _stemRepaint = Listenable.merge(<Listenable>[
      _growthController,
      _reflowController,
    ]);
    _lastSections = List<String>.of(widget.sections, growable: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool disable = MediaQuery.disableAnimationsOf(context);
    final bool turnedOffAnimations = disable && !_disableAnimations;
    _disableAnimations = disable;
    if (turnedOffAnimations) {
      if (_animatingSection != null) {
        _animatingSection = null;
        _growthController.stop();
        _growthController.value = 1.0;
      }
      if (_reflowTransition != null) {
        _reflowTransition = null;
        _reflowController.stop();
        _reflowController.value = 1.0;
      }
    }
  }

  void _handleGrowthStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _animatingSection != null) {
      if (mounted) {
        setState(() {
          _animatingSection = null;
        });
      }
    }
  }

  void _handleReflowStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _reflowTransition != null) {
      if (mounted) {
        setState(() {
          _reflowTransition = null;
        });
      }
    }
  }

  static bool _hasRemovedSection(List<String> previous, List<String> current) {
    if (previous.isEmpty) {
      return false;
    }
    final Set<String> currentSet = current.toSet();
    for (final String name in previous) {
      if (!currentSet.contains(name)) {
        return true;
      }
    }
    return false;
  }

  List<int> _extractLeafCounts(List<String> sections) => List<int>.generate(
    sections.length,
    (int i) => math.max(0, widget.fileCounts[sections[i]] ?? 0),
    growable: false,
  );

  @override
  void didUpdateWidget(SectionVine oldWidget) {
    super.didUpdateWidget(oldWidget);

    final List<String> prevSections = _lastSections;
    final List<String> nextSections = widget.sections;
    final bool sectionsShrunk =
        nextSections.length < prevSections.length &&
        _hasRemovedSection(prevSections, nextSections);

    final String? added = widget.addedSection;
    final int newIndex = added != null && added != oldWidget.addedSection
        ? nextSections.lastIndexOf(added)
        : -1;

    if (newIndex != -1) {
      // Finalize any active removal reflow before growing a new leaf so the
      // sprout attaches cleanly to the settled vine geometry.
      if (_reflowTransition != null) {
        _reflowTransition = null;
        _reflowController.stop();
        _reflowController.value = 1.0;
      }
      _pendingRevealIndex = newIndex;
      if (_disableAnimations) {
        _animatingSection = null;
        _growthController.value = 1.0;
      } else {
        _animatingSection = added;
        _growthController.forward(from: 0.0);
      }
      _scheduleRevealScroll(disableAnimations: _disableAnimations);
      _lastSections = List<String>.of(nextSections, growable: false);
    } else if (sectionsShrunk) {
      if (_animatingSection != null &&
          !nextSections.contains(_animatingSection)) {
        _animatingSection = null;
        _growthController.stop();
        _growthController.value = 1.0;
      }
      final _VineLayout? prevLayout = _lastLayout;
      if (_disableAnimations || prevLayout == null) {
        _reflowTransition = null;
        _reflowController.stop();
        _reflowController.value = 1.0;
      } else {
        final double easedProgress = _reflowTransition == null
            ? 1.0
            : _reflowCurve.transform(_reflowController.value.clamp(0.0, 1.0));
        final _VineReflowFrame fromSnapshot = _reflowTransition != null
            ? _reflowTransition!.sample(easedProgress)
            : _VineReflowFrame.fromLayout(prevLayout, prevSections);

        final List<int> leafCounts = _extractLeafCounts(nextSections);
        final _VineLayout targetLayout = _VineLayout.compute(
          count: nextSections.length,
          availableVirtualHeight: _lastAvailableVirtualHeight,
          scale: _lastScale,
          leafCounts: leafCounts,
        );
        _lastLayout = targetLayout;
        _lastCount = nextSections.length;
        _lastLeafCounts = leafCounts;
        _layoutComputeCount++;

        final _VineReflowTransition transition = _VineReflowTransition.build(
          from: fromSnapshot,
          toLayout: targetLayout,
          toSections: List<String>.of(nextSections, growable: false),
          stemSampleCount: _stemResampleCount,
        );
        if (transition.hasDelta) {
          _reflowTransition = transition;
          _reflowController.forward(from: 0.0);
        } else {
          _reflowTransition = null;
          _reflowController.stop();
          _reflowController.value = 1.0;
        }
      }
      _lastSections = List<String>.of(nextSections, growable: false);
    } else {
      if (_animatingSection != null &&
          !nextSections.contains(_animatingSection)) {
        _animatingSection = null;
        _growthController.stop();
        _growthController.value = 1.0;
      }
      if (_reflowTransition != null && nextSections.length > prevSections.length) {
        _reflowTransition = null;
        _reflowController.stop();
        _reflowController.value = 1.0;
      }
      if (!listEquals(prevSections, nextSections)) {
        _lastSections = List<String>.of(nextSections, growable: false);
      }
    }
  }

  void _scheduleRevealScroll({required bool disableAnimations}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final int? revealIndex = _pendingRevealIndex;
      _pendingRevealIndex = null;
      final _VineLayout? layout = _lastLayout;
      if (!mounted ||
          revealIndex == null ||
          layout == null ||
          revealIndex >= widget.sections.length ||
          revealIndex >= layout.leaves.length ||
          !_scrollController.hasClients) {
        return;
      }
      final double maxScroll = _scrollController.position.maxScrollExtent;
      final double current = _scrollController.offset;
      double target = current;
      if (revealIndex == layout.leaves.length - 1) {
        target = maxScroll;
      } else {
        final Rect bounds = layout.leaves[revealIndex].bounds;
        final double leafTop = bounds.top * _lastScale;
        final double leafBottom = bounds.bottom * _lastScale;
        const double margin = 16.0;
        if (leafBottom + margin > current + _lastViewportHeight) {
          target = (leafBottom + margin - _lastViewportHeight).clamp(
            0.0,
            maxScroll,
          );
        }
        if (leafTop - margin < target) {
          target = (leafTop - margin).clamp(0.0, maxScroll);
        }
      }
      if ((target - current).abs() < 0.5) {
        return;
      }
      if (disableAnimations) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: _scrollDuration,
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _growthController.removeStatusListener(_handleGrowthStatus);
    _growthController.dispose();
    _reflowController.removeStatusListener(_handleReflowStatus);
    _reflowController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool disableAnimations = _disableAnimations;
    final BotanicalPalette palette = BotanicalPalette.of(context);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : _baseWidth;
        final double contentWidth = math.min(maxWidth, _maxVineWidth);
        final double scale = (contentWidth / _baseWidth).clamp(0.45, 2.5);
        final double viewportHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : _baseHeight * scale;
        final double availableVirtualHeight = viewportHeight / scale;

        final int sectionCount = widget.sections.length;
        final List<int> leafCounts = _extractLeafCounts(widget.sections);
        final _VineLayout? cachedLayout = _lastLayout;
        final bool viewportChanged =
            cachedLayout != null &&
            (_lastScale != scale ||
                _lastViewportHeight != viewportHeight ||
                _lastAvailableVirtualHeight != availableVirtualHeight);

        final _VineLayout layout;
        if (cachedLayout != null &&
            _lastCount == sectionCount &&
            listEquals(_lastLeafCounts, leafCounts) &&
            !viewportChanged) {
          layout = cachedLayout;
        } else {
          layout = _VineLayout.compute(
            count: sectionCount,
            availableVirtualHeight: availableVirtualHeight,
            scale: scale,
            leafCounts: leafCounts,
          );
          _lastLayout = layout;
          _lastCount = sectionCount;
          _lastLeafCounts = leafCounts;
          _lastScale = scale;
          _lastViewportHeight = viewportHeight;
          _lastAvailableVirtualHeight = availableVirtualHeight;
          _layoutComputeCount++;
        }

        // If the viewport changed mid-reflow, settle straight onto the new
        // viewport geometry instead of interpolating across mismatched scales.
        if (viewportChanged && _reflowTransition != null) {
          _reflowTransition = null;
          _reflowController.stop();
        }

        final _VineReflowTransition? activeReflow = disableAnimations
            ? null
            : _reflowTransition;
        final int? animatingIndex = _animatingSection == null
            ? null
            : widget.sections.indexOf(_animatingSection!);
        final int? effectiveAnimatingIndex =
            animatingIndex == null || animatingIndex < 0
            ? null
            : animatingIndex;

        final double effectiveAddWidth = math.max(
          84.0,
          contentWidth -
              (activeReflow == null
                  ? layout.addButtonOrigin.dx * scale
                  : 0.0) -
              12.0,
        );
        final double estimatedPillHeight = (29.0 * scale).clamp(25.0, 44.0);
        final Widget addButton = _VineAddButton(
          label: widget.addLabel,
          scale: scale,
          disableAnimations: disableAnimations,
          onPressed: widget.onAdd,
        );

        final Widget stemLayer = Positioned.fill(
          key: const ValueKey<String>('vine-stem-layer'),
          child: RepaintBoundary(
            child: CustomPaint(
              isComplex: true,
              willChange:
                  effectiveAnimatingIndex != null || activeReflow != null,
              painter: _VineStemPainter(
                layout: layout,
                scale: scale,
                palette: palette,
                animatingIndex: effectiveAnimatingIndex,
                growthAnimation: _growthController,
                reflowTransition: activeReflow,
                reflowAnimation: _reflowController,
                reflowCurve: _reflowCurve,
                repaint: _stemRepaint,
              ),
            ),
          ),
        );

        // Prebuild static leaf subtrees once outside the reflow frame builder
        // so non-morphing leaves only reposition without rebuilding their UI.
        final List<Widget>? staticReflowChildren = activeReflow == null
            ? null
            : List<Widget>.generate(layout.leaves.length, (int i) {
                final _LeafTransition leafTransition =
                    activeReflow.leafTransitions[i];
                if (leafTransition.hasVisualChange ||
                    effectiveAnimatingIndex == i) {
                  return const SizedBox.shrink();
                }
                return _buildLeafContent(
                  name: widget.sections[i],
                  spec: layout.leaves[i],
                  leafSize: Size(
                    layout.leaves[i].bounds.width * scale,
                    layout.leaves[i].bounds.height * scale,
                  ),
                  scale: scale,
                  disableAnimations: disableAnimations,
                  isAnimating: false,
                );
              }, growable: false);

        final Widget vineCanvas = AnimatedBuilder(
          animation: _reflowController,
          builder: (BuildContext context, Widget? _) {
            final _VineReflowFrame? frame = activeReflow?.sample(
              _reflowCurve.transform(_reflowController.value.clamp(0.0, 1.0)),
            );

            final double canvasHeight =
                (frame?.virtualHeight ?? layout.virtualHeight) * scale;
            final Offset addOrigin =
                frame?.addButtonOrigin ?? layout.addButtonOrigin;
            final double addLeft = addOrigin.dx * scale;
            final double addMaxWidth = math.max(
              84.0,
              activeReflow == null
                  ? effectiveAddWidth
                  : contentWidth - addLeft - 12.0,
            );
            final double addTop = math.max(
              0.0,
              addOrigin.dy * scale -
                  math.max(0.0, (44.0 - estimatedPillHeight) * 0.5),
            );

            return SizedBox(
              width: contentWidth,
              height: canvasHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  // Main botanical stem, petioles, tendrils, sprout bud and add twig.
                  stemLayer,

                  // Alternating interactive leaves.
                  for (int i = 0; i < layout.leaves.length; i++)
                    if (frame != null &&
                        !activeReflow!.leafTransitions[i].hasVisualChange &&
                        effectiveAnimatingIndex != i)
                      Positioned(
                        key: ValueKey<String>(
                          'vine-leaf-slot-${widget.sections[i]}',
                        ),
                        left: frame.leafSpecs[i].bounds.left * scale,
                        top: frame.leafSpecs[i].bounds.top * scale,
                        width: frame.leafSpecs[i].bounds.width * scale,
                        height: frame.leafSpecs[i].bounds.height * scale,
                        child: staticReflowChildren![i],
                      )
                    else
                      _buildLeaf(
                        name: widget.sections[i],
                        spec: frame?.leafSpecs[i] ?? layout.leaves[i],
                        scale: scale,
                        disableAnimations: disableAnimations,
                        isAnimating:
                            !disableAnimations && effectiveAnimatingIndex == i,
                      ),

                  // Top-right "+ Nuova sezione" button tied to the vine tip twig.
                  Positioned(
                    key: const ValueKey<String>('vine-add-slot'),
                    left: addLeft,
                    top: addTop,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: addMaxWidth),
                      child: addButton,
                    ),
                  ),
                ],
              ),
            );
          },
        );

        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: contentWidth,
            height: constraints.hasBoundedHeight ? constraints.maxHeight : null,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const ClampingScrollPhysics(),
              child: vineCanvas,
            ),
          ),
        );
      },
    );
  }

  Widget _buildLeafContent({
    required String name,
    required _LeafSpec spec,
    required Size leafSize,
    required double scale,
    required bool disableAnimations,
    required bool isAnimating,
  }) {
    Widget leaf = _VineLeafTile(
      name: name,
      spec: spec,
      leafSize: leafSize,
      scale: scale,
      disableAnimations: disableAnimations,
      onTap: () => widget.onSelect(name),
      onLongPress: widget.onSectionLongPress == null
          ? null
          : () => widget.onSectionLongPress!(name),
    );

    if (isAnimating) {
      final Alignment origin = Alignment(
        spec.normalizedAttach.dx * 2.0 - 1.0,
        spec.normalizedAttach.dy * 2.0 - 1.0,
      );
      leaf = AnimatedBuilder(
        animation: _growthController,
        child: leaf,
        builder: (BuildContext context, Widget? child) {
          final double raw = _growthController.value;
          final double t = ((raw - 0.16) / 0.84).clamp(0.0, 1.0);
          final double easedScale = Curves.easeOutBack.transform(t);
          final double opacity = Curves.easeOut.transform(
            (t * 1.35).clamp(0.0, 1.0),
          );
          final double leafScale = 0.22 + 0.78 * easedScale;
          return Opacity(
            opacity: opacity,
            child: Transform.scale(
              scale: leafScale,
              alignment: origin,
              child: child,
            ),
          );
        },
      );
    }

    return FallingSectionLeaf(
      key: ValueKey<String>('fall-$name'),
      falling: widget.archivingSection == name,
      onEnd: widget.onArchiveAnimationEnd,
      child: RepaintBoundary(child: leaf),
    );
  }

  Widget _buildLeaf({
    required String name,
    required _LeafSpec spec,
    required double scale,
    required bool disableAnimations,
    required bool isAnimating,
  }) {
    final Rect rect = Rect.fromLTWH(
      spec.bounds.left * scale,
      spec.bounds.top * scale,
      spec.bounds.width * scale,
      spec.bounds.height * scale,
    );

    return Positioned(
      key: ValueKey<String>('vine-leaf-slot-$name'),
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: _buildLeafContent(
        name: name,
        spec: spec,
        leafSize: rect.size,
        scale: scale,
        disableAnimations: disableAnimations,
        isAnimating: isAnimating,
      ),
    );
  }
}

class _VineLeafTile extends StatefulWidget {
  const _VineLeafTile({
    required this.name,
    required this.spec,
    required this.leafSize,
    required this.scale,
    required this.disableAnimations,
    required this.onTap,
    this.onLongPress,
  });

  final String name;
  final _LeafSpec spec;
  final Size leafSize;
  final double scale;
  final bool disableAnimations;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<_VineLeafTile> createState() => _VineLeafTileState();
}

class _VineLeafTileState extends State<_VineLeafTile> {
  static const double _labelCenterX = 0.50;
  static const double _labelCenterY = 0.49;

  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) {
      return;
    }
    setState(() {
      _pressed = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final BotanicalPalette palette = BotanicalPalette.of(context);
    final double labelWidth = widget.leafSize.width * 0.50;
    final double fontSize = (12.5 * widget.scale).clamp(11.5, 16.0);
    final double hPad = (3.5 * widget.scale).clamp(2.5, 6.0);
    final double vPad = (1.2 * widget.scale).clamp(1.0, 2.5);
    final double radius = (6.0 * widget.scale).clamp(4.0, 8.5);
    final double labelCenterX = widget.leafSize.width * _labelCenterX;

    final Widget interactiveLeaf = ClipPath(
      clipper: _LeafClipper(spec: widget.spec),
      clipBehavior: widget.spec.flipScaleX < 0.999 ? Clip.none : Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey<String>('vine-leaf-${widget.name}'),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onHighlightChanged: _setPressed,
          splashColor: palette.leafSplash,
          highlightColor: palette.leafHighlight,
          hoverColor: palette.leafHover,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              CustomPaint(
                painter: _VineLeafPainter(spec: widget.spec, palette: palette),
              ),
              Positioned(
                left: labelCenterX - labelWidth / 2.0,
                top: 0.0,
                width: labelWidth,
                bottom: 0.0,
                child: Align(
                  alignment: const Alignment(0.0, _labelCenterY * 2.0 - 1.0),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: hPad,
                      vertical: vPad,
                    ),
                    decoration: BoxDecoration(
                      color: palette.labelSurface,
                      borderRadius: BorderRadius.circular(radius),
                      border: palette.labelBorder,
                      boxShadow: palette.labelShadow,
                    ),
                    child: Text(
                      widget.name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Times New Roman',
                        fontFamilyFallback: const <String>['Times', 'serif'],
                        fontSize: fontSize,
                        fontWeight: FontWeight.w500,
                        height: 1.12,
                        letterSpacing: -0.1,
                        color: palette.labelText,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final Widget feedback = widget.disableAnimations
        ? interactiveLeaf
        : AnimatedScale(
            scale: _pressed ? 0.96 : 1.0,
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOutCubic,
            alignment: Alignment(
              widget.spec.normalizedAttach.dx * 2.0 - 1.0,
              widget.spec.normalizedAttach.dy * 2.0 - 1.0,
            ),
            child: interactiveLeaf,
          );

    return Semantics(
      button: true,
      label: widget.name,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ExcludeSemantics(
        child: Tooltip(message: widget.name, child: feedback),
      ),
    );
  }
}

class _VineAddButton extends StatefulWidget {
  const _VineAddButton({
    required this.label,
    required this.scale,
    required this.disableAnimations,
    required this.onPressed,
  });

  final String label;
  final double scale;
  final bool disableAnimations;
  final VoidCallback onPressed;

  @override
  State<_VineAddButton> createState() => _VineAddButtonState();
}

class _VineAddButtonState extends State<_VineAddButton> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) {
      return;
    }
    setState(() {
      _pressed = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final BotanicalPalette palette = BotanicalPalette.of(context);
    final bool hasLeadingPlus = widget.label.trimLeft().startsWith('+');
    final double fontSize = (13.4 * widget.scale).clamp(13.0, 16.0);
    final double iconSize = (15.0 * widget.scale).clamp(13.0, 19.0);
    final double hPad = (10.0 * widget.scale).clamp(8.0, 14.0);
    final double vPad = (4.8 * widget.scale).clamp(4.0, 7.5);
    final double radius = (11.5 * widget.scale).clamp(9.0, 16.0);
    final BorderRadius borderRadius = BorderRadius.circular(radius);

    final Widget pill = DecoratedBox(
      decoration: BoxDecoration(
        color: palette.addFill,
        borderRadius: borderRadius,
        border: Border.fromBorderSide(
          BorderSide(color: palette.addBorder, width: 1.1),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (!hasLeadingPlus) ...<Widget>[
              Icon(Icons.add_rounded, size: iconSize, color: palette.addText),
              SizedBox(width: (4.0 * widget.scale).clamp(3.0, 6.0)),
            ],
            Flexible(
              child: Text(
                widget.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'serif',
                  fontFamilyFallback: const <String>[
                    'Georgia',
                    'Palatino',
                    'Times New Roman',
                  ],
                  fontSize: fontSize,
                  fontWeight: FontWeight.w500,
                  height: 1.05,
                  color: palette.addText,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final Widget animatedPill = widget.disableAnimations
        ? pill
        : AnimatedScale(
            scale: _pressed ? 0.965 : 1.0,
            duration: const Duration(milliseconds: 100),
            curve: Curves.easeOutCubic,
            child: pill,
          );

    return Semantics(
      button: true,
      label: widget.label,
      onTap: widget.onPressed,
      child: ExcludeSemantics(
        child: Tooltip(
          message: widget.label,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const Key('vine-add'),
                borderRadius: borderRadius,
                onTap: widget.onPressed,
                onHighlightChanged: _setPressed,
                splashColor: palette.leafSplash,
                highlightColor: palette.leafHighlight,
                child: Center(
                  widthFactor: 1.0,
                  heightFactor: 1.0,
                  child: animatedPill,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LeafClipper extends CustomClipper<Path> {
  const _LeafClipper({required this.spec});

  final _LeafSpec spec;

  @override
  Path getClip(Size size) {
    if (spec.flipScaleX < 0.999) {
      return Path()..addRect(Offset.zero & size);
    }
    return _LeafGeometry.buildContour(size, spec);
  }

  @override
  bool shouldReclip(_LeafClipper oldClipper) => oldClipper.spec != spec;
}

BotanicalLeafPalette _blendLeafPalette(
  BotanicalPalette palette,
  List<double> weights,
) {
  double lr = 0.0, lg = 0.0, lb = 0.0, la = 0.0;
  double mr = 0.0, mg = 0.0, mb = 0.0, ma = 0.0;
  double dr = 0.0, dg = 0.0, db = 0.0, da = 0.0;
  double sr = 0.0, sg = 0.0, sb = 0.0, sa = 0.0;
  double er = 0.0, eg = 0.0, eb = 0.0, ea = 0.0;
  double total = 0.0;

  for (int i = 0; i < weights.length; i++) {
    final double w = weights[i];
    if (w <= 0.0) {
      continue;
    }
    total += w;
    final BotanicalLeafPalette p = palette.leafVariant(i);
    lr += p.light.r * w;
    lg += p.light.g * w;
    lb += p.light.b * w;
    la += p.light.a * w;
    mr += p.mid.r * w;
    mg += p.mid.g * w;
    mb += p.mid.b * w;
    ma += p.mid.a * w;
    dr += p.dark.r * w;
    dg += p.dark.g * w;
    db += p.dark.b * w;
    da += p.dark.a * w;
    sr += p.sinusShadow.r * w;
    sg += p.sinusShadow.g * w;
    sb += p.sinusShadow.b * w;
    sa += p.sinusShadow.a * w;
    er += p.edge.r * w;
    eg += p.edge.g * w;
    eb += p.edge.b * w;
    ea += p.edge.a * w;
  }

  if (total <= 1e-6) {
    return palette.leafVariant(0);
  }
  final double inv = 1.0 / total;
  return BotanicalLeafPalette(
    light: Color.from(
      alpha: (la * inv).clamp(0.0, 1.0),
      red: (lr * inv).clamp(0.0, 1.0),
      green: (lg * inv).clamp(0.0, 1.0),
      blue: (lb * inv).clamp(0.0, 1.0),
    ),
    mid: Color.from(
      alpha: (ma * inv).clamp(0.0, 1.0),
      red: (mr * inv).clamp(0.0, 1.0),
      green: (mg * inv).clamp(0.0, 1.0),
      blue: (mb * inv).clamp(0.0, 1.0),
    ),
    dark: Color.from(
      alpha: (da * inv).clamp(0.0, 1.0),
      red: (dr * inv).clamp(0.0, 1.0),
      green: (dg * inv).clamp(0.0, 1.0),
      blue: (db * inv).clamp(0.0, 1.0),
    ),
    sinusShadow: Color.from(
      alpha: (sa * inv).clamp(0.0, 1.0),
      red: (sr * inv).clamp(0.0, 1.0),
      green: (sg * inv).clamp(0.0, 1.0),
      blue: (sb * inv).clamp(0.0, 1.0),
    ),
    edge: Color.from(
      alpha: (ea * inv).clamp(0.0, 1.0),
      red: (er * inv).clamp(0.0, 1.0),
      green: (eg * inv).clamp(0.0, 1.0),
      blue: (eb * inv).clamp(0.0, 1.0),
    ),
  );
}

class _VineLeafPainter extends CustomPainter {
  const _VineLeafPainter({required this.spec, required this.palette});

  final _LeafSpec spec;
  final BotanicalPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final List<double>? weights = spec.variantWeights;
    final BotanicalLeafPalette leafPalette = weights == null
        ? palette.leafVariant(spec.variantIndex)
        : _blendLeafPalette(palette, weights);
    final Path contour = _LeafGeometry.buildContour(size, spec);

    final bool isFlippedBlade = spec.flipScaleX < 0.999;
    if (isFlippedBlade) {
      final double clampedScale = math.max(0.015, spec.flipScaleX);
      final double cx = size.width * 0.5;
      canvas.save();
      canvas.translate(cx, 0.0);
      canvas.scale(clampedScale, 1.0);
      canvas.translate(-cx, 0.0);
    }

    // Base soft pastel sage gradient flowing diagonally from upper outer lobes
    // toward the deeper shade near the basal sinus and bottom belly.
    final Alignment gradStart = spec.isLeft
        ? const Alignment(-0.85, -0.75)
        : const Alignment(0.85, -0.75);
    final Alignment gradEnd = spec.isLeft
        ? const Alignment(0.85, 0.78)
        : const Alignment(-0.85, 0.78);

    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: gradStart,
        end: gradEnd,
        colors: <Color>[leafPalette.light, leafPalette.mid, leafPalette.dark],
        stops: const <double>[0.0, 0.56, 1.0],
      ).createShader(Offset.zero & size);

    canvas.drawPath(contour, fillPaint);

    // Soft botanical watercolor depth wash around the basal sinus fold.
    final Offset sinusPos = Offset(
      size.width * spec.normalizedAttach.dx,
      size.height * spec.normalizedAttach.dy,
    );
    final Paint sinusWash = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        center: Alignment(
          spec.normalizedAttach.dx * 2.0 - 1.0,
          spec.normalizedAttach.dy * 2.0 - 1.0,
        ),
        radius: 0.72,
        colors: <Color>[
          leafPalette.sinusShadow,
          leafPalette.sinusShadow.withValues(alpha: 0.0),
        ],
      ).createShader(Offset.zero & size);
    canvas.drawPath(contour, sinusWash);

    // Subtle luminous wash near the outer upper lobe for natural light fall.
    final Offset highlightCenter = Offset(
      size.width * (spec.isLeft ? 0.30 : 0.70),
      size.height * 0.28,
    );
    final Paint lightWash = Paint()
      ..style = PaintingStyle.fill
      ..shader =
          RadialGradient(
            colors: <Color>[
              palette.leafVeinHighlight,
              palette.leafVeinHighlight.withValues(alpha: 0.0),
            ],
          ).createShader(
            Rect.fromCircle(center: highlightCenter, radius: size.width * 0.44),
          );
    canvas.save();
    canvas.clipPath(contour);
    canvas.drawRect(Offset.zero & size, lightWash);

    // 7 radiating curved cream veins with calligraphic tapered thickness.
    final double thicknessScale = size.width / 152.0;
    final List<_VeinCurve> veins = _LeafGeometry.buildVeins(spec);
    for (final _VeinCurve vein in veins) {
      final Paint veinPaint = Paint()
        ..style = PaintingStyle.fill
        ..color = palette.leafVein.withValues(alpha: vein.opacity);
      final Path veinRibbon = _buildTaperedCubicRibbon(
        p0: Offset(vein.p0.dx * size.width, vein.p0.dy * size.height),
        p1: Offset(vein.p1.dx * size.width, vein.p1.dy * size.height),
        p2: Offset(vein.p2.dx * size.width, vein.p2.dy * size.height),
        p3: Offset(vein.p3.dx * size.width, vein.p3.dy * size.height),
        startWidth: vein.startWidth * thicknessScale,
        endWidth: vein.endWidth * thicknessScale,
        samples: vein.isPrimary ? 16 : 10,
      );
      canvas.drawPath(veinRibbon, veinPaint);
    }

    // Subtle petiole base knot tucked gently inside the sinus notch.
    final Paint knotPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = palette.leafVein.withValues(alpha: 0.58);
    canvas.drawCircle(sinusPos, 2.1 * thicknessScale, knotPaint);
    canvas.restore();

    // Very delicate botanical edge stroke so scalloped lobes read crisply.
    final Paint edgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85 * thicknessScale
      ..strokeJoin = StrokeJoin.round
      ..color = leafPalette.edge;
    canvas.drawPath(contour, edgePaint);

    if (isFlippedBlade) {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_VineLeafPainter oldDelegate) =>
      oldDelegate.spec != spec ||
      oldDelegate.palette.brightness != palette.brightness;
}

class _VineStemPainter extends CustomPainter {
  _VineStemPainter({
    required this.layout,
    required this.scale,
    required this.palette,
    required this.animatingIndex,
    required this.growthAnimation,
    this.reflowTransition,
    this.reflowAnimation,
    this.reflowCurve = Curves.easeInOutCubic,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final _VineLayout layout;
  final double scale;
  final BotanicalPalette palette;
  final int? animatingIndex;
  final Animation<double> growthAnimation;
  final _VineReflowTransition? reflowTransition;
  final Animation<double>? reflowAnimation;
  final Curve reflowCurve;

  @override
  void paint(Canvas canvas, Size size) {
    final _VineReflowFrame? frame = reflowTransition?.sample(
      reflowCurve.transform((reflowAnimation?.value ?? 1.0).clamp(0.0, 1.0)),
    );

    final double virtualHeight = frame?.virtualHeight ?? layout.virtualHeight;
    final Offset topNode = frame?.topNode ?? layout.topNode;
    final Offset addButtonOrigin =
        frame?.addButtonOrigin ?? layout.addButtonOrigin;
    final List<Offset> stemSamples = frame?.stemSamples ?? layout.stemSamples;
    final List<_LeafSpec> leaves = frame?.leafSpecs ?? layout.leaves;
    final List<_TendrilSpec> tendrils = frame?.tendrils ?? layout.tendrils;

    canvas.save();
    canvas.scale(scale, scale);

    // 1. Graceful tendrils tucked behind stem and petioles.
    for (final _TendrilSpec tendril in tendrils) {
      if (tendril.opacity > 0.004) {
        _paintTendril(canvas, tendril);
      }
    }

    // 2. Curved petioles joining the central stem to each leaf sinus.
    for (int i = 0; i < leaves.length; i++) {
      double progress = 1.0;
      if (animatingIndex == i) {
        progress = Curves.easeOutCubic.transform(
          (growthAnimation.value / 0.55).clamp(0.0, 1.0),
        );
      }
      if (progress > 0.001) {
        _paintPetiole(canvas, leaves[i], virtualHeight, progress);
      }
    }

    // 3. Thin curved twig from the upper stem node to "+ Nuova sezione".
    _paintAddTwig(canvas, topNode, addButtonOrigin, stemSamples);

    // 4. Continuous sinuous central stem tapering from bottom (16px) to tip.
    _paintCentralStem(canvas, stemSamples, topNode, virtualHeight);

    // 5. Little botanical sprout/bud at the apex of the vine.
    _paintTopBud(canvas, topNode);

    canvas.restore();
  }

  void _paintCentralStem(
    Canvas canvas,
    List<Offset> centerPoints,
    Offset topNode,
    double virtualHeight,
  ) {
    final int count = centerPoints.length;
    if (count < 2) {
      return;
    }

    final List<Offset> leftEdge = <Offset>[];
    final List<Offset> rightEdge = <Offset>[];
    final List<Offset> highlightLine = <Offset>[];

    const double maxHalfWidth = 8.4; // ~16.8px wide at bottom edge
    const double minHalfWidth = 2.2; // fuller apex avoids pinching near tip

    double minX = double.infinity;
    double maxX = double.negativeInfinity;

    for (int i = 0; i < count; i++) {
      final double t = i / (count - 1); // 0 = bottom edge, 1 = top node
      final double halfWidth =
          minHalfWidth +
          (maxHalfWidth - minHalfWidth) * math.pow(1.0 - t, 0.90);

      final Offset prev = centerPoints[math.max(0, i - 1)];
      final Offset next = centerPoints[math.min(count - 1, i + 1)];
      final Offset tangent = _normalize(next - prev);
      final Offset normal = Offset(-tangent.dy, tangent.dx);

      final Offset p = centerPoints[i];
      final Offset l = p + normal * halfWidth;
      final Offset r = p - normal * halfWidth;
      leftEdge.add(l);
      rightEdge.add(r);
      highlightLine.add(p + normal * (halfWidth * 0.34));
      if (l.dx < minX) minX = l.dx;
      if (r.dx < minX) minX = r.dx;
      if (l.dx > maxX) maxX = l.dx;
      if (r.dx > maxX) maxX = r.dx;
    }

    final Path stemPath = Path()..moveTo(leftEdge.first.dx, leftEdge.first.dy);
    for (int i = 1; i < leftEdge.length; i++) {
      stemPath.lineTo(leftEdge[i].dx, leftEdge[i].dy);
    }
    for (int i = rightEdge.length - 1; i >= 0; i--) {
      stemPath.lineTo(rightEdge[i].dx, rightEdge[i].dy);
    }
    stemPath.close();

    final Rect stemBounds = Rect.fromLTRB(
      minX,
      topNode.dy - 4.0,
      maxX,
      virtualHeight + 4.0,
    );

    final Paint stemFill = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          palette.stemHighlight,
          palette.stemMid,
          palette.stemDark,
        ],
        stops: const <double>[0.0, 0.52, 1.0],
      ).createShader(stemBounds);
    canvas.drawPath(stemPath, stemFill);

    // Subtle lengthwise painterly highlight (lumeggiatura).
    final Path hlPath = Path()
      ..moveTo(highlightLine.first.dx, highlightLine.first.dy);
    for (int i = 1; i < highlightLine.length; i++) {
      hlPath.lineTo(highlightLine[i].dx, highlightLine[i].dy);
    }
    final Paint hlPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.0
      ..color = palette.stemSheen;
    canvas.save();
    canvas.clipPath(stemPath);
    canvas.drawPath(hlPath, hlPaint);
    canvas.restore();

    // Very soft edge contour to seat the stem organically against the ground.
    final Paint outlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..strokeJoin = StrokeJoin.round
      ..color = palette.stemDark.withValues(alpha: 0.45);
    canvas.drawPath(stemPath, outlinePaint);
  }

  void _paintPetiole(
    Canvas canvas,
    _LeafSpec leaf,
    double virtualHeight,
    double progress,
  ) {
    final Offset start = leaf.petioleStart;
    final Offset end = leaf.petioleEnd;
    final double dx = end.dx - start.dx;
    final double dy = end.dy - start.dy;

    final Offset cp1 = Offset(start.dx + dx * 0.14, start.dy + dy * 0.56);
    final Offset cp2 = Offset(
      start.dx + dx * 0.62,
      end.dy + (leaf.isLeft ? 10.0 : 11.0),
    );

    final double heightRatio = (start.dy / math.max(1.0, virtualHeight)).clamp(
      0.0,
      1.0,
    );
    final double startWidth = 3.6 + 1.5 * heightRatio;
    const double endWidth = 2.1;

    final Path ribbon = _buildTaperedCubicRibbon(
      p0: start,
      p1: cp1,
      p2: cp2,
      p3: end,
      startWidth: startWidth,
      endWidth: endWidth,
      samples: 18,
      maxT: progress,
    );

    final Rect bounds = Rect.fromPoints(start, end).inflate(10.0);
    final Paint petiolePaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: <Color>[palette.stemDark, palette.stemMid, palette.stemLight],
      ).createShader(bounds);
    canvas.drawPath(ribbon, petiolePaint);

    // Subtle cream-sage highlight grazing the top side of each petiole.
    final Path centerLine = Path()
      ..moveTo(start.dx, start.dy)
      ..cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, end.dx, end.dy);
    final Paint sheenPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..strokeCap = StrokeCap.round
      ..color = palette.stemSheen.withValues(alpha: 0.72);

    if (progress < 0.999) {
      for (final PathMetric metric in centerLine.computeMetrics()) {
        canvas.drawPath(
          metric.extractPath(0.0, metric.length * progress),
          sheenPaint,
        );
      }
    } else {
      canvas.drawPath(centerLine, sheenPaint);
    }
  }

  void _paintAddTwig(
    Canvas canvas,
    Offset topNode,
    Offset addButtonOrigin,
    List<Offset> stemSamples,
  ) {
    final double startY = topNode.dy + 9.0;
    final Offset start = Offset(
      _VineLayout._sampleStemXAtY(stemSamples, startY),
      startY,
    );
    final Offset target = Offset(
      addButtonOrigin.dx + 5.0,
      addButtonOrigin.dy + 21.0,
    );
    final Offset cp1 = Offset(start.dx + 6.0, start.dy - 9.0);
    final Offset cp2 = Offset(target.dx - 11.0, target.dy + 8.0);

    final Path ribbon = _buildTaperedCubicRibbon(
      p0: start,
      p1: cp1,
      p2: cp2,
      p3: target,
      startWidth: 2.8,
      endWidth: 1.5,
      samples: 14,
    );

    canvas.drawPath(
      ribbon,
      Paint()
        ..style = PaintingStyle.fill
        ..color = palette.stemMid,
    );
  }

  void _paintTendril(Canvas canvas, _TendrilSpec tendril) {
    final Path fullPath = tendril.buildPath();
    final _TendrilRibbonResult? result = _buildTendrilRibbon(
      centerline: fullPath,
      anchor: tendril.anchor,
      baseWidth: tendril.effectiveBaseWidth,
      endWidth: 0.48,
    );
    if (result == null) {
      return;
    }

    final Color startColor = tendril.opacity >= 0.999
        ? palette.tendrilStart
        : palette.tendrilStart.withValues(
            alpha: palette.tendrilStart.a * tendril.opacity,
          );
    final Color endColor = tendril.opacity >= 0.999
        ? palette.tendrilEnd
        : palette.tendrilEnd.withValues(
            alpha: palette.tendrilEnd.a * tendril.opacity,
          );

    // Single filled non-zero ribbon with a smooth radial gradient avoids
    // overlapping round-cap alpha seams (dots) even where loops cross.
    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader =
          RadialGradient(
            center: Alignment.center,
            radius: 0.5,
            colors: <Color>[
              startColor,
              Color.lerp(startColor, endColor, 0.42)!,
              endColor,
            ],
            stops: const <double>[0.0, 0.58, 1.0],
          ).createShader(
            Rect.fromCircle(
              center: tendril.anchor,
              radius: math.max(12.0, result.maxDistance * 1.08),
            ),
          );

    canvas.drawPath(result.path, fillPaint);
  }

  void _paintTopBud(Canvas canvas, Offset node) {

    // Slender curving stem leading into the sprouting leaf.
    final Offset tipBase = Offset(node.dx - 2.0, node.dy - 10.0);
    final Path budStem = _buildTaperedCubicRibbon(
      p0: Offset(node.dx, node.dy + 4.0),
      p1: Offset(node.dx + 1.0, node.dy - 2.0),
      p2: Offset(node.dx - 1.5, node.dy - 6.0),
      p3: tipBase,
      startWidth: 3.4,
      endWidth: 1.5,
      samples: 10,
    );
    canvas.drawPath(
      budStem,
      Paint()
        ..style = PaintingStyle.fill
        ..color = palette.stemMid,
    );

    // Main sprouting little leaf pointing gently up-slightly-left.
    final BotanicalLeafPalette budPalette = palette.leafVariant(0);
    canvas.save();
    canvas.translate(tipBase.dx, tipBase.dy);
    canvas.rotate(-0.18);

    final Path budPath = Path()
      ..moveTo(0.0, 2.0)
      ..cubicTo(-5.0, 1.0, -9.5, -5.0, -8.5, -12.0)
      ..cubicTo(-10.5, -13.5, -8.5, -18.5, -6.0, -21.0)
      ..cubicTo(-4.0, -26.0, -1.5, -30.5, 0.0, -33.0)
      ..cubicTo(2.0, -29.5, 5.0, -24.5, 6.5, -19.5)
      ..cubicTo(9.5, -17.0, 10.5, -12.5, 8.2, -9.2)
      ..cubicTo(9.2, -4.5, 5.0, 0.8, 0.0, 2.0)
      ..close();

    const Rect budRect = Rect.fromLTWH(-11.0, -34.0, 22.0, 36.0);
    canvas.drawPath(
      budPath,
      Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[budPalette.light, budPalette.mid, budPalette.dark],
        ).createShader(budRect),
    );

    // Tiny delicate cream center vein + 2 side veins on the sprout leaf.
    final Paint budVein = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 0.9
      ..color = palette.leafVein.withValues(alpha: 0.65);
    canvas.drawLine(const Offset(0.0, 0.0), const Offset(-0.4, -26.0), budVein);
    canvas.drawLine(
      const Offset(-0.2, -10.0),
      const Offset(-5.5, -16.0),
      budVein,
    );
    canvas.drawLine(
      const Offset(-0.1, -13.0),
      const Offset(5.0, -17.5),
      budVein,
    );

    canvas.drawPath(
      budPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6
        ..color = budPalette.edge,
    );
    canvas.restore();

    // Small curling companion leaflet tucked at the bud's base.
    canvas.save();
    canvas.translate(tipBase.dx + 2.0, tipBase.dy + 1.0);
    canvas.rotate(0.55);
    final Path leaflet = Path()
      ..moveTo(0.0, 0.0)
      ..cubicTo(-3.5, -2.5, -4.5, -9.0, 0.0, -13.5)
      ..cubicTo(4.0, -9.0, 3.5, -2.5, 0.0, 0.0)
      ..close();
    canvas.drawPath(
      leaflet,
      Paint()
        ..style = PaintingStyle.fill
        ..color = budPalette.mid,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VineStemPainter oldDelegate) {
    return oldDelegate.layout != layout ||
        oldDelegate.scale != scale ||
        oldDelegate.palette.brightness != palette.brightness ||
        oldDelegate.animatingIndex != animatingIndex ||
        oldDelegate.reflowTransition != reflowTransition;
  }
}

/// Deterministic geometry and coordinate layout for the vine illustration.
class _VineLayout {
  const _VineLayout({
    required this.virtualHeight,
    required this.topNode,
    required this.addButtonOrigin,
    required this.leaves,
    required this.stemSamples,
    required this.tendrils,
  });

  final double virtualHeight;
  final Offset topNode;
  final Offset addButtonOrigin;
  final List<_LeafSpec> leaves;
  final List<Offset> stemSamples;
  final List<_TendrilSpec> tendrils;

  // Exact reference bounding boxes and sinus attachments in 448x480 space.
  static const List<Rect> _referenceBounds = <Rect>[
    Rect.fromLTRB(50.0, 30.0, 202.0, 151.0),
    Rect.fromLTRB(251.0, 90.0, 404.0, 215.0),
    Rect.fromLTRB(36.0, 171.0, 188.0, 296.0),
    Rect.fromLTRB(252.0, 233.0, 407.0, 360.0),
    Rect.fromLTRB(54.0, 315.0, 208.0, 443.0),
  ];

  static const List<Offset> _referenceAttachments = <Offset>[
    Offset(170.0, 97.0),
    Offset(282.0, 160.0),
    Offset(157.0, 240.0),
    Offset(285.0, 302.0),
    Offset(174.0, 385.0),
  ];

  static const double _maxLeafSizeExtra = 0.22;
  static const double _minSameSideGap = 18.0;
  static const double _minTopMargin = 12.0;
  static const double _minStepAttachY = 36.0;
  static const double _leftMinX = 6.0;
  static const double _leftMaxRight = 214.0;
  static const double _rightMinLeft = 244.0;
  static const double _rightMaxRight = 442.0;

  /// Moderate, saturating leaf scale factor derived from note count.
  /// Returns 1.0 for 0 (or negative) notes and saturates strictly below 1.22x.
  static double leafSizeFactorForCount(int count) {
    if (count <= 0) {
      return 1.0;
    }
    final double progress = 1.0 - 1.0 / (1.0 + math.log(1 + count) * 0.55);
    return 1.0 + _maxLeafSizeExtra * progress;
  }

  static _VineLayout compute({
    required int count,
    required double availableVirtualHeight,
    required double scale,
    List<int> leafCounts = const <int>[],
  }) {
    if (count == 0) {
      final double height = math.max(260.0, availableVirtualHeight);
      final Offset topNode = Offset(228.0, math.min(92.0, height * 0.28));
      final Offset addButtonOrigin = Offset(244.0, topNode.dy - 35.0);
      final List<Offset> stemSamples = _sampleStemSpline(<Offset>[
        Offset(222.0, height + 2.0),
        Offset(235.0, height * 0.72),
        Offset(211.0, height * 0.46),
        Offset(231.0, topNode.dy + 42.0),
        topNode,
      ], 12);
      return _VineLayout(
        virtualHeight: height,
        topNode: topNode,
        addButtonOrigin: addButtonOrigin,
        leaves: const <_LeafSpec>[],
        stemSamples: stemSamples,
        tendrils: _buildTendrils(
          leaves: const <_LeafSpec>[],
          stemSamples: stemSamples,
          virtualHeight: height,
          topNode: topNode,
          addButtonOrigin: addButtonOrigin,
        ),
      );
    }

    // 1. Compute base (natural) leaf rectangles and attachment points, scaled
    //    moderately by note count around each leaf's basal sinus fold.
    final List<Rect> baseBounds = <Rect>[];
    final List<Offset> baseAttach = <Offset>[];
    final List<double> leafFactors = <double>[];
    bool allBaseline = true;

    for (int i = 0; i < count; i++) {
      final bool isLeft = i.isEven;
      final Rect rawRect;
      final Offset rawAttach;
      if (i < 5) {
        rawRect = _referenceBounds[i];
        rawAttach = _referenceAttachments[i];
      } else {
        final double prevAttachY = baseAttach[i - 1].dy;
        final double stepY = isLeft ? 81.0 : 64.0;
        final double attachY = prevAttachY + stepY;

        // Gentle deterministic horizontal offset keeping alternating leaves clear.
        final double jitterX = ((i * 19) % 15 - 7).toDouble();
        final double width = isLeft ? 153.0 : 154.0;
        final double height = 126.0 + ((i * 7) % 4);
        final double left = isLeft
            ? (46.0 + jitterX).clamp(32.0, 58.0)
            : (251.0 + jitterX * 0.5).clamp(246.0, 258.0);
        final double top = attachY - height * 0.55;
        final double attachX = isLeft
            ? left + width * 0.785
            : left + width * 0.215;

        rawRect = Rect.fromLTWH(left, top, width, height);
        rawAttach = Offset(attachX, attachY);
      }

      final int noteCount = i < leafCounts.length ? leafCounts[i] : 0;
      final double factor = leafSizeFactorForCount(noteCount);
      leafFactors.add(factor);

      Rect scaledRect = rawRect;
      Offset scaledAttach = rawAttach;
      if (factor > 1.0) {
        allBaseline = false;
        final double normX = (rawAttach.dx - rawRect.left) / rawRect.width;
        final double normY = (rawAttach.dy - rawRect.top) / rawRect.height;
        final double newWidth = rawRect.width * factor;
        final double newHeight = rawRect.height * factor;
        double newLeft = rawAttach.dx - newWidth * normX;
        final double newTop = rawAttach.dy - newHeight * normY;

        // Keep enlarged leaves strictly inside their side lane so they never
        // overlap the central stem, opposite leaves, or canvas edges.
        double shiftX = 0.0;
        if (isLeft) {
          if (newLeft + newWidth > _leftMaxRight) {
            shiftX = _leftMaxRight - (newLeft + newWidth);
          }
          if (newLeft + shiftX < _leftMinX) {
            shiftX = _leftMinX - newLeft;
          }
        } else {
          if (newLeft < _rightMinLeft) {
            shiftX = _rightMinLeft - newLeft;
          }
          if (newLeft + shiftX + newWidth > _rightMaxRight) {
            shiftX = _rightMaxRight - (newLeft + newWidth);
          }
        }
        newLeft += shiftX;
        scaledRect = Rect.fromLTWH(newLeft, newTop, newWidth, newHeight);
        scaledAttach = Offset(rawAttach.dx + shiftX, rawAttach.dy);
      }

      baseBounds.add(scaledRect);
      baseAttach.add(scaledAttach);
    }

    // Enforce vertical separation and top clearance while keeping baseline
    // (all-zero counts) pixel-identical to the reference layout.
    if (!allBaseline) {
      double extraShiftY = 0.0;
      if (baseBounds.first.top < _minTopMargin) {
        extraShiftY = _minTopMargin - baseBounds.first.top;
      }
      for (int i = 0; i < count; i++) {
        Rect b = baseBounds[i].shift(Offset(0.0, extraShiftY));
        Offset a = baseAttach[i].translate(0.0, extraShiftY);

        if (i >= 1) {
          final double minAttachY = baseAttach[i - 1].dy + _minStepAttachY;
          if (a.dy < minAttachY) {
            final double push = minAttachY - a.dy;
            extraShiftY += push;
            b = b.shift(Offset(0.0, push));
            a = a.translate(0.0, push);
          }
        }
        if (i == 1) {
          final double minLeaf1Top = baseAttach[0].dy - 14.0;
          if (b.top < minLeaf1Top) {
            final double push = minLeaf1Top - b.top;
            extraShiftY += push;
            b = b.shift(Offset(0.0, push));
            a = a.translate(0.0, push);
          }
        }
        if (i >= 2) {
          final double minTop = baseBounds[i - 2].bottom + _minSameSideGap;
          if (b.top < minTop) {
            final double push = minTop - b.top;
            extraShiftY += push;
            b = b.shift(Offset(0.0, push));
            a = a.translate(0.0, push);
          }
        }

        baseBounds[i] = b;
        baseAttach[i] = a;
      }
    }

    final bool lastIsRight = (count - 1).isOdd;
    final double baseBottomMargin = count == 5 && allBaseline
        ? 37.0
        : (count > 5 || lastIsRight)
        ? math.max(76.0, 92.0 / scale)
        : 48.0;

    final double naturalHeight = baseBounds.last.bottom + baseBottomMargin;
    final double extra = math.max(0.0, availableVirtualHeight - naturalHeight);

    // 2. Distribute extra vertical space smoothly into top margin & inter-leaf
    //    gaps so short vines fill taller screens without distorting leaf shapes.
    final double topShift = count <= 2
        ? math.min(extra * 0.18, 60.0)
        : math.min(extra * 0.13, 48.0);
    final double remainingForGaps = math.max(0.0, extra - topShift);
    final double perGapExtra = count > 1
        ? math.min(remainingForGaps / (count - 1), count <= 3 ? 152.0 : 68.0)
        : 0.0;

    final double virtualHeight = math.max(
      naturalHeight,
      availableVirtualHeight,
    );

    final List<Rect> shiftedBounds = <Rect>[];
    final List<Offset> shiftedAttach = <Offset>[];
    for (int i = 0; i < count; i++) {
      final double dy = topShift + i * perGapExtra;
      shiftedBounds.add(baseBounds[i].shift(Offset(0.0, dy)));
      shiftedAttach.add(baseAttach[i].translate(0.0, dy));
    }

    // 3. Position the top node & "+ Nuova sezione" button relative to leaf 0.
    final Offset topNode = Offset(228.0, shiftedAttach.first.dy - 32.0);
    final Offset addButtonOrigin = Offset(244.0, topNode.dy - 35.0);

    // 4. Construct smooth sinuous stem knots and sample once (monotone Y).
    final List<Offset> stemKnots = _buildStemKnots(
      shiftedAttach: shiftedAttach,
      topNode: topNode,
      virtualHeight: virtualHeight,
      isReferenceFive: count == 5 && extra < 1.0 && allBaseline,
    );
    final List<Offset> stemSamples = _sampleStemSpline(stemKnots, 12);

    // 5. Build final leaf specs with petiole anchor points on the stem curve.
    final List<_LeafSpec> leaves = <_LeafSpec>[];
    for (int i = 0; i < count; i++) {
      final bool isLeft = i.isEven;
      final Rect bounds = shiftedBounds[i];
      final Offset attach = shiftedAttach[i];
      final double petioleDeltaY = isLeft ? 40.0 : 41.0;
      final double stemY = math.min(
        virtualHeight - 8.0,
        attach.dy + petioleDeltaY,
      );
      final double stemX = _sampleStemXAtY(stemSamples, stemY);

      final Offset normAttach = Offset(
        (attach.dx - bounds.left) / bounds.width,
        (attach.dy - bounds.top) / bounds.height,
      );

      // Extend petiole slightly past the sinus notch (behind leaf) to prevent
      // any hairline subpixel seam on fractional device pixel ratios.
      final Offset petioleEnd = Offset(
        attach.dx + (isLeft ? -3.0 : 3.0),
        attach.dy - 1.5,
      );

      leaves.add(
        _LeafSpec(
          index: i,
          isLeft: isLeft,
          bounds: bounds,
          attachPoint: attach,
          normalizedAttach: normAttach,
          petioleStart: Offset(stemX, stemY),
          petioleEnd: petioleEnd,
          variantIndex: i % 5,
          sizeFactor: leafFactors[i],
        ),
      );
    }

    final List<_TendrilSpec> tendrils = _buildTendrils(
      leaves: leaves,
      stemSamples: stemSamples,
      virtualHeight: virtualHeight,
      topNode: topNode,
      addButtonOrigin: addButtonOrigin,
    );

    return _VineLayout(
      virtualHeight: virtualHeight,
      topNode: topNode,
      addButtonOrigin: addButtonOrigin,
      leaves: leaves,
      stemSamples: stemSamples,
      tendrils: tendrils,
    );
  }

  static List<Offset> _buildStemKnots({
    required List<Offset> shiftedAttach,
    required Offset topNode,
    required double virtualHeight,
    required bool isReferenceFive,
  }) {
    if (isReferenceFive) {
      // Exact reference S-curve matching stile_homepage.png.
      return const <Offset>[
        Offset(222.0, 482.0),
        Offset(226.0, 446.0),
        Offset(232.0, 405.0),
        Offset(221.0, 355.0),
        Offset(215.0, 308.0),
        Offset(219.0, 266.0),
        Offset(230.0, 218.0),
        Offset(225.0, 162.0),
        Offset(219.0, 118.0),
        Offset(223.0, 86.0),
        Offset(228.0, 65.0),
      ];
    }

    final bool lastIsLeft = (shiftedAttach.length - 1).isEven;
    final double bottomLeafY = shiftedAttach.last.dy;
    final double tailSpan = virtualHeight - bottomLeafY;

    final List<Offset> knots = <Offset>[
      Offset(lastIsLeft ? 226.0 : 220.0, virtualHeight + 2.0),
    ];

    if (tailSpan > 150.0) {
      knots.add(
        Offset(lastIsLeft ? 210.0 : 236.0, virtualHeight - tailSpan * 0.44),
      );
    }

    // Rhythmic sway opposite each leaf petiole from bottom to top.
    for (int i = shiftedAttach.length - 1; i >= 0; i--) {
      final bool isLeft = i.isEven;
      final double y = shiftedAttach[i].dy + (isLeft ? 20.0 : 22.0);
      final double x = isLeft ? 236.0 : 210.0;
      if (y < knots.last.dy - 18.0 && y > topNode.dy + 24.0) {
        knots.add(Offset(x, y));
      }
    }

    knots.add(topNode);
    return knots;
  }

  /// Binary search for stem center X at [y] over strictly decreasing samples.
  static double _sampleStemXAtY(List<Offset> samples, double y) {
    if (samples.isEmpty) {
      return 224.0;
    }
    if (y >= samples.first.dy) {
      return samples.first.dx;
    }
    if (y <= samples.last.dy) {
      return samples.last.dx;
    }
    int low = 0;
    int high = samples.length - 1;
    while (low + 1 < high) {
      final int mid = (low + high) >> 1;
      if (samples[mid].dy > y) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final Offset a = samples[low];
    final Offset b = samples[high];
    final double span = b.dy - a.dy;
    if (span.abs() < 1e-4) {
      return (a.dx + b.dx) * 0.5;
    }
    final double t = ((y - a.dy) / span).clamp(0.0, 1.0);
    return a.dx + (b.dx - a.dx) * t;
  }

  static List<_TendrilSpec> _buildTendrils({
    required List<_LeafSpec> leaves,
    required List<Offset> stemSamples,
    required double virtualHeight,
    required Offset topNode,
    required Offset addButtonOrigin,
  }) {
    Offset stemAt(double y) {
      final double clampedY = stemSamples.isEmpty
          ? y
          : y.clamp(stemSamples.last.dy, stemSamples.first.dy);
      return Offset(_sampleStemXAtY(stemSamples, clampedY), clampedY);
    }

    if (leaves.isEmpty) {
      return <_TendrilSpec>[
        _TendrilSpec(
          anchor: stemAt(virtualHeight * 0.45),
          baseWidth: 2.0,
          style: _TendrilStyle.upperLeft,
        ),
        _TendrilSpec(
          anchor: stemAt(virtualHeight * 0.72),
          baseWidth: 2.2,
          style: _TendrilStyle.lowerRight,
        ),
      ];
    }

    // Precompute actual leaf contour polygons so tendrils never dive under a
    // leaf lobe at any viewport size or section count.
    final List<_LeafContourCache> leafContours = leaves
        .map(_LeafContourCache.fromLeaf)
        .toList(growable: false);

    final Rect addButtonExclusion = Rect.fromLTWH(
      addButtonOrigin.dx - 8.0,
      addButtonOrigin.dy - 12.0,
      196.0,
      58.0,
    );

    const double minLeafMargin = 5.0;
    const double minEdgeMargin = 10.0;
    const double virtualWidth = 448.0;

    final List<_TendrilSpec> tendrils = <_TendrilSpec>[];

    bool isCandidateClear(_TendrilSpec candidate) {
      final Path path = candidate.buildPath();
      final List<PathMetric> metrics = path.computeMetrics().toList(
        growable: false,
      );
      if (metrics.isEmpty) {
        return false;
      }

      for (final PathMetric metric in metrics) {
        final double length = metric.length;
        if (length <= 1.0) {
          continue;
        }
        final int samples = math.max(32, math.min(72, (length / 3.0).ceil()));
        for (int i = 0; i <= samples; i++) {
          final double t = i / samples;
          final double distAlong = length * t;
          // Skip root portion tucked inside the central stem body.
          if (distAlong < 4.5) {
            continue;
          }
          final Tangent? tangent = metric.getTangentForOffset(distAlong);
          if (tangent == null) {
            continue;
          }
          final Offset pt = tangent.position;
          final double halfWidth =
              0.5 *
              (0.48 +
                  (candidate.effectiveBaseWidth - 0.48) *
                      math.pow(1.0 - t, 0.85));

          if (pt.dx - halfWidth < minEdgeMargin ||
              pt.dx + halfWidth > virtualWidth - minEdgeMargin ||
              pt.dy - halfWidth < topNode.dy + 14.0 ||
              pt.dy + halfWidth > virtualHeight - 12.0) {
            return false;
          }

          if (addButtonExclusion.inflate(halfWidth).contains(pt)) {
            return false;
          }

          final double required = minLeafMargin + halfWidth;
          for (final _LeafContourCache cache in leafContours) {
            if (!cache.expandedBounds.contains(pt)) {
              continue;
            }
            if (cache.contour.contains(pt)) {
              return false;
            }
            if (cache.distanceToPoint(pt) < required) {
              return false;
            }
          }
        }
      }
      return true;
    }

    _TendrilSpec? fitTendril({
      required double preferredY,
      required List<double> yOffsets,
      required List<double> scales,
      required _TendrilStyle style,
      required double baseWidth,
    }) {
      for (final double scale in scales) {
        for (final double dy in yOffsets) {
          final double y = (preferredY + dy).clamp(
            stemSamples.isEmpty ? preferredY : stemSamples.last.dy + 16.0,
            stemSamples.isEmpty ? preferredY : stemSamples.first.dy - 14.0,
          );
          final _TendrilSpec candidate = _TendrilSpec(
            anchor: stemAt(y),
            baseWidth: baseWidth,
            style: style,
            curveScale: scale,
          );
          if (isCandidateClear(candidate)) {
            return candidate;
          }
        }
      }
      return null;
    }

    final List<double> bayScales = <double>[
      1.0,
      0.92,
      0.84,
      0.76,
      0.68,
      0.60,
      0.52,
    ];
    final List<double> bayOffsets = <double>[
      0.0,
      6.0,
      -6.0,
      12.0,
      -12.0,
      18.0,
      -18.0,
    ];
    final List<double> trailingScales = <double>[1.0, 0.90, 0.80, 0.70, 0.60];
    final List<double> trailingOffsets = <double>[
      0.0,
      8.0,
      -6.0,
      16.0,
      -12.0,
      24.0,
    ];

    // 1. Place graceful bay tendrils between consecutive same-side leaves.
    for (int i = 0; i + 2 < leaves.length; i++) {
      final _LeafSpec upper = leaves[i];
      final _LeafSpec lower = leaves[i + 2];
      final bool isLeftSide = upper.isLeft;
      final double midY =
          upper.bounds.bottom + (lower.bounds.top - upper.bounds.bottom) * 0.50;
      final double preferredY = isLeftSide ? midY + 12.0 : midY - 2.0;
      final _TendrilStyle style = isLeftSide
          ? _TendrilStyle.upperLeft
          : _TendrilStyle.midRight;
      final double baseWidth = isLeftSide ? 2.0 : 1.9;

      final _TendrilSpec? placed = fitTendril(
        preferredY: preferredY,
        yOffsets: bayOffsets,
        scales: bayScales,
        style: style,
        baseWidth: baseWidth,
      );
      if (placed != null) {
        tendrils.add(placed);
      }
    }

    // 2. Trailing lower tendril on the open side opposite the very last leaf
    //    (matching stile_homepage.png without ever colliding with a next leaf).
    if (leaves.length == 1) {
      final _TendrilSpec? placed = fitTendril(
        preferredY: leaves.first.petioleStart.dy - 32.0,
        yOffsets: trailingOffsets,
        scales: trailingScales,
        style: _TendrilStyle.lowerRight,
        baseWidth: 2.25,
      );
      if (placed != null) {
        tendrils.add(placed);
      }
    } else {
      final _LeafSpec last = leaves.last;
      final bool openIsRight = last.isLeft;
      final _LeafSpec prevOpposite = leaves[leaves.length - 2];
      final double preferredY = math.max(
        last.petioleStart.dy - 34.0,
        prevOpposite.bounds.bottom + 24.0,
      );
      final _TendrilSpec? placed = fitTendril(
        preferredY: preferredY,
        yOffsets: trailingOffsets,
        scales: trailingScales,
        style: openIsRight ? _TendrilStyle.lowerRight : _TendrilStyle.lowerLeft,
        baseWidth: openIsRight ? 2.35 : 2.2,
      );
      if (placed != null) {
        tendrils.add(placed);
      }

      // On very sparse 2-leaf vines, also add an airy upper-left curl if open.
      if (leaves.length == 2) {
        final _TendrilSpec? upperCurl = fitTendril(
          preferredY: leaves[0].bounds.bottom + 48.0,
          yOffsets: bayOffsets,
          scales: bayScales,
          style: _TendrilStyle.upperLeft,
          baseWidth: 2.0,
        );
        if (upperCurl != null) {
          tendrils.add(upperCurl);
        }
      }
    }

    return tendrils;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! _VineLayout) {
      return false;
    }
    if (other.virtualHeight != virtualHeight ||
        other.topNode != topNode ||
        other.addButtonOrigin != addButtonOrigin ||
        other.leaves.length != leaves.length ||
        other.tendrils.length != tendrils.length) {
      return false;
    }
    for (int i = 0; i < leaves.length; i++) {
      if (other.leaves[i] != leaves[i]) {
        return false;
      }
    }
    for (int i = 0; i < tendrils.length; i++) {
      if (other.tendrils[i] != tendrils[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    virtualHeight,
    topNode,
    addButtonOrigin,
    leaves.length,
    leaves.isEmpty ? 0 : leaves.last.bounds,
  );
}

class _LeafSpec {
  const _LeafSpec({
    required this.index,
    required this.isLeft,
    required this.bounds,
    required this.attachPoint,
    required this.normalizedAttach,
    required this.petioleStart,
    required this.petioleEnd,
    required this.variantIndex,
    this.sizeFactor = 1.0,
    this.shapeSeed,
    this.sideFlip,
    this.flipScaleX = 1.0,
    this.variantWeights,
  });

  final int index;
  final bool isLeft;
  final Rect bounds;
  final Offset attachPoint;
  final Offset normalizedAttach;
  final Offset petioleStart;
  final Offset petioleEnd;
  final int variantIndex;
  final double sizeFactor;
  final double? shapeSeed;
  final double? sideFlip;
  final double flipScaleX;
  final List<double>? variantWeights;

  double get effectiveShapeSeed =>
      shapeSeed ?? (((index * 37) % 11 - 5) / 5.0);

  double get effectiveSideFlip => sideFlip ?? (isLeft ? 0.0 : 1.0);

  Offset get canonicalSinus => Offset(
    isLeft ? normalizedAttach.dx : 1.0 - normalizedAttach.dx,
    normalizedAttach.dy,
  );

  List<double> effectiveVariantWeights(int paletteCount) {
    final List<double>? existing = variantWeights;
    if (existing != null) {
      return existing;
    }
    final List<double> weights = List<double>.filled(paletteCount, 0.0);
    if (paletteCount > 0) {
      weights[variantIndex % paletteCount] = 1.0;
    }
    return weights;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _LeafSpec &&
        other.index == index &&
        other.isLeft == isLeft &&
        other.bounds == bounds &&
        other.attachPoint == attachPoint &&
        other.normalizedAttach == normalizedAttach &&
        other.petioleStart == petioleStart &&
        other.petioleEnd == petioleEnd &&
        other.variantIndex == variantIndex &&
        other.sizeFactor == sizeFactor &&
        other.shapeSeed == shapeSeed &&
        other.flipScaleX == flipScaleX &&
        listEquals(other.variantWeights, variantWeights);
  }

  @override
  int get hashCode => Object.hash(
    index,
    isLeft,
    bounds,
    attachPoint,
    normalizedAttach,
    petioleStart,
    petioleEnd,
    variantIndex,
    sizeFactor,
    shapeSeed,
    flipScaleX,
    variantWeights == null ? 0 : Object.hashAll(variantWeights!),
  );
}

class _LeafContourCache {
  _LeafContourCache({
    required this.contour,
    required this.expandedBounds,
    required this.polygon,
  });

  factory _LeafContourCache.fromLeaf(_LeafSpec leaf) {
    final Path localContour = _LeafGeometry.buildContour(
      leaf.bounds.size,
      leaf,
    );
    final Path contour = localContour.shift(leaf.bounds.topLeft);
    final List<Offset> polygon = <Offset>[];
    for (final PathMetric metric in contour.computeMetrics()) {
      final double length = metric.length;
      if (length <= 1.0) {
        continue;
      }
      const int segments = 48;
      for (int i = 0; i < segments; i++) {
        final Tangent? tangent = metric.getTangentForOffset(
          length * (i / segments),
        );
        if (tangent != null) {
          polygon.add(tangent.position);
        }
      }
    }
    return _LeafContourCache(
      contour: contour,
      expandedBounds: leaf.bounds.inflate(14.0),
      polygon: polygon,
    );
  }

  final Path contour;
  final Rect expandedBounds;
  final List<Offset> polygon;

  double distanceToPoint(Offset pt) {
    final int n = polygon.length;
    if (n == 0) {
      return double.infinity;
    }
    double bestSq = double.infinity;
    for (int i = 0; i < n; i++) {
      final Offset a = polygon[i];
      final Offset b = polygon[(i + 1) % n];
      final double sq = _distanceToSegmentSquared(pt, a, b);
      if (sq < bestSq) {
        bestSq = sq;
      }
    }
    return math.sqrt(bestSq);
  }
}

double _distanceToSegmentSquared(Offset p, Offset a, Offset b) {
  final double dx = b.dx - a.dx;
  final double dy = b.dy - a.dy;
  final double lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-6) {
    final double ex = p.dx - a.dx;
    final double ey = p.dy - a.dy;
    return ex * ex + ey * ey;
  }
  final double t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq).clamp(
    0.0,
    1.0,
  );
  final double px = a.dx + t * dx;
  final double py = a.dy + t * dy;
  final double ex = p.dx - px;
  final double ey = p.dy - py;
  return ex * ex + ey * ey;
}

class _TendrilSpec {
  const _TendrilSpec({
    required this.anchor,
    required this.baseWidth,
    required this.style,
    this.curveScale = 1.0,
    this.opacity = 1.0,
  });

  final Offset anchor;
  final double baseWidth;
  final _TendrilStyle style;
  final double curveScale;
  final double opacity;

  /// Slightly slims scaled-down tendrils so proportions stay botanical.
  double get effectiveBaseWidth => baseWidth * (0.76 + 0.24 * curveScale);

  Path buildPath() {
    final double x = anchor.dx;
    final double y = anchor.dy;
    final double s = curveScale;
    final Path p = Path()..moveTo(x, y);

    switch (style) {
      case _TendrilStyle.upperLeft:
        p
          ..cubicTo(
            x - 4.0 * s,
            y - 18.0 * s,
            x - 24.0 * s,
            y - 20.0 * s,
            x - 27.0 * s,
            y - 3.0 * s,
          )
          ..cubicTo(
            x - 29.0 * s,
            y + 9.0 * s,
            x - 15.0 * s,
            y + 10.0 * s,
            x - 14.0 * s,
            y - 1.0 * s,
          )
          ..cubicTo(
            x - 13.0 * s,
            y - 12.0 * s,
            x - 28.0 * s,
            y - 14.0 * s,
            x - 38.0 * s,
            y - 22.0 * s,
          )
          ..cubicTo(
            x - 42.0 * s,
            y - 25.0 * s,
            x - 43.0 * s,
            y - 28.0 * s,
            x - 42.0 * s,
            y - 30.0 * s,
          );
      case _TendrilStyle.midRight:
        p
          ..cubicTo(
            x + 2.0 * s,
            y - 19.0 * s,
            x + 20.0 * s,
            y - 26.0 * s,
            x + 31.0 * s,
            y - 16.0 * s,
          )
          ..cubicTo(
            x + 41.0 * s,
            y - 8.0 * s,
            x + 39.0 * s,
            y + 7.0 * s,
            x + 28.0 * s,
            y + 7.0 * s,
          )
          ..cubicTo(
            x + 19.0 * s,
            y + 7.0 * s,
            x + 19.0 * s,
            y - 6.0 * s,
            x + 29.0 * s,
            y - 9.0 * s,
          )
          ..cubicTo(
            x + 37.0 * s,
            y - 11.0 * s,
            x + 44.0 * s,
            y - 7.0 * s,
            x + 48.0 * s,
            y + 1.0 * s,
          );
      case _TendrilStyle.lowerRight:
        p
          ..cubicTo(
            x + 12.0 * s,
            y - 22.0 * s,
            x + 44.0 * s,
            y - 28.0 * s,
            x + 54.0 * s,
            y - 4.0 * s,
          )
          ..cubicTo(
            x + 61.0 * s,
            y + 14.0 * s,
            x + 44.0 * s,
            y + 32.0 * s,
            x + 31.0 * s,
            y + 24.0 * s,
          )
          ..cubicTo(
            x + 20.0 * s,
            y + 17.0 * s,
            x + 24.0 * s,
            y - 2.0 * s,
            x + 39.0 * s,
            y - 5.0 * s,
          )
          ..cubicTo(
            x + 56.0 * s,
            y - 8.0 * s,
            x + 76.0 * s,
            y - 2.0 * s,
            x + 86.0 * s,
            y - 18.0 * s,
          );
      case _TendrilStyle.lowerLeft:
        p
          ..cubicTo(
            x - 10.0 * s,
            y - 18.0 * s,
            x - 36.0 * s,
            y - 22.0 * s,
            x - 44.0 * s,
            y - 2.0 * s,
          )
          ..cubicTo(
            x - 50.0 * s,
            y + 12.0 * s,
            x - 35.0 * s,
            y + 26.0 * s,
            x - 24.0 * s,
            y + 18.0 * s,
          )
          ..cubicTo(
            x - 16.0 * s,
            y + 11.0 * s,
            x - 20.0 * s,
            y - 4.0 * s,
            x - 33.0 * s,
            y - 6.0 * s,
          )
          ..cubicTo(
            x - 45.0 * s,
            y - 8.0 * s,
            x - 58.0 * s,
            y - 14.0 * s,
            x - 62.0 * s,
            y - 24.0 * s,
          );
    }
    return p;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _TendrilSpec &&
        other.anchor == anchor &&
        other.baseWidth == baseWidth &&
        other.style == style &&
        other.curveScale == curveScale &&
        other.opacity == opacity;
  }

  @override
  int get hashCode => Object.hash(anchor, baseWidth, style, curveScale, opacity);
}

enum _TendrilStyle { upperLeft, midRight, lowerRight, lowerLeft }

class _VeinCurve {
  const _VeinCurve({
    required this.p0,
    required this.p1,
    required this.p2,
    required this.p3,
    required this.startWidth,
    required this.endWidth,
    required this.opacity,
    this.isPrimary = false,
  });

  final Offset p0;
  final Offset p1;
  final Offset p2;
  final Offset p3;
  final double startWidth;
  final double endWidth;
  final double opacity;
  final bool isPrimary;
}

abstract final class _LeafGeometry {
  /// Builds an organic cordate vine leaf contour with subtle asymmetric margin
  /// ripples and a crisp outer apex tip inside [size].
  static Path buildContour(Size size, _LeafSpec spec) {
    final double w = size.width;
    final double h = size.height;
    final bool mirror = !spec.isLeft;

    // Subtle deterministic asymmetric variation per leaf within bounds.
    final double v = spec.effectiveShapeSeed; // -1..1
    final double r1 = v * 0.016;
    final double r2 = -v * 0.014;
    final double tipY = (0.27 + r2 * 0.7).clamp(0.245, 0.295);

    double px(double x) => (mirror ? (1.0 - x) : x) * w;
    double py(double y) => y * h;

    final double sx = spec.isLeft
        ? spec.normalizedAttach.dx
        : 1.0 - spec.normalizedAttach.dx;
    final double sy = spec.normalizedAttach.dy;

    return Path()
      ..moveTo(px(sx), py(sy))
      // 1. Basal sinus curving up to the upper stem-side lobe.
      ..cubicTo(
        px(0.84),
        py(0.44),
        px(0.99),
        py(0.38),
        px(0.975),
        py((0.25 + r1).clamp(0.21, 0.29)),
      )
      // 2. Upper basal shoulder rising into the wavy crown.
      ..cubicTo(
        px(0.96),
        py(0.11),
        px(0.80),
        py((0.11 + r2).clamp(0.08, 0.14)),
        px(0.68),
        py(0.045),
      )
      // 3. Asymmetric crown lobe dipping gently toward the shoulder.
      ..cubicTo(
        px(0.56),
        py(0.004),
        px(0.44),
        py(0.015),
        px(0.34),
        py((0.105 + r1 * 0.9).clamp(0.075, 0.135)),
      )
      // 4. Outer upper margin rippling inward toward a sharper apex tip.
      ..cubicTo(
        px(0.23),
        py(0.19),
        px(0.12),
        py((0.15 + r2 * 0.8).clamp(0.12, 0.18)),
        px(0.002),
        py(tipY),
      )
      // 5. Crisp drop below the tip into a softly rippled outer edge.
      ..cubicTo(
        px(0.045),
        py(tipY + 0.085),
        px(0.135),
        py(0.43),
        px((0.105 + r1 * 0.8).clamp(0.08, 0.135)),
        py(0.525),
      )
      // 6. Mid-outer undulating lobe turning inward.
      ..cubicTo(
        px(0.085),
        py(0.61),
        px(0.165),
        py((0.64 + r2).clamp(0.60, 0.68)),
        px(0.205),
        py(0.735),
      )
      // 7. Lower-outer margin swelling to the bottom belly.
      ..cubicTo(
        px(0.25),
        py(0.835),
        px(0.38),
        py(0.885),
        px(0.475),
        py((0.975 + r1 * 0.4).clamp(0.955, 0.995)),
      )
      // 8. Broad bottom lobe sweeping up toward the lower basal wave.
      ..cubicTo(
        px(0.58),
        py(0.996),
        px(0.72),
        py(0.96),
        px(0.805),
        py((0.86 + r2 * 0.7).clamp(0.83, 0.89)),
      )
      // 9. Plump lower cordate lobe returning deep into the basal sinus.
      ..cubicTo(px(0.90), py(0.745), px(0.89), py(0.595), px(sx), py(sy))
      ..close();
  }

  /// Builds 7 primary curved radiating veins plus delicate secondary veinlets.
  static List<_VeinCurve> buildVeins(_LeafSpec spec) {
    final bool mirror = !spec.isLeft;
    Offset pt(double x, double y) => Offset(mirror ? 1.0 - x : x, y);

    final double sx = spec.isLeft
        ? spec.normalizedAttach.dx
        : 1.0 - spec.normalizedAttach.dx;
    final double sy = spec.normalizedAttach.dy;
    final Offset root = pt(sx, sy);

    return <_VeinCurve>[
      // 1. Main midrib curving strongly to the crisp outer apex tip.
      _VeinCurve(
        p0: root,
        p1: pt(0.56, 0.50),
        p2: pt(0.31, 0.31),
        p3: pt(0.04, 0.275),
        startWidth: 3.05,
        endWidth: 0.55,
        opacity: 0.66,
        isPrimary: true,
      ),
      // 2. Upper-outer vein toward upper shoulder lobe.
      _VeinCurve(
        p0: root,
        p1: pt(0.58, 0.44),
        p2: pt(0.44, 0.22),
        p3: pt(0.24, 0.145),
        startWidth: 2.28,
        endWidth: 0.42,
        opacity: 0.56,
        isPrimary: true,
      ),
      // 3. Upper crown vein toward top lobe.
      _VeinCurve(
        p0: root,
        p1: pt(0.66, 0.38),
        p2: pt(0.62, 0.17),
        p3: pt(0.50, 0.065),
        startWidth: 2.02,
        endWidth: 0.42,
        opacity: 0.54,
        isPrimary: true,
      ),
      // 4. Upper basal vein into upper stem-side lobe.
      _VeinCurve(
        p0: root,
        p1: pt(0.76, 0.41),
        p2: pt(0.88, 0.32),
        p3: pt(0.91, 0.21),
        startWidth: 1.76,
        endWidth: 0.36,
        opacity: 0.52,
        isPrimary: true,
      ),
      // 5. Lower-outer vein toward scalloped side lobe.
      _VeinCurve(
        p0: root,
        p1: pt(0.57, 0.61),
        p2: pt(0.42, 0.56),
        p3: pt(0.19, 0.665),
        startWidth: 2.15,
        endWidth: 0.42,
        opacity: 0.56,
        isPrimary: true,
      ),
      // 6. Lower-mid vein curving into bottom belly.
      _VeinCurve(
        p0: root,
        p1: pt(0.64, 0.69),
        p2: pt(0.61, 0.82),
        p3: pt(0.475, 0.92),
        startWidth: 1.95,
        endWidth: 0.39,
        opacity: 0.52,
        isPrimary: true,
      ),
      // 7. Lower basal vein curving into lower cordate lobe.
      _VeinCurve(
        p0: root,
        p1: pt(0.83, 0.64),
        p2: pt(0.85, 0.75),
        p3: pt(0.78, 0.84),
        startWidth: 1.56,
        endWidth: 0.33,
        opacity: 0.48,
        isPrimary: true,
      ),
      // Subtle secondary veinlets branching softly off the main midrib.
      _VeinCurve(
        p0: pt(0.39, 0.37),
        p1: pt(0.31, 0.30),
        p2: pt(0.24, 0.24),
        p3: pt(0.17, 0.22),
        startWidth: 1.11,
        endWidth: 0.29,
        opacity: 0.38,
      ),
      _VeinCurve(
        p0: pt(0.44, 0.41),
        p1: pt(0.36, 0.48),
        p2: pt(0.29, 0.51),
        p3: pt(0.22, 0.535),
        startWidth: 1.04,
        endWidth: 0.29,
        opacity: 0.35,
      ),
      _VeinCurve(
        p0: pt(0.62, 0.33),
        p1: pt(0.55, 0.24),
        p2: pt(0.48, 0.16),
        p3: pt(0.41, 0.13),
        startWidth: 0.98,
        endWidth: 0.26,
        opacity: 0.34,
      ),
    ];
  }
}

Offset _cubicPoint(Offset p0, Offset p1, Offset p2, Offset p3, double t) {
  final double mt = 1.0 - t;
  final double mt2 = mt * mt;
  final double t2 = t * t;
  return Offset(
    mt2 * mt * p0.dx +
        3.0 * mt2 * t * p1.dx +
        3.0 * mt * t2 * p2.dx +
        t2 * t * p3.dx,
    mt2 * mt * p0.dy +
        3.0 * mt2 * t * p1.dy +
        3.0 * mt * t2 * p2.dy +
        t2 * t * p3.dy,
  );
}

Offset _normalize(Offset v) {
  final double len = math.sqrt(v.dx * v.dx + v.dy * v.dy);
  if (len < 1e-6) {
    return const Offset(0.0, -1.0);
  }
  return Offset(v.dx / len, v.dy / len);
}

/// Builds a closed filled ribbon along a cubic Bezier curve with smoothly
/// tapering thickness from [startWidth] to [endWidth].
Path _buildTaperedCubicRibbon({
  required Offset p0,
  required Offset p1,
  required Offset p2,
  required Offset p3,
  required double startWidth,
  required double endWidth,
  int samples = 16,
  double maxT = 1.0,
}) {
  final List<Offset> pts = <Offset>[];
  final List<double> ts = <double>[];
  final int steps = math.max(2, (samples * maxT).round());
  for (int i = 0; i <= steps; i++) {
    final double t = (i / steps) * maxT;
    ts.add(t);
    pts.add(_cubicPoint(p0, p1, p2, p3, t));
  }

  final List<Offset> left = <Offset>[];
  final List<Offset> right = <Offset>[];
  for (int i = 0; i < pts.length; i++) {
    final Offset prev = pts[math.max(0, i - 1)];
    final Offset next = pts[math.min(pts.length - 1, i + 1)];
    final Offset tangent = _normalize(next - prev);
    final Offset normal = Offset(-tangent.dy, tangent.dx);
    final double halfWidth =
        0.5 * (startWidth + (endWidth - startWidth) * ts[i]);
    left.add(pts[i] + normal * halfWidth);
    right.add(pts[i] - normal * halfWidth);
  }

  final Path path = Path()..moveTo(left.first.dx, left.first.dy);
  for (int i = 1; i < left.length; i++) {
    path.lineTo(left[i].dx, left[i].dy);
  }
  for (int i = right.length - 1; i >= 0; i--) {
    path.lineTo(right[i].dx, right[i].dy);
  }
  path.close();
  return path;
}

class _TendrilRibbonResult {
  const _TendrilRibbonResult({
    required this.path,
    required this.maxDistance,
  });

  final Path path;
  final double maxDistance;
}

/// Builds a single closed non-zero filled ribbon along [centerline] with
/// continuous tapering width, curvature-safe inner offsets, a slightly
/// recessed base seated behind the stem, and a rounded tip cap.
_TendrilRibbonResult? _buildTendrilRibbon({
  required Path centerline,
  required Offset anchor,
  required double baseWidth,
  double endWidth = 0.48,
}) {
  final Path ribbon = Path()..fillType = PathFillType.nonZero;
  double maxDistance = 0.0;
  bool hasAny = false;

  for (final PathMetric metric in centerline.computeMetrics()) {
    final double length = metric.length;
    if (length <= 1.0) {
      continue;
    }

    final int steps = math.max(56, math.min(180, (length / 1.15).ceil()));
    final List<Offset> points = <Offset>[];
    final List<Offset> tangents = <Offset>[];
    final List<double> ts = <double>[];

    for (int i = 0; i <= steps; i++) {
      final double t = i / steps;
      final Tangent? tangent = metric.getTangentForOffset(length * t);
      if (tangent == null) {
        continue;
      }
      final Offset pos = tangent.position;
      points.add(pos);
      tangents.add(_normalize(tangent.vector));
      ts.add(t);
      final double dist = (pos - anchor).distance;
      if (dist > maxDistance) {
        maxDistance = dist;
      }
    }

    final int n = points.length;
    if (n < 2) {
      continue;
    }

    final List<Offset> left = <Offset>[];
    final List<Offset> right = <Offset>[];

    for (int i = 0; i < n; i++) {
      final double t = ts[i];
      final double rawWidth =
          endWidth + (baseWidth - endWidth) * math.pow(1.0 - t, 0.85);
      double halfWidth = rawWidth * 0.5;

      // Clamp inner offset radius to avoid folding spikes on tight curls.
      final int prevIdx = math.max(0, i - 1);
      final int nextIdx = math.min(n - 1, i + 1);
      final double ds = (points[nextIdx] - points[prevIdx]).distance;
      if (ds > 1e-4) {
        final double curvature =
            (tangents[nextIdx] - tangents[prevIdx]).distance / ds;
        if (curvature > 1e-4) {
          final double maxSafeHalf = 0.78 / curvature;
          if (halfWidth > maxSafeHalf) {
            halfWidth = maxSafeHalf;
          }
        }
      }

      final Offset tg = tangents[i];
      final Offset normal = Offset(-tg.dy, tg.dx);
      final Offset center = i == 0 ? points[0] - tg * 2.0 : points[i];
      left.add(center + normal * halfWidth);
      right.add(center - normal * halfWidth);
    }

    final Path sub = Path()..moveTo(left.first.dx, left.first.dy);
    for (int i = 1; i < left.length; i++) {
      sub.lineTo(left[i].dx, left[i].dy);
    }

    // Smooth semicircular rounded cap at the delicate tendril tip.
    final Offset tipCenter = points.last;
    final Offset tipTangent = tangents.last;
    final Offset tipNormal = Offset(-tipTangent.dy, tipTangent.dx);
    final double tipRadius = endWidth * 0.5;
    const int capSteps = 6;
    for (int c = 1; c < capSteps; c++) {
      final double angle = math.pi * (c / capSteps);
      final Offset dir =
          tipNormal * math.cos(angle) + tipTangent * math.sin(angle);
      sub.lineTo(
        tipCenter.dx + dir.dx * tipRadius,
        tipCenter.dy + dir.dy * tipRadius,
      );
    }

    for (int i = right.length - 1; i >= 0; i--) {
      sub.lineTo(right[i].dx, right[i].dy);
    }
    sub.close();
    ribbon.addPath(sub, Offset.zero);
    hasAny = true;
  }

  if (!hasAny) {
    return null;
  }
  return _TendrilRibbonResult(path: ribbon, maxDistance: maxDistance);
}

/// Smooth C1 spline through strictly decreasing-Y [knots]. Y is interpolated
/// linearly per segment so it never inverts, while X uses non-uniform
/// Catmull-Rom dx/dy slopes with gentle apex damping to avoid top kinks.
List<Offset> _sampleStemSpline(List<Offset> knots, int stepsPerSegment) {
  final int n = knots.length;
  if (n < 2) {
    return knots;
  }

  final List<double> slopes = List<double>.filled(n, 0.0);
  for (int i = 0; i < n; i++) {
    final Offset prev = knots[i > 0 ? i - 1 : i];
    final Offset next = knots[i < n - 1 ? i + 1 : i];
    final double dy = next.dy - prev.dy;
    slopes[i] = dy.abs() < 1e-4 ? 0.0 : (next.dx - prev.dx) / dy;
  }
  slopes[n - 1] *= 0.35;

  final List<Offset> result = <Offset>[];
  for (int i = 0; i < n - 1; i++) {
    final Offset p1 = knots[i];
    final Offset p2 = knots[i + 1];
    final double h = p2.dy - p1.dy;
    final double m0 = slopes[i] * h;
    final double m1 = slopes[i + 1] * h;

    final int limit = i == n - 2 ? stepsPerSegment : stepsPerSegment - 1;
    for (int s = 0; s <= limit; s++) {
      final double t = s / stepsPerSegment;
      final double t2 = t * t;
      final double t3 = t2 * t;
      final double x =
          (2.0 * t3 - 3.0 * t2 + 1.0) * p1.dx +
          (t3 - 2.0 * t2 + t) * m0 +
          (-2.0 * t3 + 3.0 * t2) * p2.dx +
          (t3 - t2) * m1;
      result.add(Offset(x, p1.dy + h * t));
    }
  }
  return result;
}

List<Offset> _resampleStemSamples(List<Offset> samples, int targetCount) {
  if (samples.isEmpty || targetCount <= 0) {
    return samples;
  }
  if (samples.length == 1) {
    return List<Offset>.filled(targetCount, samples.first, growable: false);
  }
  if (samples.length == targetCount) {
    return samples;
  }
  final int maxIndex = samples.length - 1;
  return List<Offset>.generate(targetCount, (int i) {
    final double pos = (i / (targetCount - 1)) * maxIndex;
    final int low = pos.floor();
    final int high = math.min(maxIndex, low + 1);
    final double frac = pos - low;
    return Offset.lerp(samples[low], samples[high], frac)!;
  }, growable: false);
}

class _VineReflowFrame {
  const _VineReflowFrame({
    required this.virtualHeight,
    required this.topNode,
    required this.addButtonOrigin,
    required this.stemSamples,
    required this.leafNames,
    required this.leafSpecs,
    required this.tendrils,
  });

  factory _VineReflowFrame.fromLayout(
    _VineLayout layout,
    List<String> sections,
  ) {
    final int count = math.min(layout.leaves.length, sections.length);
    return _VineReflowFrame(
      virtualHeight: layout.virtualHeight,
      topNode: layout.topNode,
      addButtonOrigin: layout.addButtonOrigin,
      stemSamples: layout.stemSamples,
      leafNames: List<String>.of(sections.take(count), growable: false),
      leafSpecs: List<_LeafSpec>.of(layout.leaves.take(count), growable: false),
      tendrils: layout.tendrils,
    );
  }

  final double virtualHeight;
  final Offset topNode;
  final Offset addButtonOrigin;
  final List<Offset> stemSamples;
  final List<String> leafNames;
  final List<_LeafSpec> leafSpecs;
  final List<_TendrilSpec> tendrils;
}

class _LeafTransition {
  const _LeafTransition({
    required this.name,
    required this.from,
    required this.to,
    required this.fromWeights,
    required this.toWeights,
    required this.hasVisualChange,
    required this.hasDelta,
  });

  static const int _paletteCount = 5;

  final String name;
  final _LeafSpec? from;
  final _LeafSpec to;
  final List<double> fromWeights;
  final List<double> toWeights;
  final bool hasVisualChange;
  final bool hasDelta;

  factory _LeafTransition.create({
    required String name,
    required _LeafSpec? from,
    required _LeafSpec to,
  }) {
    final List<double> toW = to.effectiveVariantWeights(_paletteCount);
    if (from == null) {
      return _LeafTransition(
        name: name,
        from: null,
        to: to,
        fromWeights: toW,
        toWeights: toW,
        hasVisualChange: false,
        hasDelta: false,
      );
    }

    final List<double> fromW = from.effectiveVariantWeights(_paletteCount);
    final bool weightsChanged = !listEquals(fromW, toW);
    final bool sideChanged =
        (from.effectiveSideFlip - to.effectiveSideFlip).abs() > 1e-4;
    final bool sizeChanged =
        (from.bounds.width - to.bounds.width).abs() > 0.05 ||
        (from.bounds.height - to.bounds.height).abs() > 0.05;
    final bool shapeChanged =
        (from.effectiveShapeSeed - to.effectiveShapeSeed).abs() > 1e-4;
    final bool sinusChanged =
        (from.canonicalSinus - to.canonicalSinus).distance > 1e-4;
    final bool hasVisualChange =
        sideChanged ||
        weightsChanged ||
        sizeChanged ||
        shapeChanged ||
        sinusChanged;

    final bool posChanged =
        (from.bounds.left - to.bounds.left).abs() > 0.05 ||
        (from.bounds.top - to.bounds.top).abs() > 0.05 ||
        (from.petioleStart - to.petioleStart).distance > 0.05 ||
        (from.petioleEnd - to.petioleEnd).distance > 0.05;

    return _LeafTransition(
      name: name,
      from: from,
      to: to,
      fromWeights: fromW,
      toWeights: toW,
      hasVisualChange: hasVisualChange,
      hasDelta: hasVisualChange || posChanged,
    );
  }

  _LeafSpec sample(double t, List<Offset> stemSamples) {
    final _LeafSpec? start = from;
    if (start == null || t >= 0.9999) {
      return to;
    }

    final Rect bounds = Rect.lerp(start.bounds, to.bounds, t)!;
    final double sideFlip = lerpDouble(
      start.effectiveSideFlip,
      to.effectiveSideFlip,
      t,
    )!;
    final double cosVal = math.cos(math.pi * sideFlip);
    final bool effectiveIsLeft = cosVal >= 0.0;
    final double flipScaleX = cosVal.abs();

    final Offset canonicalSinus = Offset.lerp(
      start.canonicalSinus,
      to.canonicalSinus,
      t,
    )!;
    final double localSinusX = effectiveIsLeft
        ? canonicalSinus.dx
        : 1.0 - canonicalSinus.dx;
    final Offset normAttach = Offset(localSinusX, canonicalSinus.dy);

    final double visualLocalSinusX = 0.5 + (localSinusX - 0.5) * flipScaleX;
    final Offset visualAttach = Offset(
      bounds.left + visualLocalSinusX * bounds.width,
      bounds.top + canonicalSinus.dy * bounds.height,
    );

    final double stemYRaw = lerpDouble(
      start.petioleStart.dy,
      to.petioleStart.dy,
      t,
    )!;
    final double stemY = stemSamples.length >= 2
        ? stemYRaw.clamp(stemSamples.last.dy, stemSamples.first.dy)
        : stemYRaw;
    final Offset petioleStart = Offset(
      _VineLayout._sampleStemXAtY(stemSamples, stemY),
      stemY,
    );
    final Offset petioleEnd = Offset(
      visualAttach.dx + (effectiveIsLeft ? -3.0 : 3.0) * flipScaleX,
      visualAttach.dy - 1.5,
    );

    final List<double>? blendedWeights;
    if (listEquals(fromWeights, toWeights)) {
      blendedWeights = to.variantWeights;
    } else {
      blendedWeights = List<double>.generate(
        _paletteCount,
        (int i) => lerpDouble(fromWeights[i], toWeights[i], t)!,
        growable: false,
      );
    }

    return _LeafSpec(
      index: to.index,
      isLeft: effectiveIsLeft,
      bounds: bounds,
      attachPoint: visualAttach,
      normalizedAttach: normAttach,
      petioleStart: petioleStart,
      petioleEnd: petioleEnd,
      variantIndex: to.variantIndex,
      sizeFactor: lerpDouble(start.sizeFactor, to.sizeFactor, t)!,
      shapeSeed: lerpDouble(
        start.effectiveShapeSeed,
        to.effectiveShapeSeed,
        t,
      )!,
      sideFlip: sideFlip,
      flipScaleX: flipScaleX,
      variantWeights: blendedWeights,
    );
  }
}

class _TendrilTransition {
  const _TendrilTransition({
    required this.style,
    required this.fromY,
    required this.toY,
    required this.fromBaseWidth,
    required this.toBaseWidth,
    required this.fromScale,
    required this.toScale,
    required this.fromOpacity,
    required this.toOpacity,
    required this.hasDelta,
  });

  final _TendrilStyle style;
  final double fromY;
  final double toY;
  final double fromBaseWidth;
  final double toBaseWidth;
  final double fromScale;
  final double toScale;
  final double fromOpacity;
  final double toOpacity;
  final bool hasDelta;

  _TendrilSpec sample(double t, List<Offset> stemSamples) {
    final double rawY = lerpDouble(fromY, toY, t)!;
    final double y = stemSamples.length >= 2
        ? rawY.clamp(stemSamples.last.dy, stemSamples.first.dy)
        : rawY;
    final double x = _VineLayout._sampleStemXAtY(stemSamples, y);
    return _TendrilSpec(
      anchor: Offset(x, y),
      baseWidth: lerpDouble(fromBaseWidth, toBaseWidth, t)!,
      style: style,
      curveScale: lerpDouble(fromScale, toScale, t)!,
      opacity: lerpDouble(fromOpacity, toOpacity, t)!.clamp(0.0, 1.0),
    );
  }
}

class _VineReflowTransition {
  _VineReflowTransition({
    required this.fromVirtualHeight,
    required this.toVirtualHeight,
    required this.fromTopNode,
    required this.toTopNode,
    required this.fromAddButtonOrigin,
    required this.toAddButtonOrigin,
    required this.fromStemSamples,
    required this.toStemSamples,
    required this.toSections,
    required this.leafTransitions,
    required this.tendrilTransitions,
    required this.hasDelta,
  });

  final double fromVirtualHeight;
  final double toVirtualHeight;
  final Offset fromTopNode;
  final Offset toTopNode;
  final Offset fromAddButtonOrigin;
  final Offset toAddButtonOrigin;
  final List<Offset> fromStemSamples;
  final List<Offset> toStemSamples;
  final List<String> toSections;
  final List<_LeafTransition> leafTransitions;
  final List<_TendrilTransition> tendrilTransitions;
  final bool hasDelta;

  double? _cachedT;
  _VineReflowFrame? _cachedFrame;

  factory _VineReflowTransition.build({
    required _VineReflowFrame from,
    required _VineLayout toLayout,
    required List<String> toSections,
    required int stemSampleCount,
  }) {
    final List<Offset> fromStem = _resampleStemSamples(
      from.stemSamples,
      stemSampleCount,
    );
    final List<Offset> toStem = _resampleStemSamples(
      toLayout.stemSamples,
      stemSampleCount,
    );

    final Map<String, _LeafSpec> prevByName = <String, _LeafSpec>{};
    for (int i = 0; i < from.leafNames.length && i < from.leafSpecs.length; i++) {
      prevByName[from.leafNames[i]] = from.leafSpecs[i];
    }

    bool anyDelta =
        (from.virtualHeight - toLayout.virtualHeight).abs() > 0.05 ||
        (from.topNode - toLayout.topNode).distance > 0.05 ||
        (from.addButtonOrigin - toLayout.addButtonOrigin).distance > 0.05;

    if (!anyDelta && fromStem.length == toStem.length) {
      for (int i = 0; i < fromStem.length; i++) {
        if ((fromStem[i] - toStem[i]).distance > 0.05) {
          anyDelta = true;
          break;
        }
      }
    }

    final List<_LeafTransition> leafTransitions = <_LeafTransition>[];
    for (int i = 0; i < toLayout.leaves.length && i < toSections.length; i++) {
      final String name = toSections[i];
      final _LeafTransition lt = _LeafTransition.create(
        name: name,
        from: prevByName[name],
        to: toLayout.leaves[i],
      );
      leafTransitions.add(lt);
      if (lt.hasDelta) {
        anyDelta = true;
      }
    }

    final List<_TendrilTransition> tendrilTransitions =
        _buildTendrilTransitions(
          fromTendrils: from.tendrils,
          toTendrils: toLayout.tendrils,
          fromStem: fromStem,
          toStem: toStem,
        );
    for (final _TendrilTransition tt in tendrilTransitions) {
      if (tt.hasDelta) {
        anyDelta = true;
        break;
      }
    }

    return _VineReflowTransition(
      fromVirtualHeight: from.virtualHeight,
      toVirtualHeight: toLayout.virtualHeight,
      fromTopNode: from.topNode,
      toTopNode: toLayout.topNode,
      fromAddButtonOrigin: from.addButtonOrigin,
      toAddButtonOrigin: toLayout.addButtonOrigin,
      fromStemSamples: fromStem,
      toStemSamples: toStem,
      toSections: toSections,
      leafTransitions: leafTransitions,
      tendrilTransitions: tendrilTransitions,
      hasDelta: anyDelta,
    );
  }

  static List<_TendrilTransition> _buildTendrilTransitions({
    required List<_TendrilSpec> fromTendrils,
    required List<_TendrilSpec> toTendrils,
    required List<Offset> fromStem,
    required List<Offset> toStem,
  }) {
    double ratioOnStem(List<Offset> stem, double y) {
      if (stem.length < 2) {
        return 0.5;
      }
      final double bottom = stem.first.dy;
      final double top = stem.last.dy;
      final double span = bottom - top;
      if (span.abs() < 1e-4) {
        return 0.5;
      }
      return ((bottom - y) / span).clamp(0.0, 1.0);
    }

    double yAtRatio(List<Offset> stem, double ratio) {
      if (stem.length < 2) {
        return 0.0;
      }
      final double bottom = stem.first.dy;
      final double top = stem.last.dy;
      return bottom - (bottom - top) * ratio.clamp(0.0, 1.0);
    }

    final Map<_TendrilStyle, List<_TendrilSpec>> fromByStyle =
        <_TendrilStyle, List<_TendrilSpec>>{};
    final Map<_TendrilStyle, List<_TendrilSpec>> toByStyle =
        <_TendrilStyle, List<_TendrilSpec>>{};
    for (final _TendrilSpec t in fromTendrils) {
      if (t.opacity <= 0.004) {
        continue;
      }
      fromByStyle.putIfAbsent(t.style, () => <_TendrilSpec>[]).add(t);
    }
    for (final _TendrilSpec t in toTendrils) {
      toByStyle.putIfAbsent(t.style, () => <_TendrilSpec>[]).add(t);
    }

    final List<_TendrilTransition> result = <_TendrilTransition>[];
    for (final _TendrilStyle style in _TendrilStyle.values) {
      final List<_TendrilSpec> fromList =
          fromByStyle[style] ?? const <_TendrilSpec>[];
      final List<_TendrilSpec> toList =
          toByStyle[style] ?? const <_TendrilSpec>[];
      final int paired = math.min(fromList.length, toList.length);

      for (int i = 0; i < paired; i++) {
        final _TendrilSpec a = fromList[i];
        final _TendrilSpec b = toList[i];
        final bool changed =
            (a.anchor - b.anchor).distance > 0.05 ||
            (a.baseWidth - b.baseWidth).abs() > 1e-3 ||
            (a.curveScale - b.curveScale).abs() > 1e-3 ||
            (a.opacity - b.opacity).abs() > 1e-3;
        result.add(
          _TendrilTransition(
            style: style,
            fromY: a.anchor.dy,
            toY: b.anchor.dy,
            fromBaseWidth: a.baseWidth,
            toBaseWidth: b.baseWidth,
            fromScale: a.curveScale,
            toScale: b.curveScale,
            fromOpacity: a.opacity,
            toOpacity: b.opacity,
            hasDelta: changed,
          ),
        );
      }

      for (int i = paired; i < fromList.length; i++) {
        final _TendrilSpec a = fromList[i];
        final double toY = yAtRatio(toStem, ratioOnStem(fromStem, a.anchor.dy));
        result.add(
          _TendrilTransition(
            style: style,
            fromY: a.anchor.dy,
            toY: toY,
            fromBaseWidth: a.baseWidth,
            toBaseWidth: a.baseWidth,
            fromScale: a.curveScale,
            toScale: a.curveScale * 0.86,
            fromOpacity: a.opacity,
            toOpacity: 0.0,
            hasDelta: true,
          ),
        );
      }

      for (int i = paired; i < toList.length; i++) {
        final _TendrilSpec b = toList[i];
        final double fromY = yAtRatio(
          fromStem,
          ratioOnStem(toStem, b.anchor.dy),
        );
        result.add(
          _TendrilTransition(
            style: style,
            fromY: fromY,
            toY: b.anchor.dy,
            fromBaseWidth: b.baseWidth,
            toBaseWidth: b.baseWidth,
            fromScale: b.curveScale * 0.86,
            toScale: b.curveScale,
            fromOpacity: 0.0,
            toOpacity: b.opacity,
            hasDelta: true,
          ),
        );
      }
    }

    return result;
  }

  _VineReflowFrame sample(double t) {
    final double clampedT = t.clamp(0.0, 1.0);
    final _VineReflowFrame? cached = _cachedFrame;
    if (cached != null && _cachedT == clampedT) {
      return cached;
    }

    final List<Offset> stemSamples = List<Offset>.generate(
      fromStemSamples.length,
      (int i) => Offset.lerp(fromStemSamples[i], toStemSamples[i], clampedT)!,
      growable: false,
    );
    final List<_LeafSpec> leafSpecs = List<_LeafSpec>.generate(
      leafTransitions.length,
      (int i) => leafTransitions[i].sample(clampedT, stemSamples),
      growable: false,
    );
    final List<_TendrilSpec> tendrils = List<_TendrilSpec>.generate(
      tendrilTransitions.length,
      (int i) => tendrilTransitions[i].sample(clampedT, stemSamples),
      growable: false,
    );

    final _VineReflowFrame frame = _VineReflowFrame(
      virtualHeight: lerpDouble(fromVirtualHeight, toVirtualHeight, clampedT)!,
      topNode: Offset.lerp(fromTopNode, toTopNode, clampedT)!,
      addButtonOrigin: Offset.lerp(
        fromAddButtonOrigin,
        toAddButtonOrigin,
        clampedT,
      )!,
      stemSamples: stemSamples,
      leafNames: toSections,
      leafSpecs: leafSpecs,
      tendrils: tendrils,
    );
    _cachedT = clampedT;
    _cachedFrame = frame;
    return frame;
  }
}

/// Geometry summary exposed for targeted unit tests verifying tendril
/// clearance against leaf contours and viewport bounds.
@visibleForTesting
class VineGeometryReport {
  const VineGeometryReport({
    required this.tendrilCount,
    required this.overlapsLeaf,
    required this.minLeafClearance,
    required this.overlapsAddButton,
    required this.outOfBounds,
    required this.tendrilAnchors,
    this.leafBounds = const <Rect>[],
    this.leafFactors = const <double>[],
    this.leafOverlaps = 0,
    this.leafOutOfBounds = false,
  });

  final int tendrilCount;
  final int overlapsLeaf;
  final double minLeafClearance;
  final bool overlapsAddButton;
  final bool outOfBounds;
  final List<Offset> tendrilAnchors;
  final List<Rect> leafBounds;
  final List<double> leafFactors;
  final int leafOverlaps;
  final bool leafOutOfBounds;
}

@visibleForTesting
double debugSectionVineLeafSizeFactor(int count) =>
    _VineLayout.leafSizeFactorForCount(count);

@visibleForTesting
VineGeometryReport debugInspectSectionVineGeometry({
  required int count,
  required Size viewportSize,
  List<int> fileCounts = const <int>[],
}) {
  final double contentWidth = math.min(viewportSize.width, 640.0);
  final double scale = (contentWidth / 448.0).clamp(0.45, 2.5);
  final double availableVirtualHeight = viewportSize.height / scale;
  final _VineLayout layout = _VineLayout.compute(
    count: count,
    availableVirtualHeight: availableVirtualHeight,
    scale: scale,
    leafCounts: fileCounts,
  );
  final List<_LeafContourCache> leafContours = layout.leaves
      .map(_LeafContourCache.fromLeaf)
      .toList(growable: false);
  final Rect addExclusion = Rect.fromLTWH(
    layout.addButtonOrigin.dx - 8.0,
    layout.addButtonOrigin.dy - 12.0,
    196.0,
    58.0,
  );

  int leafOverlaps = 0;
  bool leafOutOfBounds = false;
  for (int i = 0; i < layout.leaves.length; i++) {
    final Rect a = layout.leaves[i].bounds;
    if (a.left < 0.0 ||
        a.right > 448.0 ||
        a.top < 0.0 ||
        a.bottom > layout.virtualHeight) {
      leafOutOfBounds = true;
    }
    for (int j = i + 1; j < layout.leaves.length; j++) {
      if (a.overlaps(layout.leaves[j].bounds)) {
        leafOverlaps++;
      }
    }
  }

  int overlapsLeaf = 0;
  double minClearance = double.infinity;
  bool overlapsAdd = false;
  bool outOfBounds = false;

  for (final _TendrilSpec tendril in layout.tendrils) {
    final Path path = tendril.buildPath();
    for (final PathMetric metric in path.computeMetrics()) {
      final double length = metric.length;
      if (length <= 1.0) {
        continue;
      }
      final int samples = math.max(36, (length / 2.5).ceil());
      for (int i = 0; i <= samples; i++) {
        final double t = i / samples;
        final double distAlong = length * t;
        if (distAlong < 4.5) {
          continue;
        }
        final Tangent? tangent = metric.getTangentForOffset(distAlong);
        if (tangent == null) {
          continue;
        }
        final Offset pt = tangent.position;
        final double halfWidth =
            0.5 *
            (0.48 +
                (tendril.effectiveBaseWidth - 0.48) * math.pow(1.0 - t, 0.85));

        if (pt.dx - halfWidth < 0.0 ||
            pt.dx + halfWidth > 448.0 ||
            pt.dy - halfWidth < 0.0 ||
            pt.dy + halfWidth > layout.virtualHeight) {
          outOfBounds = true;
        }
        if (addExclusion.contains(pt)) {
          overlapsAdd = true;
        }
        for (final _LeafContourCache cache in leafContours) {
          if (cache.contour.contains(pt)) {
            overlapsLeaf++;
            minClearance = math.min(minClearance, -1.0);
          } else if (cache.expandedBounds.contains(pt)) {
            final double d = cache.distanceToPoint(pt) - halfWidth;
            if (d < minClearance) {
              minClearance = d;
            }
          }
        }
      }
    }
  }

  return VineGeometryReport(
    tendrilCount: layout.tendrils.length,
    overlapsLeaf: overlapsLeaf,
    minLeafClearance: minClearance,
    overlapsAddButton: overlapsAdd,
    outOfBounds: outOfBounds,
    tendrilAnchors: layout.tendrils
        .map((_TendrilSpec t) => t.anchor)
        .toList(growable: false),
    leafBounds: layout.leaves
        .map((_LeafSpec l) => l.bounds)
        .toList(growable: false),
    leafFactors: layout.leaves
        .map((_LeafSpec l) => l.sizeFactor)
        .toList(growable: false),
    leafOverlaps: leafOverlaps,
    leafOutOfBounds: leafOutOfBounds,
  );
}

@visibleForTesting
int debugSectionVineLayoutComputeCount(Element element) {
  final State<StatefulWidget> state = (element as StatefulElement).state;
  return (state as _SectionVineState)._layoutComputeCount;
}

@visibleForTesting
Object? debugSectionVineLastLayout(Element element) {
  final State<StatefulWidget> state = (element as StatefulElement).state;
  return (state as _SectionVineState)._lastLayout;
}

/// Snapshot of the currently rendered vine state (interpolated when reflowing)
/// exposed strictly for widget tests verifying smooth transitions.
@visibleForTesting
class VineReflowSnapshot {
  const VineReflowSnapshot({
    required this.isReflowing,
    required this.progress,
    required this.virtualHeight,
    required this.topNode,
    required this.addButtonOrigin,
    required this.stemSamples,
    required this.leafNames,
    required this.leafBounds,
    required this.leafIsLeft,
    required this.leafFlipScaleX,
    required this.leafAttachPoints,
    required this.leafPetioleStarts,
    required this.leafPetioleEnds,
    required this.tendrilAnchors,
    required this.tendrilOpacities,
  });

  final bool isReflowing;
  final double progress;
  final double virtualHeight;
  final Offset topNode;
  final Offset addButtonOrigin;
  final List<Offset> stemSamples;
  final List<String> leafNames;
  final List<Rect> leafBounds;
  final List<bool> leafIsLeft;
  final List<double> leafFlipScaleX;
  final List<Offset> leafAttachPoints;
  final List<Offset> leafPetioleStarts;
  final List<Offset> leafPetioleEnds;
  final List<Offset> tendrilAnchors;
  final List<double> tendrilOpacities;
}

@visibleForTesting
VineReflowSnapshot? debugSectionVineReflowSnapshot(Element element) {
  final _SectionVineState state =
      (element as StatefulElement).state as _SectionVineState;
  final _VineReflowTransition? reflow = state._reflowTransition;
  if (reflow != null) {
    final double raw = state._reflowController.value.clamp(0.0, 1.0);
    final double eased = _SectionVineState._reflowCurve.transform(raw);
    final _VineReflowFrame frame = reflow.sample(eased);
    return VineReflowSnapshot(
      isReflowing: true,
      progress: raw,
      virtualHeight: frame.virtualHeight,
      topNode: frame.topNode,
      addButtonOrigin: frame.addButtonOrigin,
      stemSamples: frame.stemSamples,
      leafNames: frame.leafNames,
      leafBounds: frame.leafSpecs
          .map((_LeafSpec l) => l.bounds)
          .toList(growable: false),
      leafIsLeft: frame.leafSpecs
          .map((_LeafSpec l) => l.isLeft)
          .toList(growable: false),
      leafFlipScaleX: frame.leafSpecs
          .map((_LeafSpec l) => l.flipScaleX)
          .toList(growable: false),
      leafAttachPoints: frame.leafSpecs
          .map((_LeafSpec l) => l.attachPoint)
          .toList(growable: false),
      leafPetioleStarts: frame.leafSpecs
          .map((_LeafSpec l) => l.petioleStart)
          .toList(growable: false),
      leafPetioleEnds: frame.leafSpecs
          .map((_LeafSpec l) => l.petioleEnd)
          .toList(growable: false),
      tendrilAnchors: frame.tendrils
          .map((_TendrilSpec t) => t.anchor)
          .toList(growable: false),
      tendrilOpacities: frame.tendrils
          .map((_TendrilSpec t) => t.opacity)
          .toList(growable: false),
    );
  }
  final _VineLayout? layout = state._lastLayout;
  if (layout == null) {
    return null;
  }
  final int count = math.min(layout.leaves.length, state._lastSections.length);
  final List<_LeafSpec> leaves = layout.leaves.take(count).toList();
  return VineReflowSnapshot(
    isReflowing: false,
    progress: 1.0,
    virtualHeight: layout.virtualHeight,
    topNode: layout.topNode,
    addButtonOrigin: layout.addButtonOrigin,
    stemSamples: layout.stemSamples,
    leafNames: state._lastSections.take(count).toList(growable: false),
    leafBounds: leaves.map((_LeafSpec l) => l.bounds).toList(growable: false),
    leafIsLeft: leaves.map((_LeafSpec l) => l.isLeft).toList(growable: false),
    leafFlipScaleX: leaves
        .map((_LeafSpec l) => l.flipScaleX)
        .toList(growable: false),
    leafAttachPoints: leaves
        .map((_LeafSpec l) => l.attachPoint)
        .toList(growable: false),
    leafPetioleStarts: leaves
        .map((_LeafSpec l) => l.petioleStart)
        .toList(growable: false),
    leafPetioleEnds: leaves
        .map((_LeafSpec l) => l.petioleEnd)
        .toList(growable: false),
    tendrilAnchors: layout.tendrils
        .map((_TendrilSpec t) => t.anchor)
        .toList(growable: false),
    tendrilOpacities: layout.tendrils
        .map((_TendrilSpec t) => t.opacity)
        .toList(growable: false),
  );
}

@visibleForTesting
double debugSampleSectionVineStemX(List<Offset> samples, double y) =>
    _VineLayout._sampleStemXAtY(samples, y);
