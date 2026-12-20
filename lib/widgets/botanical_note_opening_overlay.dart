import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';
import 'package:xournalpp/widgets/document_library_card.dart';

/// Shared timing constants for the botanical file-open transition.
abstract final class BotanicalOpeningTiming {
  /// Target end-to-end opening duration from tap (or picker selection).
  static const Duration totalDuration = Duration(milliseconds: 850);

  /// Soft progressive dissolve duration revealing the ready canvas and toolbar.
  /// Sized for ~31 frames at 120 Hz so the dissolve stays clearly legible and
  /// unhurried even if a route-entry frame wobbles slightly.
  static const Duration fadeOutDuration = Duration(milliseconds: 260);

  /// Gentle repeating sway period used only when loading exceeds [totalDuration].
  static const Duration idleDuration = Duration(milliseconds: 2200);

  /// Normalized progress (`0..1`) where the veil reaches full opacity (`1.0`).
  /// Route pushes wait for this moment so swapping routes underneath never
  /// produces a luminance jump or flash.
  static const double veilInFraction = 0.08;

  /// Normalized progress (`0..1`) where the final dissolve starts when ready.
  /// Equals `(850 - 260) / 850 ≈ 0.6941`.
  static const double fadeOutStartFraction = 590.0 / 850.0;

  /// Normalized progress (`0..1`) after which staged routes skip entering
  /// hidden paint suppression so late-ish loads never detach and re-attach
  /// layers for a tiny window ahead of prewarm/dissolve.
  static const double suppressionCutoffFraction = 390.0 / 850.0;

  /// Normalized progress (`0..1`) where hidden routes re-attach and warm up
  /// while the veil is still 100% opaque (~80 ms before dissolve start) so
  /// CPU/GPU clocks ramp back up before the dissolve begins.
  static const double prewarmStartFraction = 510.0 / 850.0;
}

/// Resolution-aware sizing rules for the note preview inside the lifted sheet.
abstract final class BotanicalOpeningPreview {
  /// Maximum physical-pixel upscale factor applied to legacy/small previews so
  /// they stay crisp instead of being stretched into a blurry block on high-DPR
  /// tablets (e.g. a 227x320 A4 preview on DPR 2.0 renders at ~164x232 dp).
  static const double maxUpscaleFactor = 1.45;

  /// Computes the rendered logical size for an image of [imageSize] physical
  /// pixels inside an available [slotSize] logical box at [devicePixelRatio].
  ///
  /// High-res previews downscale proportionally to fill [slotSize]. Small
  /// previews are capped at [maxUpscaleFactor]× native physical pixels so text
  /// and ink remain sharp with zero cropping or useless resampling.
  static Size computeDisplaySize({
    required Size imageSize,
    required Size slotSize,
    required double devicePixelRatio,
  }) {
    if (imageSize.width <= 0 ||
        imageSize.height <= 0 ||
        slotSize.width <= 0 ||
        slotSize.height <= 0) {
      return Size.zero;
    }
    final double dpr =
        devicePixelRatio.isFinite && devicePixelRatio > 0 ? devicePixelRatio : 1.0;
    final double maxLogicalW = (imageSize.width / dpr) * maxUpscaleFactor;
    final double maxLogicalH = (imageSize.height / dpr) * maxUpscaleFactor;
    final double boundW = math.min(slotSize.width, maxLogicalW);
    final double boundH = math.min(slotSize.height, maxLogicalH);
    final double fitScale = math.min(
      boundW / imageSize.width,
      boundH / imageSize.height,
    );
    return Size(imageSize.width * fitScale, imageSize.height * fitScale);
  }
}

/// Manages a persistent [BotanicalNoteOpeningOverlay] hosted inside a
/// [Navigator]'s [Overlay] so the animation stays completely continuous across
/// route changes without flashing lists or intermediate previews.
class BotanicalNoteOpeningSession {
  BotanicalNoteOpeningSession._({
    required this.overlay,
    required this.data,
    required this.brightness,
    required this.disableAnimations,
  });

  final OverlayState overlay;
  final BotanicalNoteOpeningData data;
  final Brightness? brightness;
  final bool disableAnimations;

  final Completer<void> _coverReady = Completer<void>();
  final Completer<void> _fadeOutDone = Completer<void>();
  final ValueNotifier<bool> _fadeOutRequested = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _forceOpaque = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _ignorePointers = ValueNotifier<bool>(false);
  // Intentionally not disposed so long-lived workspace/PDF widgets holding a
  // reference can safely unsubscribe even after the overlay entry is removed.
  final ValueNotifier<bool> _active = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _veilOpaque = ValueNotifier<bool>(false);

  OverlayEntry? _entry;
  bool _entryInserted = false;
  bool _disposed = false;
  bool _revealing = false;
  bool _suppressionCutoffPassed = false;
  bool _prewarmStarted = false;
  bool _fadeOutStarted = false;
  Route<void>? _watchedRoute;

  bool get isDisposed => _disposed;
  bool get isRevealing => _revealing;

  /// `true` while this opening session owns an active overlay, flipped to
  /// `false` synchronously as soon as the overlay finishes dissolving or is
  /// dismissed. Safe for longer-lived routes to observe.
  ValueListenable<bool> get activeListenable => _active;

  /// `true` strictly while the botanical veil is at full opacity (`1.0`) and
  /// the pre-dissolve prewarm window has not yet opened. Routes underneath use
  /// this after completing staged mounting to pause redundant GPU replay while
  /// keeping mount, layout, tickers, and ready signals fully active, then
  /// re-attach ~80 ms before dissolve starts. Safe for longer-lived routes to
  /// observe.
  ValueListenable<bool> get veilOpaqueListenable => _veilOpaque;

  /// `true` only when entering post-stage-3 paint suppression still leaves
  /// enough opaque dwell time (>= 120 ms before prewarm) to avoid pointless
  /// layer detach/re-attach churn.
  bool get canSuppressHiddenPaint =>
      !_disposed &&
      !disableAnimations &&
      !_suppressionCutoffPassed &&
      !_prewarmStarted &&
      !_fadeOutStarted &&
      _veilOpaque.value;

  /// Context of the host [Overlay] when still mounted.
  BuildContext? get overlayContext => overlay.mounted ? overlay.context : null;

  /// Starts the botanical opening overlay immediately in the navigator overlay.
  static BotanicalNoteOpeningSession? start({
    required BuildContext context,
    required BotanicalNoteOpeningData data,
    OverlayState? overlay,
    Brightness? brightness,
  }) {
    final OverlayState? targetOverlay =
        overlay ?? Overlay.maybeOf(context, rootOverlay: true);
    if (targetOverlay == null || !targetOverlay.mounted) return null;

    final MediaQueryData? mq = MediaQuery.maybeOf(targetOverlay.context) ??
        MediaQuery.maybeOf(context);
    final bool disable = mq?.disableAnimations ?? false;

    final session = BotanicalNoteOpeningSession._(
      overlay: targetOverlay,
      data: data,
      brightness: brightness,
      disableAnimations: disable,
    );
    session._insert();
    return session;
  }

