import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/app/desktop_window.dart';
import 'package:fungi_app/ui/widgets/directory_layout.dart';
import 'package:screen_retriever/screen_retriever.dart' show Display;

void main() {
  test('the initial window fits the active desktop work area', () {
    const desktop = Rect.fromLTWH(0, 24, 1440, 876);
    final frame = initialWindowBounds(desktop);
    expect(frame.center, desktop.center);
    expect(frame.size, const Size(1112, 720));
    expect(DirectoryLayout.showsDetailsPane(frame.size), isTrue);
    const small = Rect.fromLTWH(-800, 40, 800, 560);
    final fitted = initialWindowBounds(small);
    expect(fitted.center, small.center);
    expect(small.contains(fitted.topLeft), isTrue);
    expect(small.contains(fitted.bottomRight), isTrue);
    expect(DirectoryLayout.showsSidebar(fitted.size), isTrue);
    expect(DirectoryLayout.showsDetailsPane(fitted.size), isFalse);
  });

  test(
    'mixed-DPI Windows displays keep the window in its launch coordinates',
    () {
      const primary = Display(
        id: 'primary',
        size: Size(1920, 1080),
        visibleSize: Size(1920, 1040),
        visiblePosition: Offset.zero,
        scaleFactor: 2,
      );
      const left = Display(
        id: 'left',
        size: Size(1920, 1080),
        visiblePosition: Offset(-1920, 0),
        scaleFactor: 1,
      );
      const cursor = Offset(-600, 100);
      const monitors = [primary, left];
      expect(
        desktopWorkArea(primary, monitors, cursor, windowsScale: 2),
        const Rect.fromLTWH(0, 0, 1920, 1040),
      );
      expect(
        desktopWorkArea(primary, monitors, cursor),
        const Rect.fromLTWH(-1920, 0, 1920, 1080),
      );
    },
  );
}
