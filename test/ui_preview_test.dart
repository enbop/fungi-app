import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/main_preview.dart';
import 'package:fungi_app/preview/local_session.dart';
import 'package:fungi_app/preview/sample_network.dart';
import 'package:fungi_app/ui/widgets/service_directory.dart';

void main() {
  void compactWindow(WidgetTester tester) {
    tester.view.physicalSize = const Size(680, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('mobile search stays aligned and keeps its touch area', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const FungiPreview());
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    final filter = find.byTooltip('Filter and sort');
    final fill = find.byKey(const ValueKey('search-fill'));
    final rect = t.getRect(fill);
    expect(rect.height, 48);
    expect(t.getSize(field).height, 52);
    expect(rect.center, t.getCenter(field));
    expect(rect.center.dy, t.getCenter(filter).dy);
    for (final edge in [
      rect.topCenter - const Offset(0, 1),
      rect.bottomCenter + const Offset(0, 1),
    ]) {
      await t.tapAt(edge);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isTrue);
      await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      expect(t.testTextInput.isVisible, isFalse);
      expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    }
    await t.tap(field);
    await t.pumpAndSettle();
    t.testTextInput.enterText('grafana');
    await t.pumpAndSettle();
    expect(find.text('Grafana'), findsWidgets);
    expect(t.getRect(fill).height, rect.height);
    await t.tap(find.byTooltip('Clear search'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await t.tap(filter);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, 'Stopped'));
    await t.pumpAndSettle();
    expect(find.text('Grafana'), findsNothing);
    t.view.physicalSize = const Size(320, 640);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    await t.pumpAndSettle();
    expect(t.getSize(fill).height, greaterThan(rect.height));
    expect(t.getCenter(field).dy, t.getCenter(filter).dy);
    expect(t.takeException(), isNull);
  });

  testWidgets('desktop toolbar shares one row and adapts to the detail pane', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const FungiPreview());

    await tester.tap(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text('Home server'),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byType(TextField);
    final statuses = find.widgetWithText(OutlinedButton, 'All');
    final sort = find.widgetWithText(OutlinedButton, 'A–Z');
    expect(tester.getSize(statuses), const Size(96, 40));
    expect(tester.getSize(sort), tester.getSize(statuses));
    final sortRect = tester.getRect(sort);
    expect(find.text('All statuses'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Divider),
      ),
      findsNothing,
    );
    expect(tester.getSize(search).width, lessThanOrEqualTo(360));
    expect(tester.getSize(search).height, tester.getSize(statuses).height);
    expect(
      tester.getCenter(statuses).dy,
      closeTo(tester.getCenter(search).dy, 1),
    );
    expect(
      tester.getCenter(find.text('A–Z')).dy,
      closeTo(tester.getCenter(search).dy, 1),
    );
    await tester.tap(statuses);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Stopped'));
    await tester.pumpAndSettle();
    expect(tester.getRect(sort), sortRect);
    expect(
      tester.getSize(find.widgetWithText(OutlinedButton, 'Stopped')),
      tester.getSize(sort),
    );
    final redis = find.byKey(const ValueKey('remote::demo-home::Redis'));
    final whoami = find.byKey(const ValueKey('remote::demo-home::Whoami'));
    expect(
      find.byKey(const ValueKey('remote::demo-home::Grafana')),
      findsNothing,
    );
    expect(tester.getTopLeft(redis).dy, lessThan(tester.getTopLeft(whoami).dy));
    await tester.tap(find.text('A–Z'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(redis).dy,
      greaterThan(tester.getTopLeft(whoami).dy),
    );

    await tester.tap(redis);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(880, 700);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Filter by status · Stopped'), findsOneWidget);
    expect(find.text('Z–A'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    await tester.enterText(search, 'grafana');
    await tester.pumpAndSettle();
    expect(find.byTooltip('Filter by status · All statuses'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('remote::demo-studio::Grafana')),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'desktop tree indents services and Tab opens the status menu with Enter',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 730);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const FungiPreview());
      final tree = find.byType(ListView);
      double left(String label) => tester
          .getTopLeft(find.descendant(of: tree, matching: find.text(label)))
          .dx;
      await tester.tap(find.byTooltip('Expand Home server'));
      await tester.pumpAndSettle();
      expect(left('Home server'), left('Favorites'));
      expect(left('Grafana'), greaterThan(left('Home server')));
      await tester.tap(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(MenuItemButton, 'Unknown'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNothing);
    },
  );

  testWidgets(
    'desktop controls stay paired at double text size with details open',
    (tester) async {
      tester.view.physicalSize = const Size(880, 760);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const FungiPreview());
      await tester.tap(
        find.byKey(const ValueKey('remote::demo-home::Grafana')),
      );
      await tester.pumpAndSettle();
      final status = find.byTooltip('Filter by status · All statuses');
      final sort = find.byTooltip('Sort names descending');
      expect(tester.getSize(status), const Size.square(40));
      expect(tester.getSize(status), tester.getSize(sort));
      await tester.tap(sort);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sort names ascending'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('cross-device search, simulated connection, back and reset', (
    tester,
  ) async {
    compactWindow(tester);
    await tester.pumpWidget(const FungiPreview());
    await tester.enterText(find.byType(TextField), 'grafana');
    await tester.pumpAndSettle();
    expect(find.text('Grafana'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), 'postgresql@home-server');
    await tester.pumpAndSettle();
    await tester.tap(find.text('PostgreSQL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect & Copy'));
    await tester.pumpAndSettle();
    expect(find.text('127.0.0.1:15432'), findsOneWidget);
    await tester.tap(find.byTooltip('Collapse details'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'postgresql@home-server',
    );
    await tester.tap(find.byTooltip('Preview scenario'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<Scenario>, 'Empty network'),
    );
    await tester.pumpAndSettle();
    expect(find.text('No services in this view'), findsOneWidget);
  });

  testWidgets(
    'shared details use sample actions and preserve favorites across updates',
    (tester) async {
      compactWindow(tester);
      await tester.pumpWidget(const FungiPreview());
      expect(find.byType(ServiceDirectory), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'redis');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Redis'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add to favorites'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove from favorites'), findsOneWidget);
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Stop'));
      await tester.pumpAndSettle();
      expect(find.text('Start'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsNothing);
      expect(find.text('Redis'), findsNothing);
    },
  );

  testWidgets('apply reviews the target and inserts the sample', (
    tester,
  ) async {
    compactWindow(tester);
    await tester.pumpWidget(const FungiPreview());
    await tester.tap(find.text('All services'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home server').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add device or service'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add service'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('already exists'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'cache');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Home server'), findsOneWidget);
    await tester.tap(find.text('Apply to device'));
    await tester.pumpAndSettle();
    expect(find.text('cache@home-server'), findsOneWidget);
  });

  testWidgets('offline preview only disconnects with a healthy local daemon', (
    tester,
  ) async {
    final session = PreviewSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      FungiPreview(scenario: Scenario.offline, session: session),
    );
    await tester.tap(find.text('Archive Share').last);
    await tester.pumpAndSettle();
    final disconnect = find.widgetWithText(TextButton, 'Disconnect');
    expect(disconnect, findsOneWidget);
    session.set(LocalState.offline);
    await tester.pumpAndSettle();
    expect(disconnect, findsNothing);
    session.set(LocalState.online);
    await tester.pumpAndSettle();
    await tester.tap(disconnect);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(disconnect, findsNothing);
    expect(find.text('These details may be out of date.'), findsOneWidget);
  });

  testWidgets('phone device picker, offline detail and back keep scope', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const FungiPreview());
    await tester.tap(find.text('All services'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home server').last);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -460));
    await tester.pumpAndSettle();
    final last = find.text('Whoami');
    final before = tester.getTopLeft(last);
    await tester.tap(last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Collapse details'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(last), before);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 460));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive NAS'));
    await tester.pumpAndSettle();
    expect(find.text('Offline · 3 services'), findsOneWidget);
    expect(find.textContaining('Last known'), findsNothing);
    await tester.tap(find.text('Archive Share'));
    await tester.pumpAndSettle();
    expect(find.text('These details may be out of date.'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Archive NAS'), findsOneWidget);
    expect(find.byTooltip('Offline · Unknown'), findsNWidgets(3));
    await tester.tap(find.text('Archive NAS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All services'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'grafana');
    await tester.pumpAndSettle();
    expect(find.text('Studio Mac'), findsOneWidget);
    expect(find.text('Home server'), findsOneWidget);
  });

  testWidgets(
    'preview resizes the Flutter viewport without losing the open service',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1024);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const PreviewLab());
      Size viewport() =>
          MediaQuery.sizeOf(tester.element(find.byType(FungiPreview)));
      expect(viewport(), const Size(1180, 820));
      await tester.drag(
        find.byKey(const ValueKey('resize-true-false')),
        const Offset(-80, 0),
      );
      await tester.pumpAndSettle();
      expect(viewport().width, lessThan(1180));
      await tester.tap(find.text('PostgreSQL').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect & Copy'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back to services'), findsOneWidget);
      await tester.tap(find.text('Side panel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inline').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsOneWidget);
      expect(find.text('127.0.0.1:15432'), findsOneWidget);
      await tester.tap(find.text('Inline'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Side panel').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back to services'), findsOneWidget);
      await tester.tap(find.text('Phone'));
      await tester.pumpAndSettle();
      expect(viewport(), const Size(390, 844));
      expect(find.text('127.0.0.1:15432'), findsOneWidget);
      expect(find.byTooltip('Collapse details'), findsOneWidget);
      await tester.tap(find.byTooltip('Rotate phone'));
      await tester.pumpAndSettle();
      expect(viewport(), const Size(844, 390));
      await tester.tap(find.text('Full screen'));
      await tester.pumpAndSettle();
      expect(viewport(), const Size(1440, 1024));
      await tester.tap(find.byTooltip('Exit full screen'));
      await tester.pumpAndSettle();
      expect(viewport(), const Size(844, 390));
      await tester.tap(find.byTooltip('Reset scenario'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsNothing);
      expect(find.text('All services'), findsOneWidget);
    },
  );

  testWidgets(
    'phone-sized hosts can open the lab and choose an empty network',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const PreviewLab());
      await tester.tap(find.byTooltip('Exit full screen'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Phone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo network'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty network').last);
      await tester.pumpAndSettle();
      expect(find.text('No services in this view'), findsOneWidget);
    },
  );
}