  void _insert() {
    if (_disposed || !overlay.mounted) {
      dismissImmediate();
      return;
    }
    final entry = OverlayEntry(
      opaque: false,
      maintainState: false,
      builder: (_) => Positioned.fill(
        child: ValueListenableBuilder<bool>(
          valueListenable: _ignorePointers,
          builder: (_, ignore, child) => IgnorePointer(
            ignoring: ignore,
            child: child!,
          ),
          child: BotanicalNoteOpeningOverlay(
            data: data,
            brightness: brightness,
            fadeOutRequested: _fadeOutRequested,
            forceOpaque: _forceOpaque,
            onCoverReady: _markCoverReady,
            onSuppressionCutoff: _markSuppressionCutoff,
            onPrewarmNeeded: _markPrewarmStarted,
            onFadeOutStarted: _markFadeOutStarted,
            onFadeOutComplete: _finishAndRemove,
          ),
        ),
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    _entryInserted = true;
    if (disableAnimations) {
      _markCoverReady();
    }
  }

  void _markCoverReady() {
    if (!_coverReady.isCompleted) {
      _coverReady.complete();
    }
    if (!_disposed &&
        !disableAnimations &&
        !_prewarmStarted &&
        !_fadeOutStarted &&
        !_veilOpaque.value) {
      _veilOpaque.value = true;
    }
  }

  void _markSuppressionCutoff() {
    _suppressionCutoffPassed = true;
  }

  void _markPrewarmStarted() {
    _prewarmStarted = true;
    if (_veilOpaque.value) {
      _veilOpaque.value = false;
    }
  }

  void _markFadeOutStarted() {
    _fadeOutStarted = true;
    _prewarmStarted = true;
    _suppressionCutoffPassed = true;
    if (!_disposed && !_ignorePointers.value) {
      _ignorePointers.value = true;
    }
    if (_veilOpaque.value) {
      _veilOpaque.value = false;
    }
  }

  /// Ensures the botanical veil is immediately opaque (`1.0`) right before
  /// pushing the destination route underneath.
  ///
  /// When loading took longer than the ~68 ms veil fade-in, the scrim is
  /// already opaque so this is a visual no-op. When loading finished faster,
  /// this prevents any luminance jump or flash without delaying canvas setup.
  void ensureCoveredNow() {
    if (_disposed) return;
    if (!_forceOpaque.value) {
      _forceOpaque.value = true;
    }
    _markCoverReady();
  }

  /// Resolves once the botanical veil has reached full opacity (`1.0`), or
  /// immediately if animations are disabled or the session was dismissed.
  Future<void> waitUntilCovered() async {
    if (_disposed || disableAnimations || _coverReady.isCompleted) return;
    await _coverReady.future;
  }

  /// Attaches [route] so popping it early immediately dismisses the overlay
  /// without waiting for any pending frame or dissolve.
  void watchRoute(Route<void>? route) {
    if (_disposed || route == null) return;
    _watchedRoute = route;
    if (!route.isActive) {
      dismissImmediate();
      return;
    }
    unawaited(
      route.popped.whenComplete(() {
        if (!_disposed && identical(_watchedRoute, route)) {
          dismissImmediate();
        }
      }),
    );
  }

  /// Resolves when the overlay has finished dissolving and been removed.
  Future<void> get done => _fadeOutDone.future;

  /// Synchronously marks the destination route as ready to reveal.
  ///
  /// Calling this directly from the workspace's post-frame callback avoids any
  /// extra async microtask hop across zones (e.g. `FakeAsync` / `runAsync`)
  /// and guarantees the dissolve starts right on the 590 ms window or
  /// immediately if loading exceeded it.
  void markReadyToReveal() {
    if (_disposed || _revealing) return;
    if (_watchedRoute != null && !_watchedRoute!.isActive) {
      dismissImmediate();
      return;
    }
    _revealing = true;
    if (disableAnimations) {
      dismissImmediate();
      return;
    }
    _fadeOutRequested.value = true;
  }

  /// Waits for [ready] (when provided by a staged destination workspace) or
  /// [route]'s first frame (so canvas and toolbar are laid out and painted
  /// underneath the opaque veil), then fades the overlay out softly in the last
  /// ~260 ms of the 850 ms window if ready, or immediately over 260 ms if
  /// loading ran longer.
  ///
  /// When reduced motion is enabled, removes the overlay immediately with zero
  /// artificial waiting.
  Future<void> revealAfterRouteReady({
    Route<void>? route,
    Future<void>? ready,
  }) async {
    if (_disposed || _revealing) return;
    watchRoute(route);
    if (_disposed) return;

    if (ready != null && !disableAnimations) {
      _revealing = true;
      await ready;
      if (_disposed) return;
      if (_watchedRoute != null && !_watchedRoute!.isActive) {
        dismissImmediate();
        return;
      }
      _fadeOutRequested.value = true;
      await _fadeOutDone.future;
      return;
    }

    _revealing = true;
    await _waitForNextFrame();
    if (_disposed) return;

    if (route != null && !route.isActive) {
      dismissImmediate();
      return;
    }

    if (disableAnimations) {
      dismissImmediate();
      return;
    }

    _fadeOutRequested.value = true;
    await _fadeOutDone.future;
  }

  Future<void> _waitForNextFrame() {
    final completer = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!completer.isCompleted) completer.complete();
    });
    WidgetsBinding.instance.scheduleFrame();
    return completer.future;
  }

  void _finishAndRemove() {
    if (_disposed) return;
    dismissImmediate();
  }

  /// Immediately removes the overlay and completes any pending futures.
  /// Safe to call multiple times (idempotent).
  void dismissImmediate() {
    if (_disposed) return;
    _disposed = true;
    _watchedRoute = null;

    final entry = _entry;
    final wasInserted = _entryInserted;
    _entry = null;
    _entryInserted = false;
    if (entry != null) {
      if (wasInserted) {
        entry.remove();
      }
      entry.dispose();
    }

    _markCoverReady();
    if (_veilOpaque.value) {
      _veilOpaque.value = false;
    }
    if (_active.value) {
      _active.value = false;
    }
    if (!_fadeOutDone.isCompleted) {
      _fadeOutDone.complete();
    }
    _fadeOutRequested.dispose();
    _forceOpaque.dispose();
    _ignorePointers.dispose();
  }
}

/// Lightweight visual descriptor passed to [BotanicalNoteOpeningOverlay]
/// using metadata already in memory (zero extra reads or parsing).
@immutable
class BotanicalNoteOpeningData {
  const BotanicalNoteOpeningData({
    required this.title,
    this.encodedPreview,
    this.fallbackIcon = Icons.description_outlined,
  });

  final String title;
  final String? encodedPreview;
  final IconData fallbackIcon;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotanicalNoteOpeningData &&
          other.title == title &&
          other.encodedPreview == encodedPreview &&
          other.fallbackIcon == fallbackIcon;

  @override
  int get hashCode => Object.hash(title, encodedPreview, fallbackIcon);
}

/// Computed kinematics for a single frame of the botanical opening gesture.
@immutable
class BotanicalOpeningPose {
  const BotanicalOpeningPose({
    required this.scrimOpacity,
    required this.sheetOpacity,
    required this.sheetOffsetY,
    required this.sheetTiltRadians,
    required this.sheetScale,
    required this.stemTipOffsetY,
    required this.stemTipOffsetX,
    required this.descentProgress,
    required this.hookProgress,
    required this.leafScale,
    required this.leafDragRadians,
    required this.swayPhase,
    required this.contentOpacity,
  });

  final double scrimOpacity;
  final double sheetOpacity;
  final double sheetOffsetY;
  final double sheetTiltRadians;
  final double sheetScale;
  final double stemTipOffsetY;
  final double stemTipOffsetX;
  final double descentProgress;
  final double hookProgress;
  final double leafScale;
  final double leafDragRadians;
  final double swayPhase;

  /// Overall opacity for the stem, leaves, tendril clasp and note sheet group
  /// during the final soft dissolve (`1.0` until fade-out begins).
  final double contentOpacity;

  static const Curve _gentleLiftCurve = Cubic(0.28, 0.0, 0.20, 1.0);

  /// Evaluates the primary timeline (`primaryT` in `0..1` over 850 ms),
  /// optional gentle living sway (`idleT` in `0..1`, repeating smoothly once
  /// the primary lift settles on slow loads), and final dissolve (`fadeOutT`
  /// in `0..1` over ~260 ms).
  ///
  /// Key recognizable beats (850 ms target):
  /// - `0.00..0.08` (~0–68 ms): soft veil reaches full opacity so route swaps
  ///   underneath produce zero luminance jump or flash.
  /// - `0.00..0.19` (~0–162 ms): sinuous stem descends from the top edge with
  ///   small organic leaves unfurling toward the waiting note sheet.
  /// - `0.15..0.30` (~128–255 ms): curling tendril closes softly around the
  ///   top center edge of the sheet with a subtle anticipation tug.
  /// - `0.28..0.82` (~238–697 ms): stem retracts smoothly upward, lifting the
  ///   hooked sheet with a delicate damped pendulum sway.
  /// - `0.82..1.00` (~700–850 ms): gentle lift-and-dissolve (`fadeOutT`) into
  ///   the fully rendered, ready-to-write canvas and toolbar underneath, or a
  ///   calm living breeze sway when a large document is still loading.
  factory BotanicalOpeningPose.evaluate({
    required double primaryT,
    required double idleT,
    required double liftDistance,
    required double restTop,
    double fadeOutT = 0.0,
    bool forceOpaque = false,
  }) {
    final double t = primaryT.clamp(0.0, 1.0);
    final double f = fadeOutT.clamp(0.0, 1.0);
    // Use an unhurried S-curve for the veil so the dissolve stays legible
    // across the full ~260 ms window, while fading the sheet and stem slightly
    // ahead of the veil so no dark central rectangle ever lingers over the
    // newly revealed canvas.
    final double veilFade = Curves.easeInOutSine.transform(f);
    final double contentFade = Curves.easeInOutSine.transform(
      (f / 0.82).clamp(0.0, 1.0),
    );

    final double veilIn = forceOpaque
        ? 1.0
        : Curves.easeOut.transform(
            (t / BotanicalOpeningTiming.veilInFraction).clamp(0.0, 1.0),
          );
    final double scrimOpacity = (veilIn * (1.0 - veilFade)).clamp(0.0, 1.0);
    final double sheetOpacity = Curves.easeOutCubic.transform(
      (t / 0.09).clamp(0.0, 1.0),
    );
    final double contentOpacity = (1.0 - contentFade).clamp(0.0, 1.0);

    // Phase 1: stem descends from just above the viewport down to the sheet top.
    final double descentRaw = (t / 0.19).clamp(0.0, 1.0);
    final double descentProgress = Curves.easeOutCubic.transform(descentRaw);

    // Phase 2: tendril wraps/clasps visibly onto the top edge of the sheet.
    final double hookRaw = ((t - 0.15) / 0.15).clamp(0.0, 1.0);
    final double hookProgress = Curves.easeInOutCubic.transform(hookRaw);

    // Brief, delicate anticipation dip as the hook catches the paper weight.
    double tugDip = 0.0;
    if (t >= 0.20 && t <= 0.285) {
      final double u = (t - 0.20) / 0.085;
      tugDip = 3.8 * math.sin(u * math.pi);
    }

    // Phase 3: stem retracts upward gently, pulling the sheet up by its top edge.
    final double liftRaw = ((t - 0.28) / 0.44).clamp(0.0, 1.0);
    final double liftProgress = _gentleLiftCurve.transform(liftRaw);
    final double liftOffsetY = -liftDistance * liftProgress;

    // Gentle damped pendulum tilt while lifting, smoothly fading into idle sway.
    double tilt = 0.0;
    double swayX = 0.0;
    if (t > 0.24) {
      final double u = ((t - 0.24) / 0.76).clamp(0.0, 1.0);
      final double env = math.pow(1.0 - u, 1.35).toDouble();
      final double wave = math.sin(u * math.pi * 2.05);
      final double ramp = Curves.easeOut.transform((u / 0.18).clamp(0.0, 1.0));
      tilt = -0.048 * ramp * env * wave;
      swayX = 5.5 * ramp * env * wave;
    }

    final double idleAngle = idleT * math.pi * 2.0;
    final double idleBlend = ((t - 0.78) / 0.22).clamp(0.0, 1.0);
    final double idleWave = math.sin(idleAngle);
    tilt += 0.015 * idleBlend * idleWave;
    swayX += 2.8 * idleBlend * idleWave;

    // Delicate breathing expansion and gentle settle into the canvas instead
    // of shrinking or pulling abruptly upward at exit.
    final double releaseLift = -4.0 * veilFade;
    final double sheetOffsetY = tugDip + liftOffsetY + releaseLift;
    final double sheetScale = 1.0 + 0.045 * veilFade;

    final double stemStartY = -22.0;
    final double stemTipOffsetY = t < 0.19
        ? stemStartY + (restTop - stemStartY) * descentProgress
        : restTop + sheetOffsetY;

    // Subtle horizontal curve offset on the descending stem tip before latching.
    final double preLatchSway =
        (1.0 - descentProgress) * 12.0 * math.sin(descentProgress * math.pi);
    final double stemTipOffsetX = swayX + preLatchSway;

    // Leaves unfurl briskly during descent so they are visible early.
    final double leafRaw = ((t - 0.03) / 0.17).clamp(0.0, 1.0);
    final double leafScale = Curves.easeOutBack
        .transform(leafRaw)
        .clamp(0.0, 1.10);

    // Subtle aerodynamic drag on leaves.
    double leafDrag = 0.0;
    if (t < 0.19) {
      leafDrag = -0.12 * (1.0 - descentProgress);
    } else if (t > 0.29 && t < 0.76) {
      final double liftVel = math.sin(liftRaw * math.pi);
      leafDrag = 0.095 * liftVel;
    }
    leafDrag += 0.035 * idleBlend * math.sin(idleAngle - 0.6);

    return BotanicalOpeningPose(
      scrimOpacity: scrimOpacity,
      sheetOpacity: sheetOpacity,
      sheetOffsetY: sheetOffsetY,
      sheetTiltRadians: tilt * (1.0 - 0.65 * veilFade),
      sheetScale: sheetScale,
      stemTipOffsetY: stemTipOffsetY,
      stemTipOffsetX: stemTipOffsetX,
      descentProgress: descentProgress,
      hookProgress: hookProgress,
      leafScale: leafScale,
      leafDragRadians: leafDrag,
      swayPhase: idleWave,
      contentOpacity: contentOpacity,
    );
  }

