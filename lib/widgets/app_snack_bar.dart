import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Default auto-dismiss duration for informational SnackBars.
const Duration kAppSnackBarDuration = Duration(seconds: 4);

/// Default auto-dismiss duration for SnackBars carrying an action button
/// (for example, Undo / Restore), keeping them finite instead of persistent.
const Duration kAppSnackBarActionDuration = Duration(seconds: 5);

/// Default auto-dismiss duration for error SnackBars.
const Duration kAppSnackBarErrorDuration = Duration(seconds: 6);

/// Extended auto-dismiss duration when accessible navigation is enabled.
const Duration kAppSnackBarAccessibleDuration = Duration(seconds: 8);

/// Extended auto-dismiss duration for error SnackBars when accessible
/// navigation is enabled.
const Duration kAppSnackBarAccessibleErrorDuration = Duration(seconds: 10);

int _activeToken = 0;
ScaffoldMessengerState? _activeMessenger;
int? _currentToken;

/// Safe handle for dismissing a SnackBar without throwing if a newer
/// notification or route transition already replaced or cleared it.
class AppSnackBarHandle {
  AppSnackBarHandle._(this._close);

  final VoidCallback _close;
  bool _closed = false;

  static final AppSnackBarHandle noop = AppSnackBarHandle._(() {});

  void close() {
    if (_closed) return;
    _closed = true;
    _close();
  }
}

/// Resolves the effective auto-dismiss duration for a non-persistent SnackBar.
Duration resolveAppSnackBarDuration({
  Duration? duration,
  bool hasAction = false,
  bool isError = false,
  bool accessibleNavigation = false,
}) {
  if (duration != null) return duration;
  if (isError) {
    return accessibleNavigation
        ? kAppSnackBarAccessibleErrorDuration
        : kAppSnackBarErrorDuration;
  }
  if (accessibleNavigation) {
    return kAppSnackBarAccessibleDuration;
  }
  return hasAction ? kAppSnackBarActionDuration : kAppSnackBarDuration;
}

/// Clears any queued and currently visible SnackBars from [messenger].
void clearAppSnackBars(
  ScaffoldMessengerState? messenger, {
  bool immediate = true,
}) {
  if (messenger == null || !messenger.mounted) return;
  _activeToken++;
  _activeMessenger = null;
  _currentToken = null;
  if (immediate) {
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
  } else {
    messenger.clearSnackBars();
  }
}

/// Shows a single auto-dismissing SnackBar using [context]'s
/// [ScaffoldMessenger], immediately replacing any previous or queued SnackBar.
AppSnackBarHandle showAppSnackBar(
  BuildContext context, {
  required Widget content,
  SnackBarAction? action,
  Duration? duration,
  bool isError = false,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final accessibleNavigation =
      MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
  return showAppSnackBarWithMessenger(
    messenger,
    content: content,
    action: action,
    duration: duration,
    isError: isError,
    accessibleNavigation: accessibleNavigation,
  );
}

/// Shows a persistent SnackBar representing an active in-progress operation.
///
/// Always close it using the returned [AppSnackBarHandle]; calling `close()`
/// after replacement or navigation is a safe no-op.
AppSnackBarHandle showAppProgressSnackBar(
  BuildContext context, {
  required Widget content,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showAppSnackBarWithMessenger(
    messenger,
    content: content,
    persist: true,
  );
}

/// Shows a single SnackBar on [messenger], replacing any previous or queued
/// SnackBar.
///
/// Non-progress SnackBars explicitly pass `persist: false` so SnackBars with
/// actions auto-dismiss on Flutter versions where `persist` defaults to
/// `action != null`.
AppSnackBarHandle showAppSnackBarWithMessenger(
  ScaffoldMessengerState? messenger, {
  required Widget content,
  SnackBarAction? action,
  Duration? duration,
  bool isError = false,
  bool persist = false,
  bool? accessibleNavigation,
}) {
  if (messenger == null || !messenger.mounted) {
    return AppSnackBarHandle.noop;
  }

  final isAccessible =
      accessibleNavigation ??
      (messenger.context.mounted
          ? (MediaQuery.maybeAccessibleNavigationOf(messenger.context) ?? false)
          : false);
  final effectiveDuration = persist
      ? (duration ?? kAppSnackBarDuration)
      : resolveAppSnackBarDuration(
          duration: duration,
          hasAction: action != null,
          isError: isError,
          accessibleNavigation: isAccessible,
        );

  final token = ++_activeToken;
  _activeMessenger = messenger;
  _currentToken = token;

  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: content,
        action: action,
        duration: effectiveDuration,
        persist: persist,
      ),
    );

  return AppSnackBarHandle._(() {
    if (!messenger.mounted) return;
    if (!identical(_activeMessenger, messenger) || _currentToken != token) {
      return;
    }
    _activeMessenger = null;
    _currentToken = null;
    messenger.removeCurrentSnackBar();
  });
}

/// [NavigatorObserver] that clears any active or queued SnackBars across
/// [PageRoute] transitions so stale notifications never carry over between
/// home, sections, and files. Dialogs, bottom sheets, and popup menus do not
/// trigger clearing.
class AppSnackBarObserver extends NavigatorObserver {
  AppSnackBarObserver(this.messengerKey);

  final GlobalKey<ScaffoldMessengerState> messengerKey;

  void _clearIfMounted() {
    final messenger = messengerKey.currentState;
    if (messenger == null || !messenger.mounted) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      final token = _activeToken;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_activeToken != token) return;
        clearAppSnackBars(messengerKey.currentState);
      });
      return;
    }
    clearAppSnackBars(messenger);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) {
      _clearIfMounted();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) {
      _clearIfMounted();
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) {
      _clearIfMounted();
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is PageRoute<dynamic> || oldRoute is PageRoute<dynamic>) {
      _clearIfMounted();
    }
  }
}
