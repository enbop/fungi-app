import 'package:flutter/services.dart';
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

  testWidgets(
    'macOS converts the selected AppKit work area to primary-relative points',
    (tester) async {
      const desktop = MethodChannel('fungi_app/desktop_window');
      const window = MethodChannel('window_manager');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.leanflutter.plugins/screen_retriever'),
        (call) async => fail('macOS must use one AppKit screen snapshot'),
      );
      Map<String, double>? work;
      final bounds = <Rect>[];
      messenger.setMockMethodCallHandler(desktop, (call) async {
        expect(call.method, 'getLaunchWorkArea');
        return work;
      });
      messenger.setMockMethodCallHandler(window, (call) async {
        expect(call.method, 'setBounds');
        final args = call.arguments;
        bounds.add(
          Rect.fromLTWH(args['x'], args['y'], args['width'], args['height']),
        );
        return null;
      });

      // AppKit uses points, even when the displays have different backing scales.
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final scale in [1.0, 2.0]) {
        tester.view.devicePixelRatio = scale;
        for (final (left, top, width, height, center) in const [
          // A 900-point display below the primary, with a 24-point menu
          // bar and a 40-point bottom Dock.
          (0.0, -24.0, 1600.0, 836.0, Offset(800, 1342)),
          (0.0, 1776.0, 1600.0, 836.0, Offset(800, -458)),
          // A left-hand display with its Dock on the outer edge.
          (-1560.0, 876.0, 1560.0, 876.0, Offset(-780, 462)),
          (1600.0, 876.0, 1600.0, 876.0, Offset(2400, 462)),
          (0.0, 876.0, 1600.0, 836.0, Offset(800, 442)),
        ]) {
          work = {
            'primaryHeight': 900,
            'minX': left,
            'maxY': top,
            'width': width,
            'height': height,
          };
          await positionDesktopWindow();
          expect(
            bounds.single,
            Rect.fromCenter(center: center, width: 1112, height: 720),
          );
          bounds.clear();
        }
      }

      // An unavailable screen must leave the native window alone.
      work = null;
      await positionDesktopWindow();
      expect(bounds, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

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

  Display screen(String id, Rect work, Size size, {double scale = 1}) =>
      Display(
        id: id,
        size: size,
        visiblePosition: work.topLeft,
        visibleSize: work.size,
        scaleFactor: scale,
      );

  const mainArea = Rect.fromLTWH(0, 0, 1600, 860);
  final primary = screen('primary', mainArea, const Size(1600, 900));
  const full = Size(1280, 800);

  for (final (edge, work, cursor) in const [
    ('bottom', Rect.fromLTWH(1600, 0, 1280, 760), Offset(2200, 780)),
    ('right', Rect.fromLTWH(-1280, 0, 1240, 800), Offset(-20, 400)),
    ('top', Rect.fromLTWH(0, 940, 1280, 760), Offset(640, 920)),
    ('left', Rect.fromLTWH(1640, 0, 1240, 800), Offset(1620, 400)),
  ]) {
    test('launch from a secondary $edge taskbar uses its work area', () {
      for (final windows in [false, true]) {
        // Windows measures size from the work origin, omitting top/left insets.
        final omitted = windows && (edge == 'left' || edge == 'top');
        final secondary = screen('secondary', work, omitted ? work.size : full);
        final area = desktopWorkArea(
          primary,
          [primary, secondary],
          cursor,
          windowsScale: windows ? 1 : null,
        );
        expect(area, work);
        expect(initialWindowBounds(area).center, work.center);
      }
    });
  }

  test('negative coordinates and shared edges respect screen bounds', () {
    const work = Rect.fromLTWH(-1280, 0, 1240, 800);
    final left = screen('left', work, full);
    for (final displays in [
      [primary, left],
      [left, primary],
    ]) {
      for (final scale in [null, 1.0]) {
        Rect select(double x, double y) => desktopWorkArea(
          primary,
          displays,
          Offset(x, y),
          windowsScale: scale,
        );
        expect(select(-40, 200), work);
        expect(select(-1, 200), work);
        expect(select(0, 200), mainArea);
        expect(select(400, 880), mainArea);
        expect(select(-5000, 0), mainArea);
        expect(select(-200, -5000), mainArea);
      }
    }
  });

  test('a known Windows taskbar beats a nearer estimated inset', () {
    const work = Rect.fromLTWH(1600, 0, 1240, 800);
    const next = Rect.fromLTWH(2880, 0, 1280, 800);
    final right = screen('right', work, full);
    final other = screen('other', next, full);
    for (final displays in [
      [primary, right, other],
      [other, right, primary],
    ]) {
      Rect select(double x) =>
          desktopWorkArea(primary, displays, Offset(x, 400), windowsScale: 1);
      expect(select(2879), work);
      expect(select(2880), next);
    }
  });

  test('choose the closest possible work area and fall back on ties', () {
    const work = Rect.fromLTWH(1600, 0, 940, 800);
    const size = Size(1000, 800);
    final right = screen('right', work, size);
    final other = screen('other', work.shift(const Offset(1000, 0)), size);
    for (final displays in [
      [primary, right, other],
      [other, right, primary],
    ]) {
      Rect select(double x) =>
          desktopWorkArea(primary, displays, Offset(x, 200));
      expect(select(2570), mainArea);
      expect(select(2550), work);
    }
  });

  test('unknown geometry and incompatible scales disable estimates', () {
    const work = Rect.fromLTWH(1600, 0, 1280, 760);
    const cursor = Offset(1800, 780);
    final secondary = screen('secondary', work, full);
    for (final unknown in [
      const Display(id: 'unknown', size: full, scaleFactor: 1),
      screen('invalid', work, Size.zero),
      screen('different', work, full, scale: 2),
    ]) {
      expect(
        desktopWorkArea(primary, [primary, unknown], cursor, windowsScale: 1),
        mainArea,
      );
      expect(
        desktopWorkArea(
          primary,
          [primary, secondary, unknown],
          cursor,
          windowsScale: 1,
        ),
        mainArea,
      );
    }
    expect(
      desktopWorkArea(primary, [
        primary,
        secondary,
      ], const Offset(double.nan, 0)),
      mainArea,
    );
  });
}