  /// Calm static pose used when `MediaQuery.disableAnimations` is enabled.
  factory BotanicalOpeningPose.reducedMotion({
    required double liftDistance,
    required double restTop,
  }) {
    final double staticLift = -liftDistance * 0.42;
    return BotanicalOpeningPose(
      scrimOpacity: 1.0,
      sheetOpacity: 1.0,
      sheetOffsetY: staticLift,
      sheetTiltRadians: 0.0,
      sheetScale: 1.0,
      stemTipOffsetY: restTop + staticLift,
      stemTipOffsetX: 0.0,
      descentProgress: 1.0,
      hookProgress: 1.0,
      leafScale: 1.0,
      leafDragRadians: 0.0,
      swayPhase: 0.0,
      contentOpacity: 1.0,
    );
  }
}

/// Transient botanical opening overlay rendered while a selected note is being
/// read, parsed, or prepared underneath.
///
/// Design invariants:
/// - Pure Flutter + [CustomPainter] (no new assets or packages).
/// - Runs in parallel with loading and stays continuous above route changes
///   when driven via [BotanicalNoteOpeningSession].
/// - Full opaque scrim once settled (`t >= 0.08`) so route swaps underneath
///   never produce a luminance jump or flash of list/preview.
/// - Zero blur filters and isolated inside [RepaintBoundary] so the underlying
///   note list never rebuilds per frame.
/// - Never intercepts system Back navigation (no `PopScope`).
/// - Respects `MediaQuery.disableAnimations` with zero artificial waiting.
class BotanicalNoteOpeningOverlay extends StatefulWidget {
  const BotanicalNoteOpeningOverlay({
    super.key,
    required this.data,
    this.progressOverride,
    this.fadeOutProgressOverride,
    this.brightness,
    this.fadeOutRequested,
    this.forceOpaque,
    this.onCoverReady,
    this.onSuppressionCutoff,
    this.onPrewarmNeeded,
    this.onFadeOutStarted,
    this.onFadeOutComplete,
  });

  final BotanicalNoteOpeningData data;

  /// Optional normalized progress (`0..1`) for deterministic preview/testing.
  final double? progressOverride;

  /// Optional normalized dissolve progress (`0..1`) for deterministic testing.
  final double? fadeOutProgressOverride;

  /// Optional explicit brightness override (used when hosted inside a root
  /// [Overlay] whose ambient [Theme] differs from the system brightness).
  final Brightness? brightness;

  /// Flipped to `true` once the destination route and its first frame are ready.
  final ValueListenable<bool>? fadeOutRequested;

  /// Flipped to `true` to snap the veil to full opacity right before a route swap.
  final ValueListenable<bool>? forceOpaque;

  /// Fired once the botanical veil reaches full opacity (`1.0`).
  final VoidCallback? onCoverReady;

  /// Fired once the timeline passes [BotanicalOpeningTiming.suppressionCutoffFraction]
  /// so newly finished workspaces skip entering paint suppression.
  final VoidCallback? onSuppressionCutoff;

  /// Fired ~80 ms before dissolve starts ([BotanicalOpeningTiming.prewarmStartFraction])
  /// so hidden routes re-attach and warm CPU/GPU clocks behind the opaque veil.
  final VoidCallback? onPrewarmNeeded;

  /// Fired once the final ~260 ms dissolve actually begins.
  final VoidCallback? onFadeOutStarted;

  /// Fired once the final dissolve finishes (`fadeOut == 1.0`).
  final VoidCallback? onFadeOutComplete;

  @override
  State<BotanicalNoteOpeningOverlay> createState() =>
      _BotanicalNoteOpeningOverlayState();
}

