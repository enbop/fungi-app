import 'dart:io' show Platform;
import 'dart:math' as math;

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
  for (final display in displays) {
    // On Windows the cursor and setBounds use the window's DPI, while the
    // work area uses the monitor's. Stay on the primary launch display when
    // they differ rather than passing coordinates in the wrong units.
    if (windowsScale != null && display.scaleFactor != windowsScale) continue;
    if (display.visiblePosition != null && area(display).contains(cursor)) {
      return area(display);
    }
  }
  return area(primary);
}

Future<void> positionDesktopWindow() async {
  try {
    final screen = screens.screenRetriever;
    final primary = await screen.getPrimaryDisplay();
    final displays = await screen.getAllDisplays();
    final area = desktopWorkArea(
      primary,
      displays,
      await screen.getCursorScreenPoint(),
      windowsScale: Platform.isWindows
          ? windowManager.getDevicePixelRatio()
          : null,
    );
    if (area.isFinite && area.shortestSide > 64) {
      // Set both together so centering never reads the old window size.
      await windowManager.setBounds(initialWindowBounds(area));
    }
  } on Exception catch (error) {
    // Keep the native window usable if the desktop cannot report its displays.
    debugPrint('Could not position the desktop window: $error');
  }
}
