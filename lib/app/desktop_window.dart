import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fungi_app/ui/widgets/directory_layout.dart';
import 'package:screen_retriever/screen_retriever.dart' as screens;
import 'package:window_manager/window_manager.dart';

Rect initialWindowBounds(Rect workArea) {
  // Leave room for the native frame and title bar outside the client area.
  final width = math.min(DirectoryLayout.preferredWidth, workArea.width - 64);
  final height = math.min(720.0, workArea.height - 64);
  return Rect.fromCenter(center: workArea.center, width: width, height: height);
}

Rect desktopWorkArea(
  screens.Display primary,
  Iterable<screens.Display> displays,
  Offset cursor, {
  double? windowsScale,
}) {
  Rect area(screens.Display d) =>
      (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size);
  final fallback = area(primary);
  if (!cursor.isFinite) return fallback;
  var canEstimate = true;
  for (final display in displays) {
    // The cursor and setBounds use the window DPI, but the work area uses
    // the monitor DPI. Don't guess across incompatible coordinate spaces.
    final work = area(display);
    if (display.visiblePosition == null ||
        !work.isFinite ||
        work.isEmpty ||
        (windowsScale != null && display.scaleFactor != windowsScale)) {
      canEstimate = false;
      continue;
    }
    if (work.contains(cursor)) return work;
    if (display.visibleSize == null ||
        !display.size.isFinite ||
        display.size.isEmpty) {
      canEstimate = false;
    }
  }
  if (!canEstimate) return fallback;

  Rect? nearest;
  var best = double.infinity;
  for (final display in displays) {
    final work = area(display);
    final size = display.size;
    final far = size.bottomRight(work.topLeft);
    if (cursor.dx >= far.dx || cursor.dy >= far.dy) continue;

    if (windowsScale != null) {
      // On Windows screen_retriever 0.2.0 measures size from rcWork's
      // origin to rcMonitor's bottom right. Only the primary starts at (0, 0).
      if (work == fallback) {
        if (cursor.dx >= 0 && cursor.dy >= 0) return fallback;
        continue;
      }
      if (cursor.dx >= work.left && cursor.dy >= work.top) return work;
    } else if (cursor.dx < work.right - size.width ||
        cursor.dy < work.bottom - size.height) {
      // Linux reports full dimensions but not the full origin.
      // Even placing the entire inset on the leading edge can't reach here.
      continue;
    }

    final point = Offset(
      cursor.dx.clamp(work.left, work.right),
      cursor.dy.clamp(work.top, work.bottom),
    );
    final distance = (point - cursor).distanceSquared;
    // Windows omits left/top insets. Reject gaps as large as a screen.
    if (windowsScale != null &&
        distance >= work.shortestSide * work.shortestSide) {
      continue;
    }
    if (distance < best) {
      nearest = work;
      best = distance;
    } else if (distance == best) {
      nearest = null;
    }
  }
  return nearest ?? fallback;
}

Future<Rect?> _launchWorkArea() async {
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    // screen_retriever can use different Y origins for the mouse and screens.
    // window_manager expects a top-left offset from the primary screen.
    const channel = MethodChannel('fungi_app/desktop_window');
    final work = await channel.invokeMethod<Object?>('getLaunchWorkArea');
    if (work case {
      'primaryHeight': double primaryHeight,
      'minX': double left,
      'maxY': double maxY,
      'width': double width,
      'height': double height,
    }) {
      return Rect.fromLTWH(left, primaryHeight - maxY, width, height);
    }
    return null;
  }

  final screen = screens.screenRetriever;
  return desktopWorkArea(
    await screen.getPrimaryDisplay(),
    await screen.getAllDisplays(),
    await screen.getCursorScreenPoint(),
    windowsScale: Platform.isWindows
        ? windowManager.getDevicePixelRatio()
        : null,
  );
}

Future<void> positionDesktopWindow() async {
  try {
    final area = await _launchWorkArea();
    if (area != null && area.isFinite && area.shortestSide > 64) {
      // Set both together so centering never reads the old window size.
      await windowManager.setBounds(initialWindowBounds(area));
    }
  } on Exception catch (error) {
    // Keep the native window usable if the desktop cannot report its displays.
    debugPrint('Could not position the desktop window: $error');
  }
}