class _BotanicalNoteOpeningOverlayState
    extends State<BotanicalNoteOpeningOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _primaryController;
  late final AnimationController _idleController;
  late final AnimationController _fadeOutController;
  late Listenable _combinedAnimation;
  bool _disableAnimations = false;
  bool _started = false;
  bool _coverNotified = false;
  bool _cutoffNotified = false;
  bool _prewarmNotified = false;
  bool _fadeOutStarted = false;
  bool _fadeOutCompleteNotified = false;

  @override
  void initState() {
    super.initState();
    _primaryController = AnimationController(
      vsync: this,
      duration: BotanicalOpeningTiming.totalDuration,
    )
      ..addListener(_handlePrimaryTick)
      ..addStatusListener(_handlePrimaryStatus);
    _idleController = AnimationController(
      vsync: this,
      duration: BotanicalOpeningTiming.idleDuration,
    );
    _fadeOutController = AnimationController(
      vsync: this,
      duration: BotanicalOpeningTiming.fadeOutDuration,
    )..addStatusListener(_handleFadeOutStatus);
    _combinedAnimation = Listenable.merge(<Listenable>[
      _primaryController,
      _idleController,
      _fadeOutController,
      if (widget.forceOpaque != null) widget.forceOpaque!,
    ]);
    widget.fadeOutRequested?.addListener(_handleFadeOutRequest);
  }

  void _notifyCoverReady() {
    if (_coverNotified) return;
    _coverNotified = true;
    widget.onCoverReady?.call();
  }

  void _handlePrimaryTick() {
    final double v = _primaryController.value;
    if (v >= BotanicalOpeningTiming.veilInFraction) {
      _notifyCoverReady();
    }
    if (!_cutoffNotified &&
        v >= BotanicalOpeningTiming.suppressionCutoffFraction) {
      _cutoffNotified = true;
      widget.onSuppressionCutoff?.call();
    }
    if (!_prewarmNotified &&
        v >= BotanicalOpeningTiming.prewarmStartFraction) {
      _prewarmNotified = true;
      widget.onPrewarmNeeded?.call();
    }
    if (v >= BotanicalOpeningTiming.fadeOutStartFraction) {
      _maybeStartFadeOut();
    }
  }

  void _handlePrimaryStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    _notifyCoverReady();
    if (!_cutoffNotified) {
      _cutoffNotified = true;
      widget.onSuppressionCutoff?.call();
    }
    if (!_prewarmNotified) {
      _prewarmNotified = true;
      widget.onPrewarmNeeded?.call();
    }
    if (_disableAnimations || widget.progressOverride != null) return;
    if (_maybeStartFadeOut()) return;
    if (!_idleController.isAnimating && !_fadeOutStarted) {
      _idleController.repeat();
    }
  }

  void _handleFadeOutStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_fadeOutCompleteNotified) {
      _fadeOutCompleteNotified = true;
      widget.onFadeOutComplete?.call();
    }
  }

  void _handleFadeOutRequest() {
    if (!mounted) return;
    _maybeStartFadeOut();
  }

  bool _maybeStartFadeOut() {
    if (widget.fadeOutRequested?.value != true) return false;
    if (widget.progressOverride != null) return false;
    if (_disableAnimations) {
      return true;
    }
    if (_fadeOutStarted) return true;
    final bool windowOpen =
        _primaryController.value >= BotanicalOpeningTiming.fadeOutStartFraction ||
        _primaryController.isCompleted;
    if (!windowOpen) return false;

    _fadeOutStarted = true;
    _idleController.stop();
    widget.onFadeOutStarted?.call();
    _fadeOutController.forward(from: 0.0);
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool disable = MediaQuery.disableAnimationsOf(context);
    _disableAnimations = disable;
    _syncControllers();
  }

  @override
  void didUpdateWidget(BotanicalNoteOpeningOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fadeOutRequested != widget.fadeOutRequested ||
        oldWidget.forceOpaque != widget.forceOpaque) {
      oldWidget.fadeOutRequested?.removeListener(_handleFadeOutRequest);
      widget.fadeOutRequested?.addListener(_handleFadeOutRequest);
      _combinedAnimation = Listenable.merge(<Listenable>[
        _primaryController,
        _idleController,
        _fadeOutController,
        if (widget.forceOpaque != null) widget.forceOpaque!,
      ]);
    }
    if (oldWidget.progressOverride != widget.progressOverride ||
        oldWidget.fadeOutProgressOverride != widget.fadeOutProgressOverride) {
      _syncControllers();
    }
  }

  void _syncControllers() {
    if (widget.progressOverride != null) {
      _primaryController.stop();
      _idleController.stop();
      _fadeOutController.stop();
      _primaryController.value = widget.progressOverride!.clamp(0.0, 1.0);
      _idleController.value = 0.0;
      _fadeOutController.value =
          (widget.fadeOutProgressOverride ?? 0.0).clamp(0.0, 1.0);
      _started = true;
      return;
    }
    if (_disableAnimations) {
      _primaryController.stop();
      _idleController.stop();
      _fadeOutController.stop();
      _primaryController.value = 1.0;
      _idleController.value = 0.0;
      _fadeOutController.value = 0.0;
      _started = true;
      _notifyCoverReady();
      return;
    }
    if (!_started) {
      _started = true;
      _primaryController.forward(from: 0.0);
    } else if (_primaryController.isCompleted &&
        !_fadeOutStarted &&
        !_idleController.isAnimating) {
      if (!_maybeStartFadeOut()) {
        _idleController.repeat();
      }
    }
  }

  @override
  void dispose() {
    widget.fadeOutRequested?.removeListener(_handleFadeOutRequest);
    _primaryController.removeListener(_handlePrimaryTick);
    _primaryController.removeStatusListener(_handlePrimaryStatus);
    _fadeOutController.removeStatusListener(_handleFadeOutStatus);
    _primaryController.dispose();
    _idleController.dispose();
    _fadeOutController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.brightness != null
        ? BotanicalPalette.forBrightness(widget.brightness!)
        : BotanicalPalette.of(context);
    final l10n = AppLocalizations.of(context);
    final String displayTitle = widget.data.title.trim().isEmpty
        ? l10n.untitledDocument
        : widget.data.title.trim();

    // No wrapper Opacity widget: modulating alpha directly inside
    // _OpeningNoteSheet eliminates the ~4 MB offscreen saveLayer and extra
    // Vulkan QueueSubmit emitted on every dissolve frame.
    // Keep _OpeningNoteSheet at a stable slot in the tree across opaque and
    // dissolve frames so DocumentPreviewImage never remounts.

    return Semantics(
      liveRegion: true,
      container: true,
      excludeSemantics: true,
      label: l10n.openingNoteLabel(displayTitle),
      child: AbsorbPointer(
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double w = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : MediaQuery.sizeOf(context).width;
              final double h = constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : MediaQuery.sizeOf(context).height;

              final bool isWide = w >= 600;
              final double baseWidth = isWide
                  ? (math.min(w, h) * 0.30).clamp(176.0, 224.0)
                  : (w * 0.46).clamp(156.0, 210.0);
              final double sheetHeight = math.min(
                baseWidth * 1.28,
                math.max(150.0, h * 0.44),
              );
              final double sheetWidth = math.min(baseWidth, sheetHeight / 1.15);

              final double minLiftedTop = math.max(96.0, h * 0.14);
              final double idealRestTop =
                  (h - sheetHeight) * (isWide ? 0.54 : 0.56);
              final double restTop = idealRestTop.clamp(
                minLiftedTop + 36.0,
                math.max(minLiftedTop + 36.0, h - sheetHeight - 36.0),
              );
              final double maxLift = math.max(44.0, restTop - minLiftedTop);
              final double liftDistance = math.min(
                (h * 0.17).clamp(76.0, 148.0),
                maxLift,
              );

              final Color scrimColor = palette.background;
              final double centerX = w * 0.5;

              return AnimatedBuilder(
                animation: _combinedAnimation,
                builder: (context, _) {
                  final BotanicalOpeningPose pose =
                      _disableAnimations && widget.progressOverride == null
                      ? BotanicalOpeningPose.reducedMotion(
                          liftDistance: liftDistance,
                          restTop: restTop,
                        )
                      : BotanicalOpeningPose.evaluate(
                          primaryT: _primaryController.value,
                          idleT: _idleController.value,
                          liftDistance: liftDistance,
                          restTop: restTop,
                          fadeOutT: widget.fadeOutProgressOverride ??
                              _fadeOutController.value,
                          forceOpaque: widget.forceOpaque?.value ?? false,
                        );

                  final double currentSheetTop = restTop + pose.sheetOffsetY;
                  final double hookAnchorX = centerX + pose.stemTipOffsetX;
                  final Offset hookAnchor = Offset(
                    hookAnchorX,
                    currentSheetTop + 1.5,
                  );
                  final Offset stemTip = Offset(
                    hookAnchorX,
                    pose.stemTipOffsetY,
                  );

                  final double sheetAlpha = (pose.sheetOpacity * pose.contentOpacity)
                      .clamp(0.0, 1.0);

                  // Tight logical bounds keep rasterization and dissolve
                  // saveLayer allocations confined to the botanical stem strip
                  // and tiny front tendril clasp instead of the full viewport.
                  final double stemHalfSpread = isWide ? 128.0 : 108.0;
                  final double stemLeft =
                      (math.min(stemTip.dx, hookAnchor.dx) - stemHalfSpread)
                          .clamp(0.0, w);
                  final double stemRight =
                      (math.max(stemTip.dx, hookAnchor.dx) + stemHalfSpread)
                          .clamp(0.0, w);
                  final double stemBottom =
                      (math.max(stemTip.dy, hookAnchor.dy) + 32.0)
                          .clamp(0.0, h);
                  final double stemBoxW = math.max(0.0, stemRight - stemLeft);
                  final double stemBoxH = math.max(0.0, stemBottom);

                  final double claspW = isWide ? 84.0 : 72.0;
                  final double claspH = isWide ? 60.0 : 52.0;
                  final double claspLeft = hookAnchor.dx - claspW * 0.5;
                  final double claspTop = hookAnchor.dy - claspH * 0.5;

                  // Keep _OpeningNoteSheet mounted at a fixed tree position
                  // and fade per primitive (zero Opacity widget, zero offscreen
                  // saveLayer, zero remount on dissolve start).
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // Full-opacity botanical veil once settled (zero blur,
                      // zero saveLayer, zero luminance jump on route swap).
                      ExcludeSemantics(
                        child: ColoredBox(
                          color: scrimColor.withValues(
                            alpha: pose.scrimOpacity,
                          ),
                        ),
                      ),

                      // Layer 1: Descending sinuous stem, leaves & back loop.
                      Positioned(
                        left: stemLeft,
                        top: 0.0,
                        width: stemBoxW,
                        height: stemBoxH,
                        child: ExcludeSemantics(
                          child: CustomPaint(
                            painter: _BotanicalStemAndBackHookPainter(
                              palette: palette,
                              stemTip: stemTip,
                              hookAnchor: hookAnchor,
                              pose: pose,
                              isWide: isWide,
                              opacity: pose.contentOpacity,
                              originOffset: Offset(stemLeft, 0.0),
                            ),
                          ),
                        ),
                      ),

                      // Layer 2: Selected note sheet hanging from top center.
                      // Removed once contentFade finishes so no border/shadow
                      // geometry can linger during the tail of the veil fade.
                      if (pose.contentOpacity > 0.004)
                        Positioned(
                          left: hookAnchorX - sheetWidth * 0.5,
                          top: currentSheetTop,
                          width: sheetWidth,
                          height: sheetHeight,
                          child: Transform(
                            alignment: Alignment.topCenter,
                            transform: Matrix4.rotationZ(pose.sheetTiltRadians)
                              ..scaleByDouble(
                                pose.sheetScale,
                                pose.sheetScale,
                                1.0,
                                1.0,
                              ),
                            child: SizedBox(
                              width: sheetWidth,
                              height: sheetHeight,
                              child: _OpeningNoteSheet(
                                title: displayTitle,
                                encodedPreview: widget.data.encodedPreview,
                                fallbackIcon: widget.data.fallbackIcon,
                                palette: palette,
                                opacity: sheetAlpha,
                              ),
                            ),
                          ),
                        ),

                      // Layer 3: Front curling tendril clasp gripping the edge.
                      Positioned(
                        left: claspLeft,
                        top: claspTop,
                        width: claspW,
                        height: claspH,
                        child: ExcludeSemantics(
                          child: CustomPaint(
                            painter: _BotanicalFrontTendrilHookPainter(
                              palette: palette,
                              stemTip: stemTip,
                              hookAnchor: hookAnchor,
                              pose: pose,
                              isWide: isWide,
                              opacity: pose.contentOpacity,
                              originOffset: Offset(claspLeft, claspTop),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Paper sheet carrying the real note thumbnail (or botanical lined-paper
/// fallback) and the note title. Fades via per-primitive alpha modulation so
/// dissolving never allocates an offscreen `saveLayer` or extra `QueueSubmit`.
class _OpeningNoteSheet extends StatelessWidget {
  const _OpeningNoteSheet({
    required this.title,
    required this.encodedPreview,
    required this.fallbackIcon,
    required this.palette,
    this.opacity = 1.0,
  });

  final String title;
  final String? encodedPreview;
  final IconData fallbackIcon;
  final BotanicalPalette palette;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final bool isDark = palette.isDark;
    final double alpha = opacity.clamp(0.0, 1.0);
    final BorderRadius radius = BorderRadius.circular(10);
    final Color paperColor = _withScaledAlpha(palette.thumbnailPaper, alpha);
    final Color borderColor = _withScaledAlpha(palette.thumbnailBorder, alpha);
    final Color raisedColor = _withScaledAlpha(palette.surfaceRaised, alpha);
    final Color dividerColor = _withScaledAlpha(palette.divider, alpha);
    final Color inkColor = _withScaledAlpha(palette.ink, alpha);
    final Color eyeletBg = _withScaledAlpha(
      palette.background.withValues(alpha: 0.92),
      alpha,
    );
    final Color shadowBase = isDark
        ? Colors.black.withValues(alpha: 0.38)
        : const Color(0xFF18281B).withValues(alpha: 0.10);
    final Color shadowColor = _withScaledAlpha(shadowBase, alpha);
    final bool hasShadow = shadowColor.a > 0.0;
    final bool hasBorder = borderColor.a > 0.0;
    final bool hasDivider = dividerColor.a > 0.0;

    // Plain DecoratedBox + ClipRRect (no Material / _MaterialInterior):
    // Material implicitly tweens ShapeBorder over 200 ms, which left the dark
    // outer BorderSide lingering after the fill and preview faded out.
    return Container(
      decoration: BoxDecoration(
        color: paperColor,
        borderRadius: radius,
        boxShadow: hasShadow
            ? [
                BoxShadow(
                  color: shadowColor,
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      foregroundDecoration: hasBorder
          ? BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: borderColor, width: 1.2),
            )
          : null,
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, slot) {
                      final double dpr = MediaQuery.devicePixelRatioOf(
                        context,
                      );
                      final Size slotSize = slot.biggest;
                      return DocumentPreviewImage(
                        encoded: encodedPreview,
                        fallbackIcon: fallbackIcon,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.medium,
                        fallback: CustomPaint(
                          key: const ValueKey('opening-sheet-lined-fallback'),
                          painter: _LinedPaperFallbackPainter(
                            palette: palette,
                            opacity: alpha,
                          ),
                        ),
                        imageBuilder: (context, image) {
                          final Size imageSize = Size(
                            image.width.toDouble(),
                            image.height.toDouble(),
                          );
                          final Size displaySize =
                              BotanicalOpeningPreview.computeDisplaySize(
                                imageSize: imageSize,
                                slotSize: slotSize,
                                devicePixelRatio: dpr,
                              );
                          final bool isInset =
                              displaySize.width < slotSize.width - 2.0 ||
                              displaySize.height < slotSize.height - 2.0;
                          final Color insetBorderColor = _withScaledAlpha(
                            palette.border.withValues(
                              alpha: palette.isDark ? 0.85 : 0.72,
                            ),
                            alpha,
                          );
                          final bool hasInsetBorder =
                              isInset && insetBorderColor.a > 0.0;
                          final Widget raw = RawImage(
                            image: image,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.medium,
                            opacity: alpha >= 0.999
                                ? null
                                : AlwaysStoppedAnimation<double>(alpha),
                          );
                          return Center(
                            child: Container(
                              key: const ValueKey(
                                'opening-sheet-preview-frame',
                              ),
                              width: displaySize.width,
                              height: displaySize.height,
                              foregroundDecoration: hasInsetBorder
                                  ? BoxDecoration(
                                      border: Border.all(
                                        color: insetBorderColor,
                                        width: 0.8,
                                      ),
                                    )
                                  : null,
                              child: raw,
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
                Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
                  decoration: BoxDecoration(
                    color: raisedColor,
                    border: hasDivider
                        ? Border(
                            top: BorderSide(color: dividerColor, width: 1),
                          )
                        : null,
                  ),
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 13.0,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                      letterSpacing: -0.1,
                      color: inkColor,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ],
            ),

            // Subtle punched eyelet notch at top center where the tendril hooks.
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: eyeletBg,
                    border: hasBorder
                        ? Border.all(
                            color: borderColor,
                            width: 1.2,
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ruled botanical paper sheet fallback when no real thumbnail is available.
class _LinedPaperFallbackPainter extends CustomPainter {
  const _LinedPaperFallbackPainter({
    required this.palette,
    this.opacity = 1.0,
  });

  final BotanicalPalette palette;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final double alpha = opacity.clamp(0.0, 1.0);
    // Background paper is already drawn by the enclosing Material card.
    // Subtle folded top-right corner accent matching SectionNotesList.
    final double fold = math.min(size.width * 0.16, 26.0);
    final Path flap = Path()
      ..moveTo(size.width - fold, 0)
      ..lineTo(size.width, fold)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(
      flap,
      Paint()
        ..style = PaintingStyle.fill
        ..color = _withScaledAlpha(palette.surface, alpha),
    );
    final Path crease = Path()
      ..moveTo(size.width - fold, 0)
      ..lineTo(size.width - fold, fold)
      ..lineTo(size.width, fold);
    canvas.drawPath(
      crease,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeJoin = StrokeJoin.round
        ..color = _withScaledAlpha(palette.thumbnailBorder, alpha),
    );

    // Delicate vertical botanical margin line.
    final double marginX = size.width * 0.17;
    canvas.drawLine(
      Offset(marginX, size.height * 0.12),
      Offset(marginX, size.height * 0.90),
      Paint()
        ..color = _withScaledAlpha(
          palette.accent.withValues(alpha: palette.isDark ? 0.22 : 0.16),
          alpha,
        )
        ..strokeWidth = 0.9,
    );

    // Subtle horizontal ruled lines.
    final Paint linePaint = Paint()
      ..color = _withScaledAlpha(
        palette.thumbnailLine.withValues(
          alpha: palette.isDark ? 0.42 : 0.48,
        ),
        alpha,
      )
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    final double lineLeft = size.width * 0.10;
    final double lineRight = size.width * 0.90;
    const int lines = 8;
    final double startY = size.height * 0.22;
    final double endY = size.height * 0.88;
    final double step = (endY - startY) / (lines - 1);
    for (int i = 0; i < lines; i++) {
      final double y = startY + step * i;
      final double right = i == lines - 1
          ? lineLeft + (lineRight - lineLeft) * 0.58
          : (i == 0 ? size.width - fold - 10 : lineRight);
      if (right > lineLeft) {
        canvas.drawLine(Offset(lineLeft, y), Offset(right, y), linePaint);
      }
    }

    // Small muted heading flourish above the first line.
    final Paint titleBar = Paint()
      ..color = _withScaledAlpha(
        palette.accent.withValues(alpha: palette.isDark ? 0.34 : 0.24),
        alpha,
      )
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(marginX + 6, size.height * 0.14),
      Offset(size.width * 0.56, size.height * 0.14),
      titleBar,
    );
  }

  @override
  bool shouldRepaint(_LinedPaperFallbackPainter oldDelegate) =>
      oldDelegate.palette.brightness != palette.brightness ||
      (oldDelegate.opacity - opacity).abs() > 0.001;
}

/// Paints the sinuous descending stem, small organic leaves, and the back half
/// of the curling tendril loop passing behind the top edge of the note sheet.
class _BotanicalStemAndBackHookPainter extends CustomPainter {
  const _BotanicalStemAndBackHookPainter({
    required this.palette,
    required this.stemTip,
    required this.hookAnchor,
    required this.pose,
    required this.isWide,
    this.opacity = 1.0,
    this.originOffset = Offset.zero,
  });

  final BotanicalPalette palette;
  final Offset stemTip;
  final Offset hookAnchor;
  final BotanicalOpeningPose pose;
  final bool isWide;
  final double opacity;
  final Offset originOffset;

  static const List<_StemLeafSpec> _leaves = <_StemLeafSpec>[
    _StemLeafSpec(distUp: 58.0, isRight: true, size: 42.0, variant: 0),
    _StemLeafSpec(distUp: 118.0, isRight: false, size: 48.0, variant: 1),
    _StemLeafSpec(distUp: 184.0, isRight: true, size: 40.0, variant: 2),
    _StemLeafSpec(distUp: 250.0, isRight: false, size: 44.0, variant: 3),
  ];

  /// Stem centerline X at distance `s <= 0` above [stemTip].
  double _stemX(double s) => stemTip.dx + _stemOffsetX(s, isWide: isWide);

  @override
  void paint(Canvas canvas, Size size) {
    final double clampedOpacity = opacity.clamp(0.0, 1.0);
    if (clampedOpacity <= 0.004) return;
    final double tipY = stemTip.dy;
    if (tipY <= -16.0) return;

    final double topS = -tipY - 26.0;
    if (topS >= 0.0) return;

    final _OpeningVectorAssets assets = _OpeningVectorAssets.forConfig(
      palette: palette,
      isWide: isWide,
    );
    // Modulate paint/shader alphas directly instead of allocating a
    // variable-size offscreen saveLayer every dissolve frame.
    assets.applyOpacity(clampedOpacity);

    canvas.save();
    if (originOffset != Offset.zero) {
      canvas.translate(-originOffset.dx, -originOffset.dy);
    }

    // 1. Back arc of the tendril eyelet curving behind the paper edge.
    if (pose.hookProgress > 0.02) {
      canvas.save();
      canvas.translate(hookAnchor.dx, hookAnchor.dy);
      assets.backArcCurl.paint(canvas, pose.hookProgress);
      canvas.restore();
    }

    // 2. Small organic leaves with curved petioles riding along the stem.
    for (int i = 0; i < _leaves.length; i++) {
      final _StemLeafSpec spec = _leaves[i];
      final double y = tipY - spec.distUp;
      if (y < -60.0) continue;
      // Stagger leaf unfurling gently from lower (first visible) to upper.
      final double localFactor = ((pose.leafScale - i * 0.07) / 0.85).clamp(
        0.0,
        1.08,
      );
      if (localFactor <= 0.02) continue;
      _paintStemLeaf(canvas, assets.leaves[i], spec, y, localFactor);
    }

    // 3. Graceful decorative side tendril branching from the mid stem.
    const double tendrilDist = 88.0;
    if (tipY - tendrilDist > -30.0 && pose.leafScale > 0.25) {
      final double anchorY = tipY - tendrilDist;
      final double anchorX = _stemX(-tendrilDist);
      final double leafProgress = pose.leafScale.clamp(0.0, 1.0);
      canvas.save();
      canvas.translate(anchorX, anchorY);
      if (leafProgress < 0.999) {
        canvas.scale(leafProgress);
      }
      assets.sideTendrilCurl.paint(canvas, leafProgress);
      canvas.restore();
    }

    // 4. Main continuous sinuous tapered watercolor stem.
    _paintStem(canvas, assets, topS: topS, tipY: tipY);

    // 5. While descending (before hook latches), show a small curling tip
    // reaching eagerly toward the waiting sheet.
    if (pose.hookProgress < 0.35) {
      final double reachAlpha = (1.0 - pose.hookProgress / 0.35).clamp(
        0.0,
        1.0,
      );
      canvas.save();
      canvas.translate(stemTip.dx, stemTip.dy);
      assets.preCurl.paint(canvas, reachAlpha);
      canvas.restore();
    }
    canvas.restore();
  }

  void _paintStem(
    Canvas canvas,
    _OpeningVectorAssets assets, {
    required double topS,
    required double tipY,
  }) {
    const double step = 6.0;
    final List<double> cx = assets.stemCenterX;
    final List<double> cy = assets.stemCenterY;
    final List<double> lx = assets.stemLeftX;
    final List<double> ly = assets.stemLeftY;
    final List<double> rx = assets.stemRightX;
    final List<double> ry = assets.stemRightY;
    final List<double> sx = assets.stemSheenX;
    final List<double> sy = assets.stemSheenY;
    cx.clear();
    cy.clear();
    lx.clear();
    ly.clear();
    rx.clear();
    ry.clear();
    sx.clear();
    sy.clear();

    // Work in stemTip.dx-local coordinates so the cached gradient shader aligns
    // with the stem wave across every frame without recreating shaders.
    for (double s = topS; s <= 0.0; s += step) {
      cx.add(_stemOffsetX(s, isWide: isWide));
      cy.add(tipY + s);
    }
    if (cx.isEmpty || cy.last < tipY) {
      cx.add(_stemOffsetX(0.0, isWide: isWide));
      cy.add(tipY);
    }
    final int n = cx.length;
    if (n < 2) return;

    final double tipHalf = isWide ? 2.0 : 1.7;
    final double baseHalf = isWide ? 4.8 : 4.0;
    final double halfSpan = baseHalf - tipHalf;

    for (int i = 0; i < n; i++) {
      final double px = cx[i];
      final double py = cy[i];
      final double distRatio = ((tipY - py) / 360.0).clamp(0.0, 1.0);
      final double halfW = tipHalf + halfSpan * distRatio;
      final int prevIdx = i > 0 ? i - 1 : 0;
      final int nextIdx = i < n - 1 ? i + 1 : n - 1;
      final double vx = cx[nextIdx] - cx[prevIdx];
      final double vy = cy[nextIdx] - cy[prevIdx];
      final double len = math.sqrt(vx * vx + vy * vy);
      final double nx;
      final double ny;
      if (len < 1e-6) {
        nx = 1.0;
        ny = 0.0;
      } else {
        nx = -vy / len;
        ny = vx / len;
      }
      lx.add(px + nx * halfW);
      ly.add(py + ny * halfW);
      rx.add(px - nx * halfW);
      ry.add(py - ny * halfW);
      final double sheenOffset = halfW * 0.30;
      sx.add(px + nx * sheenOffset);
      sy.add(py + ny * sheenOffset);
    }

    final Path stemPath = assets.scratchStemPath..reset();
    stemPath.moveTo(lx[0], ly[0]);
    for (int i = 1; i < n; i++) {
      stemPath.lineTo(lx[i], ly[i]);
    }
    for (int i = n - 1; i >= 0; i--) {
      stemPath.lineTo(rx[i], ry[i]);
    }
    stemPath.close();

    final Path sheenPath = assets.scratchSheenPath..reset();
    sheenPath.moveTo(sx[0], sy[0]);
    for (int i = 1; i < n; i++) {
      sheenPath.lineTo(sx[i], sy[i]);
    }

    canvas.save();
    canvas.translate(stemTip.dx, 0.0);
    canvas.drawPath(stemPath, assets.stemFillPaint);
    // Sheen sits strictly at 0.30 * halfW inside the stem centerline, so no
    // GPU clipPath mask pass is needed.
    canvas.drawPath(sheenPath, assets.stemSheenPaint);
    canvas.drawPath(stemPath, assets.stemEdgePaint);
    canvas.restore();
  }

  void _paintStemLeaf(
    Canvas canvas,
    _LeafVectorAsset leafAsset,
    _StemLeafSpec spec,
    double stemY,
    double localFactor,
  ) {
    final double stemX = _stemX(-spec.distUp);
    final double dir = spec.isRight ? 1.0 : -1.0;
    final double baseAngle = spec.isRight ? -0.22 : (math.pi + 0.22);
    final double angle = baseAngle + dir * pose.leafDragRadians;

    // Petiole ribbon scaled from the stem anchor using precomputed path & shader.
    canvas.save();
    canvas.translate(stemX, stemY);
    if ((localFactor - 1.0).abs() > 0.001) {
      canvas.scale(localFactor);
    }
    canvas.drawPath(leafAsset.petiolePath, leafAsset.petiolePaint);

    // Leaf body positioned at the tip of the petiole in the same scaled space.
    canvas.translate(leafAsset.leafCenterOffset.dx, leafAsset.leafCenterOffset.dy);
    canvas.rotate(angle);
    if (!spec.isRight) {
      canvas.scale(1.0, -1.0);
    }
    canvas.drawPath(leafAsset.leafPath, leafAsset.fillPaint);
    // Veins are pre-clamped strictly inside the leaf silhouette, avoiding 4
    // clipPath mask passes per frame at 120 Hz.
    canvas.drawPath(leafAsset.mainVeinPath, leafAsset.mainVeinPaint);
    canvas.drawPath(leafAsset.subVeinsPath, leafAsset.subVeinsPaint);
    canvas.drawPath(leafAsset.leafPath, leafAsset.edgePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BotanicalStemAndBackHookPainter oldDelegate) =>
      oldDelegate.palette.brightness != palette.brightness ||
      oldDelegate.stemTip != stemTip ||
      oldDelegate.hookAnchor != hookAnchor ||
      oldDelegate.pose != pose ||
      oldDelegate.isWide != isWide ||
      oldDelegate.opacity != opacity ||
      oldDelegate.originOffset != originOffset;
}

/// Paints the front curling tendril clasp and stem node bead in front of the
/// sheet's top edge so the paper unmistakably hangs from the vine loop.
class _BotanicalFrontTendrilHookPainter extends CustomPainter {
  const _BotanicalFrontTendrilHookPainter({
    required this.palette,
    required this.stemTip,
    required this.hookAnchor,
    required this.pose,
    required this.isWide,
    this.opacity = 1.0,
    this.originOffset = Offset.zero,
  });

  final BotanicalPalette palette;
  final Offset stemTip;
  final Offset hookAnchor;
  final BotanicalOpeningPose pose;
  final bool isWide;
  final double opacity;
  final Offset originOffset;

  @override
  void paint(Canvas canvas, Size size) {
    final double clampedOpacity = opacity.clamp(0.0, 1.0);
    if (clampedOpacity <= 0.004) return;
    final double p = pose.hookProgress.clamp(0.0, 1.0);
    if (p <= 0.05) return;

    final _OpeningVectorAssets assets = _OpeningVectorAssets.forConfig(
      palette: palette,
      isWide: isWide,
    );
    // Modulate paint/shader alphas directly instead of allocating an offscreen
    // saveLayer for the small front tendril clasp during dissolve.
    assets.applyOpacity(clampedOpacity);

    canvas.save();
    if (originOffset != Offset.zero) {
      canvas.translate(-originOffset.dx, -originOffset.dy);
    }

    canvas.translate(hookAnchor.dx, hookAnchor.dy);

    // Subtle soft shadow behind the clasp reusing pre-sampled segments.
    assets.claspShadowPaint.color = _withScaledAlpha(
      assets.claspShadowBaseColor,
      p * clampedOpacity,
    );
    assets.frontClaspCurl.paintWithOverride(canvas, p, assets.claspShadowPaint);
    assets.frontClaspCurl.paint(canvas, p);

    // Tiny companion tendril curl flicking gracefully off the right side.
    if (p > 0.35) {
      final double subP = ((p - 0.35) / 0.65).clamp(0.0, 1.0);
      assets.flourishCurl.paint(canvas, subP);
    }

    // Small organic calyx/node bead joining stem tip to the tendril loop.
    final double nodeScale = 0.65 + 0.35 * p;
    canvas.save();
    canvas.translate(0.0, -4.5);
    if ((nodeScale - 1.0).abs() > 0.001) {
      canvas.scale(nodeScale);
    }
    canvas.drawCircle(Offset.zero, assets.nodeRadius, assets.nodeFillPaint);
    canvas.drawCircle(Offset.zero, assets.nodeRadius, assets.nodeEdgePaint);
    canvas.restore();

    canvas.restore();
  }

  @override
  bool shouldRepaint(_BotanicalFrontTendrilHookPainter oldDelegate) =>
      oldDelegate.palette.brightness != palette.brightness ||
      oldDelegate.stemTip != stemTip ||
      oldDelegate.hookAnchor != hookAnchor ||
      oldDelegate.pose != pose ||
      oldDelegate.isWide != isWide ||
      oldDelegate.opacity != opacity ||
      oldDelegate.originOffset != originOffset;
}

double _stemOffsetX(double s, {required bool isWide}) {
  final double absS = -s;
  final double env = (absS / 52.0).clamp(0.0, 1.0);
  final double amp1 = isWide ? 18.0 : 14.0;
  final double amp2 = isWide ? 4.8 : 3.6;
  final double wave =
      amp1 * math.sin(absS * 0.028 + 0.22) +
      amp2 * math.sin(absS * 0.061 - 0.5);
  return wave * env;
}

Color _withScaledAlpha(Color base, double opacity) {
  if (opacity >= 0.999) return base;
  final int a = (base.a * opacity * 255.0).round().clamp(0, 255);
  return Color((base.toARGB32() & 0x00FFFFFF) | (a << 24));
}

void _applyShaderAlpha(Paint paint, double opacity) {
  final int a = (opacity * 255.0).round().clamp(0, 255);
  paint.color = Color(0x00FFFFFF | (a << 24));
}

/// Bounded in-memory cache (at most 4 entries: light/dark × narrow/wide) of
/// pure vector Paths and Paints for the botanical opening gesture.
/// Contains zero document data, zero images, and zero persistent disk state.
class _OpeningVectorAssets {
  _OpeningVectorAssets._({
    required this.stemFillPaint,
    required this.stemSheenPaint,
    required this.stemSheenBaseColor,
    required this.stemEdgePaint,
    required this.stemEdgeBaseColor,
    required this.leaves,
    required this.backArcCurl,
    required this.sideTendrilCurl,
    required this.preCurl,
    required this.frontClaspCurl,
    required this.flourishCurl,
    required this.claspShadowPaint,
    required this.claspShadowBaseColor,
    required this.nodeRadius,
    required this.nodeFillPaint,
    required this.nodeEdgePaint,
    required this.nodeEdgeBaseColor,
  });

  static final Map<int, _OpeningVectorAssets> _cache =
      <int, _OpeningVectorAssets>{};

  static _OpeningVectorAssets forConfig({
    required BotanicalPalette palette,
    required bool isWide,
  }) {
    final int key = (palette.isDark ? 2 : 0) | (isWide ? 1 : 0);
    return _cache.putIfAbsent(
      key,
      () => _OpeningVectorAssets._build(palette: palette, isWide: isWide),
    );
  }

  final Paint stemFillPaint;
  final Paint stemSheenPaint;
  final Color stemSheenBaseColor;
  final Paint stemEdgePaint;
  final Color stemEdgeBaseColor;
  final List<_LeafVectorAsset> leaves;
  final _TaperedCurlAsset backArcCurl;
  final _TaperedCurlAsset sideTendrilCurl;
  final _TaperedCurlAsset preCurl;
  final _TaperedCurlAsset frontClaspCurl;
  final _TaperedCurlAsset flourishCurl;
  final Paint claspShadowPaint;
  final Color claspShadowBaseColor;
  final double nodeRadius;
  final Paint nodeFillPaint;
  final Paint nodeEdgePaint;
  final Color nodeEdgeBaseColor;
  double _lastOpacity = 1.0;

  // Reusable single-threaded scratch buffers for stem geometry per frame.
  final Path scratchStemPath = Path();
  final Path scratchSheenPath = Path();
  final List<double> stemCenterX = <double>[];
  final List<double> stemCenterY = <double>[];
  final List<double> stemLeftX = <double>[];
  final List<double> stemLeftY = <double>[];
  final List<double> stemRightX = <double>[];
  final List<double> stemRightY = <double>[];
  final List<double> stemSheenX = <double>[];
  final List<double> stemSheenY = <double>[];

  /// Scales alpha on all cached paints and shaders in-place. No-op while
  /// opacity is unchanged (e.g. steady `1.0` throughout descent/hook/lift).
  void applyOpacity(double opacity) {
    final double clamped = opacity.clamp(0.0, 1.0);
    if ((_lastOpacity - clamped).abs() <= 0.001) return;
    _lastOpacity = clamped;
    _applyShaderAlpha(stemFillPaint, clamped);
    stemSheenPaint.color = _withScaledAlpha(stemSheenBaseColor, clamped);
    stemEdgePaint.color = _withScaledAlpha(stemEdgeBaseColor, clamped);
    for (int i = 0; i < leaves.length; i++) {
      leaves[i].applyOpacity(clamped);
    }
    backArcCurl.applyOpacity(clamped);
    sideTendrilCurl.applyOpacity(clamped);
    preCurl.applyOpacity(clamped);
    frontClaspCurl.applyOpacity(clamped);
    flourishCurl.applyOpacity(clamped);
    _applyShaderAlpha(nodeFillPaint, clamped);
    nodeEdgePaint.color = _withScaledAlpha(nodeEdgeBaseColor, clamped);
  }

  static _OpeningVectorAssets _build({
    required BotanicalPalette palette,
    required bool isWide,
  }) {
    final double maxWaveSpan = (isWide ? 18.0 + 4.8 + 4.8 : 14.0 + 3.6 + 4.0);
    final stemFillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          palette.stemHighlight,
          palette.stemMid,
          palette.stemDark,
        ],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(Rect.fromLTRB(-maxWaveSpan, 0.0, maxWaveSpan, 1.0));

    final Color stemSheenBaseColor = palette.stemSheen;
    final stemSheenPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.6
      ..color = stemSheenBaseColor;

    final Color stemEdgeBaseColor = palette.stemDark.withValues(alpha: 0.44);
    final stemEdgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..strokeJoin = StrokeJoin.round
      ..color = stemEdgeBaseColor;

    final double leafScaleBase = isWide ? 1.08 : 0.94;
    final leaves = <_LeafVectorAsset>[
      for (final spec in _BotanicalStemAndBackHookPainter._leaves)
        _LeafVectorAsset.build(
          palette: palette,
          spec: spec,
          isWide: isWide,
          leafScaleBase: leafScaleBase,
        ),
    ];

    final Path backArc = Path()
      ..moveTo(0.0, -6.0)
      ..cubicTo(-16.0, -14.0, -22.0, 2.0, -6.0, 13.0)
      ..cubicTo(4.0, 18.0, 14.0, 12.0, 10.0, -2.0);
    final backArcCurl = _TaperedCurlAsset.fromPath(
      backArc,
      palette: palette,
      baseWidth: isWide ? 3.2 : 2.8,
      segments: 14,
    );

    final double tScale = isWide ? 1.0 : 0.84;
    final Path sideTendril = Path()
      ..moveTo(0.0, 0.0)
      ..cubicTo(
        -16.0 * tScale,
        -10.0 * tScale,
        -36.0 * tScale,
        -18.0 * tScale,
        -40.0 * tScale,
        2.0 * tScale,
      )
      ..cubicTo(
        -42.0 * tScale,
        14.0 * tScale,
        -28.0 * tScale,
        19.0 * tScale,
        -24.0 * tScale,
        9.0 * tScale,
      )
      ..cubicTo(
        -21.0 * tScale,
        2.0 * tScale,
        -29.0 * tScale,
        -2.0 * tScale,
        -32.0 * tScale,
        -7.0 * tScale,
      );
    final sideTendrilCurl = _TaperedCurlAsset.fromPath(
      sideTendril,
      palette: palette,
      baseWidth: isWide ? 1.85 : 1.55,
      segments: 14,
    );

    final Path preCurlPath = Path()
      ..moveTo(0.0, 0.0)
      ..cubicTo(4.0, 10.0, -11.0, 18.0, -8.0, 6.0);
    final preCurl = _TaperedCurlAsset.fromPath(
      preCurlPath,
      palette: palette,
      baseWidth: isWide ? 2.6 : 2.2,
      segments: 10,
    );

    final double claspBaseW = isWide ? 3.2 : 2.7;
    final Path claspPath = Path()
      ..moveTo(0.0, -5.5)
      ..cubicTo(14.0, -8.5, 17.5, 9.0, 3.0, 13.5)
      ..cubicTo(-7.5, 16.5, -13.5, 6.5, -4.5, 3.5);
    final frontClaspCurl = _TaperedCurlAsset.fromPath(
      claspPath,
      palette: palette,
      baseWidth: claspBaseW,
      segments: 14,
    );

    final Path flourishPath = Path()
      ..moveTo(3.0, -4.0)
      ..cubicTo(18.0, -14.0, 28.0, -4.0, 21.0, 6.0)
      ..cubicTo(16.0, 12.0, 12.0, 5.0, 16.0, 1.5);
    final flourishCurl = _TaperedCurlAsset.fromPath(
      flourishPath,
      palette: palette,
      baseWidth: isWide ? 1.85 : 1.55,
      segments: 12,
    );

    final Color claspShadowBaseColor = palette.isDark
        ? Colors.black.withValues(alpha: 0.35)
        : const Color(0xFF18281B).withValues(alpha: 0.14);
    final claspShadowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = claspBaseW + 1.2
      ..color = claspShadowBaseColor;

    final double nodeR = isWide ? 4.2 : 3.6;
    final nodeFillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.35),
        colors: <Color>[
          palette.stemHighlight,
          palette.stemMid,
          palette.stemDark,
        ],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: nodeR));

    final Color nodeEdgeBaseColor = palette.stemDark.withValues(alpha: 0.55);
    final nodeEdgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = nodeEdgeBaseColor;

    return _OpeningVectorAssets._(
      stemFillPaint: stemFillPaint,
      stemSheenPaint: stemSheenPaint,
      stemSheenBaseColor: stemSheenBaseColor,
      stemEdgePaint: stemEdgePaint,
      stemEdgeBaseColor: stemEdgeBaseColor,
      leaves: leaves,
      backArcCurl: backArcCurl,
      sideTendrilCurl: sideTendrilCurl,
      preCurl: preCurl,
      frontClaspCurl: frontClaspCurl,
      flourishCurl: flourishCurl,
      claspShadowPaint: claspShadowPaint,
      claspShadowBaseColor: claspShadowBaseColor,
      nodeRadius: nodeR,
      nodeFillPaint: nodeFillPaint,
      nodeEdgePaint: nodeEdgePaint,
      nodeEdgeBaseColor: nodeEdgeBaseColor,
    );
  }
}

class _LeafVectorAsset {
  const _LeafVectorAsset({
    required this.petiolePath,
    required this.petiolePaint,
    required this.leafCenterOffset,
    required this.leafPath,
    required this.fillPaint,
    required this.mainVeinPath,
    required this.mainVeinPaint,
    required this.subVeinsPath,
    required this.subVeinsPaint,
    required this.veinBaseColor,
    required this.edgePaint,
    required this.edgeBaseColor,
  });

  final Path petiolePath;
  final Paint petiolePaint;
  final Offset leafCenterOffset;
  final Path leafPath;
  final Paint fillPaint;
  final Path mainVeinPath;
  final Paint mainVeinPaint;
  final Path subVeinsPath;
  final Paint subVeinsPaint;
  final Color veinBaseColor;
  final Paint edgePaint;
  final Color edgeBaseColor;

  void applyOpacity(double opacity) {
    _applyShaderAlpha(petiolePaint, opacity);
    _applyShaderAlpha(fillPaint, opacity);
    final Color veinColor = _withScaledAlpha(veinBaseColor, opacity);
    mainVeinPaint.color = veinColor;
    subVeinsPaint.color = veinColor;
    edgePaint.color = _withScaledAlpha(edgeBaseColor, opacity);
  }

  static _LeafVectorAsset build({
    required BotanicalPalette palette,
    required _StemLeafSpec spec,
    required bool isWide,
    required double leafScaleBase,
  }) {
    final double dir = spec.isRight ? 1.0 : -1.0;
    final double petioleLen = (isWide ? 24.0 : 19.0) * leafScaleBase;
    final double leafSize = spec.size * leafScaleBase;
    final Offset attachLocal = Offset(dir * petioleLen, -9.0 * leafScaleBase);
    final Offset cp1 = Offset(dir * petioleLen * 0.25, -8.0 * leafScaleBase);
    final Offset cp2 = Offset(
      dir * petioleLen * 0.72,
      attachLocal.dy + 5.0 * leafScaleBase,
    );

    final Path petiolePath = _buildRibbon(
      p0: Offset.zero,
      p1: cp1,
      p2: cp2,
      p3: attachLocal,
      startWidth: isWide ? 2.8 : 2.3,
      endWidth: isWide ? 1.5 : 1.25,
    );
    final Paint petiolePaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: <Color>[palette.stemDark, palette.stemMid, palette.stemLight],
      ).createShader(Rect.fromPoints(Offset.zero, attachLocal).inflate(8));

    final Offset leafCenterOffset = Offset(
      attachLocal.dx + dir * leafSize * 0.34,
      attachLocal.dy - leafSize * 0.10,
    );
    final BotanicalLeafPalette leafPalette = palette.leafVariant(spec.variant);
    final Path leafPath = _buildBotanicalLeaf(leafSize);
    final Rect bounds = Rect.fromCenter(
      center: Offset.zero,
      width: leafSize,
      height: leafSize,
    );
    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: const Alignment(-0.7, -0.8),
        end: const Alignment(0.7, 0.8),
        colors: <Color>[leafPalette.light, leafPalette.mid, leafPalette.dark],
        stops: const <double>[0.0, 0.52, 1.0],
      ).createShader(bounds);

    final double r = leafSize * 0.5;
    final Offset root = Offset(-r * 0.66, r * 0.44);
    final Path mainVeinPath = Path()
      ..moveTo(root.dx, root.dy)
      ..lineTo(r * 0.72, -r * 0.46);
    final Path subVeinsPath = Path()
      ..moveTo(-r * 0.14, r * 0.08)
      ..lineTo(r * 0.06, -r * 0.72)
      ..moveTo(-r * 0.05, r * 0.04)
      ..lineTo(r * 0.64, r * 0.14)
      ..moveTo(-r * 0.34, r * 0.22)
      ..lineTo(-r * 0.42, -r * 0.40);

    final Color veinColor = palette.leafVein.withValues(alpha: 0.65);
    final Paint mainVeinPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = isWide ? 1.0 : 0.85
      ..color = veinColor;
    final Paint subVeinsPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = isWide ? 0.72 : 0.6
      ..color = veinColor;
    final Color edgeBaseColor = leafPalette.edge;
    final Paint edgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..strokeJoin = StrokeJoin.round
      ..color = edgeBaseColor;

    return _LeafVectorAsset(
      petiolePath: petiolePath,
      petiolePaint: petiolePaint,
      leafCenterOffset: leafCenterOffset,
      leafPath: leafPath,
      fillPaint: fillPaint,
      mainVeinPath: mainVeinPath,
      mainVeinPaint: mainVeinPaint,
      subVeinsPath: subVeinsPath,
      subVeinsPaint: subVeinsPaint,
      veinBaseColor: veinColor,
      edgePaint: edgePaint,
      edgeBaseColor: edgeBaseColor,
    );
  }
}

/// Pre-sampled tapered curl segments so animating curls at 120 Hz performs zero
/// PathMetric computations, zero extractPath calls, and zero Color.lerp calls.
class _TaperedCurlAsset {
  const _TaperedCurlAsset({
    required this.segments,
    required this.paints,
    required this.baseColors,
  });

  final List<Path> segments;
  final List<Paint> paints;
  final List<Color> baseColors;

  void applyOpacity(double opacity) {
    for (int i = 0; i < paints.length; i++) {
      paints[i].color = _withScaledAlpha(baseColors[i], opacity);
    }
  }

  static _TaperedCurlAsset fromPath(
    Path path, {
    required BotanicalPalette palette,
    required double baseWidth,
    int segments = 12,
  }) {
    final List<Path> outPaths = <Path>[];
    final List<Paint> outPaints = <Paint>[];
    final List<Color> outBaseColors = <Color>[];
    for (final PathMetric metric in path.computeMetrics()) {
      final double total = metric.length;
      if (total <= 1.0) continue;
      for (int i = 0; i < segments; i++) {
        final double t0 = i / segments;
        final double t1 = (i + 1) / segments;
        final double taper = 1.0 - t0;
        final Color baseColor = Color.lerp(
          palette.tendrilEnd.withValues(alpha: 0.85),
          palette.stemDark,
          taper,
        )!;
        outPaths.add(metric.extractPath(total * t0, total * t1));
        outBaseColors.add(baseColor);
        outPaints.add(
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 0.7 + (baseWidth - 0.7) * math.pow(taper, 0.75)
            ..color = baseColor,
        );
      }
    }
    return _TaperedCurlAsset(
      segments: outPaths,
      paints: outPaints,
      baseColors: outBaseColors,
    );
  }

  void paint(Canvas canvas, double progress) {
    final double clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0.01) return;
    final int count = clamped >= 0.999
        ? segments.length
        : (segments.length * clamped).round().clamp(0, segments.length);
    for (int i = 0; i < count; i++) {
      canvas.drawPath(segments[i], paints[i]);
    }
  }

  void paintWithOverride(Canvas canvas, double progress, Paint paint) {
    final double clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0.01) return;
    final int count = clamped >= 0.999
        ? segments.length
        : (segments.length * clamped).round().clamp(0, segments.length);
    for (int i = 0; i < count; i++) {
      canvas.drawPath(segments[i], paint);
    }
  }
}

class _StemLeafSpec {
  const _StemLeafSpec({
    required this.distUp,
    required this.isRight,
    required this.size,
    required this.variant,
  });

  final double distUp;
  final bool isRight;
  final double size;
  final int variant;
}

/// 5-lobed organic vine leaf silhouette consistent with [SectionNotesList] and
/// [SectionVine].
Path _buildBotanicalLeaf(double size) {
  final double r = size * 0.5;
  double x(double v) => v * r;
  double y(double v) => v * r;
  return Path()
    ..moveTo(x(-0.72), y(0.46))
    ..cubicTo(x(-0.88), y(0.18), x(-0.92), y(-0.14), x(-0.62), y(-0.24))
    ..cubicTo(x(-0.72), y(-0.50), x(-0.46), y(-0.64), x(-0.26), y(-0.52))
    ..cubicTo(x(-0.14), y(-0.92), x(0.18), y(-0.98), x(0.32), y(-0.60))
    ..cubicTo(x(0.58), y(-0.68), x(0.84), y(-0.56), x(0.98), y(-0.46))
    ..cubicTo(x(0.84), y(-0.20), x(0.88), y(0.06), x(0.68), y(0.18))
    ..cubicTo(x(0.80), y(0.38), x(0.56), y(0.56), x(0.32), y(0.44))
    ..cubicTo(x(0.18), y(0.76), x(-0.18), y(0.84), x(-0.36), y(0.62))
    ..cubicTo(x(-0.52), y(0.66), x(-0.64), y(0.58), x(-0.72), y(0.46))
    ..close();
}

Offset _cubic(Offset p0, Offset p1, Offset p2, Offset p3, double t) {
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

Offset _norm(Offset v) {
  final double len = math.sqrt(v.dx * v.dx + v.dy * v.dy);
  if (len < 1e-6) return const Offset(0.0, -1.0);
  return Offset(v.dx / len, v.dy / len);
}

Path _buildRibbon({
  required Offset p0,
  required Offset p1,
  required Offset p2,
  required Offset p3,
  required double startWidth,
  required double endWidth,
  int samples = 12,
}) {
  final List<Offset> pts = <Offset>[
    for (int i = 0; i <= samples; i++) _cubic(p0, p1, p2, p3, i / samples),
  ];
  final List<Offset> left = <Offset>[];
  final List<Offset> right = <Offset>[];
  for (int i = 0; i < pts.length; i++) {
    final double t = i / samples;
    final Offset prev = pts[math.max(0, i - 1)];
    final Offset next = pts[math.min(pts.length - 1, i + 1)];
    final Offset tangent = _norm(next - prev);
    final Offset normal = Offset(-tangent.dy, tangent.dx);
    final double half = 0.5 * (startWidth + (endWidth - startWidth) * t);
    left.add(pts[i] + normal * half);
    right.add(pts[i] - normal * half);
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
