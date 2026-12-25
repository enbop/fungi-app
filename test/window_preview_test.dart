import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/main_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final f in ['Roboto', 'MaterialIcons']) {
      final font = FontLoader(f);
      if (f == 'Roboto') {
        font.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        font.addFont(rootBundle.load('assets/fonts/Roboto-Medium.ttf'));
      } else {
        font.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      }
      await font.load();
    }
  });
  const capture = ValueKey('lab');
  Finder key(String k) => find.byKey(ValueKey(k));
  Finder menu(String label) => find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is CheckedPopupMenuItem,
        ),
      )
      .last;

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (!Platform.environment.containsKey('DESIGN_SHOTS')) return;
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(capture));
    await t.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${Platform.environment["DESIGN_SHOTS"]}/$name.png',
      ).writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> hoverName(WidgetTester t, String id, String scene) async {
    final row = key(id);
    final rect = t.getRect(row);
    final name = find.descendant(
      of: row,
      matching: find.text(id.split('::').last),
    );
    final pointer = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await pointer.addPointer(location: const Offset(1, 1));
    try {
      await pointer.moveTo(t.getCenter(name));
      await t.pumpAndSettle();
      expect(t.getRect(row), rect);
      expect(key('details-$id'), findsOneWidget);
      await shot(t, '$scene-Hover');
      await pointer.moveTo(const Offset(1, 1));
      await t.pumpAndSettle();
      expect(t.getRect(row), rect);
      expect(key('details-$id'), findsOneWidget);
      await shot(t, '$scene-Leave');
    } finally {
      await pointer.removePointer();
    }
  }

  for (final size in [
    const Size(1200, 820),
    const Size(390, 844),
    const Size(320, 568),
  ]) {
    final width = size.width.toInt();
    testWidgets(
      'detail actions fit their labels and preserve targets at $width',
      (t) async {
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: FungiPreview(desktopFrame: width >= 880),
          ),
        );
        await t.pumpAndSettle();
        if (width < 880) {
          await t.runAsync(
            () => precacheImage(
              const AssetImage('assets/images/logo.png'),
              t.element(find.byType(Scaffold).first),
            ),
          );
          await t.pumpAndSettle();
        }
        Future<void> check(String label, String scene) async {
          final button = find.widgetWithText(FilledButton, label);
          expect(button.hitTestable(), findsOneWidget);
          expect(t.widget<FilledButton>(button).onPressed, isNotNull);
          final bounds = t.getSize(button);
          expect(bounds.height, greaterThanOrEqualTo(48));
          expect(bounds.width, lessThan(200));
          expect(t.takeException(), isNull);
          await shot(t, 'Fungi-v11-$width-$scene');
        }

        await tap(t, key('remote::demo-home::Grafana'));
        await check('Open', 'Web');
        if (width >= 880) {
          expect(
            t.getTopLeft(find.byTooltip('Back to services')).dy,
            lessThan(110),
          );
        }
        await tap(t, key('remote::demo-home::PostgreSQL'));
        await check('Connect & Copy', 'TCP');
        await tap(t, find.text('Connect & Copy'));
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        await check('Copy address', 'Connected');
        await hoverName(
          t,
          'remote::demo-home::PostgreSQL',
          'Fungi-v11-$width-Connected',
        );
        expect(find.text('127.0.0.1:15432'), findsOneWidget);
        expect(find.text('Disconnect'), findsOneWidget);
        await tap(t, key('remote::demo-home::PostgreSQL'));
        await tap(t, key('local::Sandbox API'));
        await check('Start', 'Stopped');
      },
    );
  }
  testWidgets(
    'inline actions stay above the next service during dark mode hover',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        const RepaintBoundary(
          key: capture,
          child: FungiPreview(themeMode: ThemeMode.dark),
        ),
      );
      await t.runAsync(
        () => precacheImage(
          const AssetImage('assets/images/logo.png'),
          t.element(find.byType(Scaffold).first),
        ),
      );
      await t.pumpAndSettle();
      const id = 'remote::demo-home::Grafana';
      final shortcut = key('quick-$id');
      final before = t.getCenter(shortcut);
      await tap(t, key(id));
      expect(t.getCenter(shortcut), before);
      final details = key('details-$id');
      expect(
        find.descendant(of: details, matching: find.byType(Divider)),
        findsNothing,
      );
      final next = key('remote::demo-home::PostgreSQL');
      expect(next.hitTestable(), findsOneWidget);
      final remove = find.widgetWithText(TextButton, 'Remove');
      expect(remove.hitTestable(), findsOneWidget);
      expect(
        t.getTopLeft(next).dy - t.getBottomLeft(remove).dy,
        greaterThanOrEqualTo(12),
      );
      await shot(t, 'Fungi-v11-390-Dark');
      await hoverName(t, id, 'Fungi-v11-390-Dark');
      await tap(t, next);
      expect(details, findsNothing);
      expect(find.text('Connect & Copy'), findsOneWidget);
    },
  );

  Future<void> open(WidgetTester t, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      const RepaintBoundary(key: capture, child: PreviewLab()),
    );
    await t.pumpAndSettle();
  }

  testWidgets('platform chrome and design do not replace the directory', (
    t,
  ) async {
    await open(t, const Size(1440, 960));
    await t.runAsync(
      () => precacheImage(
        const AssetImage('assets/images/logo.png'),
        t.element(find.byType(Scaffold).first),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Fungi'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(
      t.getCenter(find.text('All services').last).dy,
      closeTo(t.getCenter(find.byTooltip('Settings')).dy, 1),
    );
    await shot(t, 'mac');
    await tap(t, key('local-compact-status'));
    expect(find.text('Device ID'), findsOneWidget);
    await tap(t, find.byTooltip('Close'));
    await t.enterText(find.byType(TextField), 'postgres');
    await t.pumpAndSettle();
    await tap(t, find.text('PostgreSQL').last);
    await tap(t, find.text('Connect & Copy'));
    await tap(t, key('design-A'));
    await tap(t, find.byTooltip('Desktop platform'));
    await tap(t, menu('Windows'));
    expect(key('chrome-windows'), findsOneWidget);
    expect(key('local-compact-status'), findsNothing);
    expect(find.text('127.0.0.1:15432'), findsOneWidget);
    expect(find.text('Fungi'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(
      find.descendant(of: key('chrome-windows'), matching: find.byType(Image)),
      findsOneWidget,
    );
    await shot(t, 'windows');
    await tap(t, find.byTooltip('Minimize preview window'));
    await tap(t, find.text('Restore preview'));
    await tap(t, find.byTooltip('Maximize preview window'));
    await tap(t, find.byTooltip('Restore preview window'));
    await tap(t, find.byTooltip('Close preview window'));
    await tap(t, find.text('Reopen preview'));
    expect(find.text('127.0.0.1:15432'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await t.pumpAndSettle();
    await tap(t, key('design-C'));
    await tap(t, find.byTooltip('Desktop platform'));
    await tap(t, menu('Linux · GNOME'));
    await tap(t, find.byTooltip('Simulate local daemon'));
    await tap(t, menu('External daemon'));
    await tap(t, find.byTooltip('Use dark theme'));
    expect(key('chrome-linux'), findsOneWidget);
    expect(find.text('Fungi'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await shot(t, 'linux');
    await tap(t, key('local-tree-status'));
    expect(find.text('Managed outside Fungi'), findsOneWidget);
    await tap(t, find.byTooltip('Close'));
    await tap(t, find.byTooltip('Phone'));
    expect(key('chrome-linux'), findsNothing);
    expect(find.text('Fungi'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(
      t.getCenter(find.byType(Image)).dy,
      closeTo(t.getCenter(find.byTooltip('Settings')).dy, 1),
    );
    await tap(t, find.text('All services'));
    expect(key('local-tree-status'), findsOneWidget);
    await tap(t, find.text('This device').last);
    await shot(t, 'mobile');
  });
  testWidgets('all variants expose offline retry, diagnostics and settings', (
    t,
  ) async {
    await open(t, const Size(1280, 800));
    for (final variant in ['A', 'B', 'C']) {
      await tap(t, key('design-$variant'));
      await tap(t, find.byTooltip('Simulate local daemon'));
      await tap(t, menu('Offline'));
      expect(find.text('Retry'), findsOneWidget);
      if (variant == 'B') await shot(t, 'offline');
      await tap(t, find.text('Retry'));
      await t.pump(const Duration(milliseconds: 800));
      await t.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
      await tap(t, find.byTooltip('Settings'));
      expect(find.text('Trusted devices'), findsOneWidget);
      expect(find.text('Documentation'), findsOneWidget);
      await tap(t, find.text('Advanced'));
      await tap(t, find.text('Network diagnostics'));
      expect(find.text('Private IP'), findsOneWidget);
      await tap(t, find.byTooltip('Close'));
    }
  });
  testWidgets(
    'narrow desktop keeps branding in chrome and documentation in Settings',
    (t) async {
      await open(t, const Size(620, 800));
      expect(key('chrome-mac'), findsOneWidget);
      expect(find.text('Fungi'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.text('All services'), findsOneWidget);
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = t.binding.defaultBinaryMessenger;
      final urls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'launch') urls.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tap(t, find.byTooltip('Settings'));
      await tap(
        t,
        find.widgetWithText(PopupMenuItem<VoidCallback>, 'Documentation'),
      );
      expect(urls, ['https://fungi.rs/docs/intro']);
      expect(find.text('All services'), findsOneWidget);
    },
  );

  testWidgets('narrow hosts and status layouts', (t) async {
    await open(t, const Size(320, 640));
    await shot(t, 'narrow');
    await tap(t, find.byTooltip('Exit full screen'));
    await tap(t, find.byTooltip('Phone'));
    for (final w in [
      320,
      360,
      390,
      430,
      520,
      640,
      680,
      750,
      839,
      840,
      1024,
      1100,
      1190,
      1260,
    ]) {
      t.view.physicalSize = Size(w.toDouble(), 780);
      await t.pumpAndSettle();
      if (w == 390) await shot(t, 'small');
    }
  });
}
