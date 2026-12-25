import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/main_preview.dart';
import 'package:fungi_app/ui/widgets/service_directory.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';

void main() {
  Future<void> phone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const FungiPreview());
    await tester.pumpAndSettle();
  }

  const pg = 'remote::demo-home::PostgreSQL';
  Finder keyed(String value) => find.byKey(ValueKey(value));

  testWidgets('long endpoints wrap and Web actions remain distinct', (t) async {
    t.view.physicalSize = const Size(320, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const device = DirectoryDevice('Here', 'host', 'me', isLocal: true);
    const url =
        'http://127.0.0.1:9080/some/very/long/service/address/with/a/query?show=abcdefghij';
    Future<void> render(String state, List<DirectoryAddress> endpoints) async {
      final running = state == 'Running';
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 800),
              textScaler: TextScaler.linear(1.35),
            ),
            child: ServiceDirectory(
              devices: const [device],
              onApply: (_) async => null,
              services: [
                DirectoryService(
                  device: device,
                  name: 'Demo',
                  reference: 'Demo',
                  kind: 'Web',
                  running: running,
                  state: state,
                  onOpen: running ? () {} : null,
                  onStart: running ? null : () {},
                  addresses: endpoints,
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    const first = (label: 'Local URL', value: url);
    await render('Running', [first]);
    await t.tap(keyed('local::Demo'));
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('Copy address'), findsOneWidget);
    expect(
      t.getTopLeft(find.text('Copy address')).dy,
      greaterThan(t.getTopLeft(find.text('Open')).dy),
    );
    await render('Running', [
      first,
      (label: 'Admin', value: 'http://localhost:9081/'),
    ]);
    expect(find.byTooltip('Copy address · Local URL'), findsOneWidget);
    expect(find.byTooltip('Copy address · Admin'), findsOneWidget);
    expect(find.text('Copy address'), findsNothing);
    await render('Starting', []);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Starting'))
          .onPressed,
      isNull,
    );
    await render('Unknown', []);
    expect(find.text('Running'), findsNothing);
    expect(find.text('Unknown'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Start'))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'favorites are pinned once, collapsible, and searched even when hidden',
    (tester) async {
      await phone(tester);
      expect(find.text('All services'), findsOneWidget);
      expect(find.text('Running'), findsNothing);
      expect(
        tester.getTopLeft(keyed(pg)).dy,
        lessThan(tester.getTopLeft(find.text('Other services')).dy),
      );
      await tester.tap(keyed('pinned-services'));
      await tester.pumpAndSettle();
      expect(keyed(pg), findsNothing);
      expect(find.text('API Gateway'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'postgres');
      await tester.pumpAndSettle();
      expect(keyed(pg), findsOneWidget);
      expect(keyed('pinned-services'), findsNothing);
      expect(find.text('Other services'), findsNothing);
    },
  );

  testWidgets('round actions connect then copy without opening the row', (
    tester,
  ) async {
    final copies = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add(call.arguments['text'] as String);
        }
        return null;
      },
    );
    await phone(tester);
    final quick = keyed('quick-$pg');
    final size = tester.getSize(quick);
    expect(size.width, size.height);
    expect(size.width, greaterThanOrEqualTo(48));
    expect(tester.getSize(keyed('quick-local::Sandbox API')), size);
    expect(tester.getSize(keyed('quick-remote::demo-home::Grafana')), size);
    expect(
      find.byTooltip('Connect and copy address · PostgreSQL · Home server'),
      findsOneWidget,
    );
    await tester.tap(quick);
    await tester.pumpAndSettle();
    expect(copies, ['127.0.0.1:15432']);
    expect(
      find.byTooltip('Copy local address · PostgreSQL · Home server'),
      findsOneWidget,
    );
    await tester.tap(quick);
    await tester.pumpAndSettle();
    expect(copies, ['127.0.0.1:15432', '127.0.0.1:15432']);
    expect(keyed('details-$pg'), findsNothing);
  });

  testWidgets(
    'phone expands one row in place, keeps search, and reveals bottom actions',
    (tester) async {
      await phone(tester);
      final original = tester.getTopLeft(keyed(pg));
      await tester.tap(keyed(pg));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(keyed(pg)), original);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Connect & Copy'), findsOneWidget);
      await tester.tap(find.text('API Gateway'));
      await tester.pumpAndSettle();
      expect(keyed('details-$pg'), findsNothing);
      expect(find.byTooltip('Collapse details'), findsOneWidget);
      expect(find.text('Open').hitTestable(), findsOneWidget);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      await tester.tap(find.text('API Gateway'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsNothing);
      await tester.tap(find.text('Design Preview'));
      await tester.pumpAndSettle();
      expect(find.text('Remove').hitTestable(), findsOneWidget);
      expect(find.text('Design Preview').hitTestable(), findsOneWidget);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
    },
  );

  testWidgets('rapid removal cannot open the next service', (tester) async {
    await phone(tester);
    await tester.tap(keyed(pg));
    await tester.pumpAndSettle();
    for (final button in [
      find.widgetWithText(TextButton, 'Remove'),
      find.widgetWithText(FilledButton, 'Remove'),
    ]) {
      final position = tester.getCenter(button);
      await tester.tapAt(position);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      await tester.tapAt(position);
      await tester.pumpAndSettle();
    }
    expect(keyed(pg), findsNothing);
    expect(find.text('API Gateway'), findsOneWidget);
    expect(find.byTooltip('Collapse details'), findsNothing);
  });

  test(
    'remote configured ports cannot be copied as local forwarded addresses',
    () {
      DirectoryService entry({
        bool online = true,
        bool connected = false,
        int count = 1,
      }) => DirectoryService(
        device: DirectoryDevice('Home', 'home', 'id', online: online),
        name: 'db',
        reference: 'db@home',
        kind: 'TCP',
        running: true,
        addresses: List.generate(
          count,
          (i) => (label: 'Local', value: 'localhost:${5432 + i}'),
        ),
        onDisconnect: connected ? () {} : null,
      );
      expect(entry().quickAction, isNull);
      expect(entry(online: false, connected: true).quickAction, isNull);
      expect(entry(connected: true).quickAction, ServiceQuickAction.copy);
      expect(
        entry(connected: true, count: 2).quickAction,
        ServiceQuickAction.addresses,
      );
    },
  );
}
