import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/models/daemon_models.dart';
import 'package:fungi_app/main.dart';
import 'package:fungi_app/ui/widgets/home_shell.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pb.dart';
import 'package:fungi_app/ui/pages/home/dashboard_page.dart';
import 'package:fungi_app/ui/widgets/directory_layout.dart';
import 'package:fungi_app/ui/widgets/service_directory.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';

import 'test_storage.dart';

class _TestController extends FungiController {
  // Do not start the native daemon or desktop services under flutter_test.
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<List<RecipeSummary>> listServiceRecipes({
    bool refresh = false,
  }) async => [RecipeSummary(id: 'sample', name: 'Sample')];

  @override
  Future<RecipeDetail> getServiceRecipeDetail({
    required String recipeId,
    bool refresh = false,
  }) async => RecipeDetail(
    summary: RecipeSummary(id: recipeId, name: 'Sample'),
  );

  int generation = 0;
  @override
  Object get sessionKey => (generation, super.sessionKey);

  int retries = 0;
  int remoteRefreshes = 0;
  final retryTargets = <String?>[];
  VoidCallback? retryOutcome;
  int localRefreshes = 0;
  final refreshDone = Completer<void>();

  @override
  Future<void> refreshLocalServicesData() async {
    localRefreshes++;
  }

  @override
  Future<void> retryRemoteServices({String? peerId}) async {
    remoteRefreshes++;
    retryTargets.add(peerId);
    if (retryOutcome != null) {
      retryOutcome!();
      return;
    }
    await refreshDone.future;
    peerDeviceServices['second'] = [
      LocalServiceView.fromJson({'name': 'new-service', 'running': true}),
    ];
  }

  @override
  Future<void> retryConnection() async {
    retries++;
    daemonConnectionState.value = DaemonConnectionState.connected;
  }

  String? connected;
  final waits = <String, Completer<int?>>{};
  int? verifiedPort;
  int grants = 0;

  @override
  Future<void> addTrustedDevice(DeviceInfo peerInfo) async {
    grants++;
  }

  void forward(String peer, int? port) {
    final current = peerRemoteServices[peer]!.single;
    peerRemoteServices[peer] = [
      current.withAccess([
        if (port != null)
          ServiceAccessEndpointView(
            name: 'main',
            localHost: '127.0.0.1',
            localPort: port,
            protocol: 'tcp',
          ),
      ]),
    ];
  }

  @override
  Future<bool> confirmAccessForCopy(String peerId, String name) async {
    if (verifiedPort == null) return false;
    forward(peerId, verifiedPort);
    return true;
  }

  final detached = <String>[];
  @override
  Future<void> detachRemoteServiceAccess({
    required String peerId,
    required String serviceName,
  }) async {
    detached.add('$peerId::$serviceName');
    forward(peerId, null);
  }

  final removed = <String>[];
  final removal = Completer<void>();
  int connectionCount = 0;
  Completer<void>? connecting;

  @override
  Future<void> updateTrustedDevices() async {}

  @override
  Future<void> removeRemoteService({
    required String peerId,
    required String serviceName,
  }) async {
    removed.add('$peerId::$serviceName');
    await removal.future;
    peerDeviceServices[peerId] = [];
    peerRemoteServices[peerId] = [];
  }

  @override
  Future<void> attachRemoteServiceAccess({
    required String peerId,
    required String serviceName,
  }) async {
    connected = '$peerId::$serviceName';
    connectionCount++;
    await connecting?.future;
    if (waits.containsKey(peerId)) forward(peerId, await waits[peerId]!.future);
  }
}

void main() {
  setUpAll(() => setUpTestStorage('fungi-dashboard'));

  testWidgets(
    'dashboard joins snapshots per peer and rebinds selected actions',
    (tester) async {
      final controller = _TestController();
      controller.daemonConnectionState.value = DaemonConnectionState.connected;
      Get.put<FungiController>(controller);
      addTearDown(Get.reset);
      final service = LocalServiceView.fromJson({
        'name': 'cache',
        'running': true,
      });
      final advertised = RemoteServiceListEntryView.fromJson({
        'service_name': 'cache',
        'running': true,
        'remote_endpoints': [
          {'protocol': 'tcp'},
        ],
      });
      // Same service name and device aliases. Only the second device has a
      // managed inventory, and only that entry should expose Stop and Remove.
      controller.localServices.add(service);
      for (final id in ['first', 'second']) {
        controller.addressBook.add(DeviceInfo(peerId: id, name: 'Home'));
        controller.peerConnections[id] = [ConnectionSnapshot()];
        controller.peerRemoteServices[id] = [advertised];
      }
      controller.peerDeviceServices['second'] = [service];
      await tester.pumpWidget(const MaterialApp(home: DashboardPage()));
      await tester.pumpAndSettle();
      final directory = find.byType(ServiceDirectory);
      expect(tester.widget<ServiceDirectory>(directory).services, hasLength(3));
      expect(find.text('cache'), findsNWidgets(3));
      for (final peer in ['first', 'second']) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('remote::$peer::cache')),
            matching: find.text('Home · $peer'),
          ),
          findsOneWidget,
        );
      }
      await tester.tap(find.byKey(const ValueKey('remote::second::cache')));
      await tester.pumpAndSettle();
      expect(find.text('Stop').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Connect & Copy'));
      expect(controller.connected, 'second::cache');
      controller.addressBook[1] = DeviceInfo(peerId: 'second', name: 'Office');
      controller.remoteServicePendingActions['second::cache'] = 'stop';
      await tester.pumpAndSettle();
      expect(find.text('cache@Office'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Connect & Copy'),
            )
            .onPressed,
        isNull,
      );
      controller.remoteServicePendingActions.clear();
      controller.peerDeviceServices['second'] = [];
      await tester.pumpAndSettle();
      expect(find.text('Stop'), findsNothing);
      expect(find.text('Remove'), findsNothing);
      expect(find.text('Connect & Copy'), findsOneWidget);
      controller.peerRemoteServices['second'] = [];
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsNothing);
      expect(find.text('cache').hitTestable(), findsNWidgets(2));
    },
  );

  Future<_TestController> home(WidgetTester tester, double width) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 850);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = _TestController();
    c.daemonConnectionState.value = DaemonConnectionState.connected;
    c.hostname.value = 'laptop' * 20;
    c.peerId.value = 'long-device-id' * 4;
    c.addressBook.add(DeviceInfo(peerId: 'second', name: 'Home'));
    c.peerConnections['second'] = [ConnectionSnapshot()];
    c.peerDeviceServices['second'] = [
      LocalServiceView.fromJson({'name': 'cache', 'running': true}),
    ];
    c.peerRemoteServices['second'] = [
      RemoteServiceListEntryView.fromJson({
        'service_name': 'cache',
        'running': true,
        'remote_endpoints': [
          {'protocol': 'tcp'},
        ],
      }),
    ];
    c.localServices.add(
      LocalServiceView.fromJson({'name': 'next', 'running': true}),
    );
    Get.put<FungiController>(c);
    addTearDown(Get.reset);
    await tester.pumpWidget(const FungiApp());
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  const id = 'remote::second::cache';
  final row = find.byKey(const ValueKey(id));
  testWidgets('pull on an empty list refreshes the directory once', (t) async {
    final c = await home(t, 390);
    c.peerRemoteServices.clear();
    c.peerDeviceServices.clear();
    c.localServices.clear();
    await t.pumpAndSettle();
    await t.drag(find.byType(CustomScrollView), const Offset(0, 520));
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    expect(c.remoteRefreshes, 1);
    await t.tap(find.byTooltip('Refresh services'));
    await t.pump();
    expect(c.remoteRefreshes, 1);
    expect(c.localRefreshes, 1);
    c.refreshDone.complete();
    await t.pumpAndSettle();
    expect(find.text('new-service'), findsOneWidget);
  });

  testWidgets('disconnected peers stay local to their device status', (
    t,
  ) async {
    final c = await home(t, 1200);
    c.peerConnections.clear();
    c.peerDeviceServicesErrors['second'] = 'unreachable';
    c.checkingConnections.value = true;
    await t.pump();
    expect(find.text('Checking…'), findsWidgets);
    expect(find.text('Offline'), findsNothing);
    c.checkingConnections.value = false;
    await t.pumpAndSettle();
    expect(find.text('Offline'), findsWidgets);
    expect(find.text('Retry remote'), findsNothing);
    expect(row, findsOneWidget);

    c.peerConnections['second'] = [ConnectionSnapshot()];
    await t.pumpAndSettle();
    expect(find.text('Retry remote'), findsNothing);
    expect(find.text('Home · Refresh failed'), findsOneWidget);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.text('Retry remote'), findsOneWidget);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, 'Stop')).onPressed,
      isNull,
    );
    c.nodeManagementLoading.value = true;
    await t.pump();
    final retry = find.widgetWithText(TextButton, 'Retry remote');
    expect(t.widget<TextButton>(retry).onPressed, isNull);
    c.nodeManagementError.value = 'Could not check connections.';
    c.peerDeviceServicesErrors.clear();
    c.nodeManagementLoading.value = false;
    await t.pumpAndSettle();
    expect(find.text('Unknown'), findsWidgets);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, 'Stop')).onPressed,
      isNull,
    );
    c.nodeManagementLoading.value = true;
    await t.pump();
    expect(t.widget<TextButton>(retry).onPressed, isNull);
    c.nodeManagementError.value = '';
    c.nodeManagementLoading.value = false;
    await t.pumpAndSettle();
    expect(find.text('Retry remote'), findsNothing);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, 'Stop')).onPressed,
      isNotNull,
    );
  });

  for (final width in [390.0, 1200.0]) {
    testWidgets('one local retry in a single-device directory at $width', (
      t,
    ) async {
      final c = await home(t, width);
      c.addressBook.clear();
      c.localServicesError.value = 'read failed';
      await t.pumpAndSettle();
      await tap(t, find.byKey(const ValueKey('local::next')));
      final retry = find.text('Retry local');
      expect(retry, findsOneWidget);
      await tap(t, retry);
      expect(c.localRefreshes, 1);
      expect(c.remoteRefreshes, 0);
      c.localServicesError.value = '';
      await t.pumpAndSettle();
      expect(retry, findsNothing);
    });

    testWidgets('mixed peer failures and targeted retries at $width', (
      t,
    ) async {
      final c = await home(t, width);
      c.addressBook.addAll([
        DeviceInfo(peerId: 'other', name: 'Office'),
        DeviceInfo(peerId: 'cold', name: 'Archive'),
      ]);
      c.peerConnections['other'] = [ConnectionSnapshot()];
      for (final peer in ['other', 'cold']) {
        c.peerDeviceServices[peer] = [
          LocalServiceView.fromJson({'name': 'files-$peer', 'running': true}),
        ];
      }
      c.peerDeviceServicesErrors['second'] = 'timeout';
      c.peerDeviceServicesErrors['cold'] = 'timeout';
      await t.pumpAndSettle();
      final retry = find.text('Retry remote');
      final homeBranch = find.byKey(const ValueKey('branch-remote::second'));
      final offlineCaption = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text(width < 880 ? 'Offline · 1 service' : 'Offline'),
      );
      Future<void> checkPanel(String status) async {
        await tap(t, find.byTooltip('Device details'));
        expect(find.textContaining('$status · 1 service ·'), findsOneWidget);
        expect(find.textContaining('Last known'), findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }

      expect(find.text('Archive · Offline'), findsOneWidget);
      expect(find.text('Home · Refresh failed'), findsOneWidget);
      expect(find.textContaining('Last known'), findsNothing);
      expect(retry, findsNothing);
      await tap(t, find.byKey(const ValueKey('remote::cold::files-cold')));
      expect(find.text('These details may be out of date.'), findsOneWidget);
      expect(retry, findsNothing);
      await tap(t, find.byKey(const ValueKey('remote::other::files-other')));
      expect(find.textContaining('Last known'), findsNothing);
      expect(retry, findsNothing);
      if (width < 880) {
        await tap(t, find.text('All services'));
        await tap(t, find.text('Archive'));
        expect(offlineCaption, findsOneWidget);
        await checkPanel('Offline');
        expect(retry, findsNothing);
        await tap(t, find.text('Archive'));
        await tap(t, find.text('Home'));
      } else {
        await tap(t, find.byKey(const ValueKey('branch-remote::cold')));
        expect(offlineCaption, findsOneWidget);
        await checkPanel('Offline');
        expect(retry, findsNothing);
        await tap(t, homeBranch);
      }
      expect(retry, findsOneWidget);
      expect(find.textContaining('Last known'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.text('Refresh failed'),
        ),
        findsOneWidget,
      );
      await checkPanel('Refresh failed');
      await tap(t, row);
      expect(find.text('These details may be out of date.'), findsOneWidget);
      expect(retry, findsOneWidget);
      await tap(t, row);
      c.retryOutcome = () =>
          c.peerDeviceServicesErrors['second'] = 'timeout again';
      await tap(t, retry);
      expect(retry, findsOneWidget);
      expect(row, findsOneWidget);
      expect(offlineCaption, findsNothing);
      c.retryOutcome = () => c.peerConnections.remove('second');
      await tap(t, retry);
      expect(retry, findsNothing);
      expect(offlineCaption, findsOneWidget);
      expect(find.textContaining('Last known'), findsNothing);
      expect(row, findsOneWidget);
      expect(c.retryTargets, ['second', 'second']);
      expect(c.localRefreshes, 0);
      c.peerConnections['second'] = [ConnectionSnapshot()];
      await t.pumpAndSettle();
      c.retryOutcome = () => c.peerDeviceServicesErrors.remove('second');
      await tap(t, retry);
      expect(retry, findsNothing);
      expect(row, findsOneWidget);
      expect(find.textContaining('Last known'), findsNothing);
      expect(c.retryTargets, ['second', 'second', 'second']);
    });
  }

  testWidgets('a device picked after a refresh uses the current connection', (
    t,
  ) async {
    final c = await home(t, 390);
    c.peerConnections.clear();
    c.checkingConnections.value = true;
    await t.pump();
    await t.tap(find.text('All services'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    c.checkingConnections.value = false;
    c.peerConnections['second'] = [ConnectionSnapshot()];
    await t.pump();
    await tap(
      t,
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Home'),
      ),
    );
    expect(find.textContaining('Checking'), findsNothing);
    expect(find.textContaining('Online · 1 service'), findsOneWidget);
    c.peerDeviceServices.clear();
    c.peerRemoteServices.clear();
    c.peerConnections.clear();
    await t.pumpAndSettle();
    expect(find.textContaining('Last known'), findsNothing);
    expect(find.text('No service list available.'), findsOneWidget);
  });

  testWidgets(
    'desktop row toggles once, arrows preserve navigation and search',
    (t) async {
      final c = await home(t, 1200);
      final branch = find.byKey(const ValueKey('branch-remote::second'));
      final child = find.descendant(
        of: find.ancestor(of: branch, matching: find.byType(ListView)),
        matching: find.text('cache'),
      );
      void check(bool open) {
        expect(t.widget<Semantics>(branch).properties.expanded, open);
        expect(
          find.byTooltip('${open ? 'Collapse' : 'Expand'} Home'),
          findsOneWidget,
        );
        expect(child, open ? findsOneWidget : findsNothing);
      }

      check(false);
      await tap(t, find.byTooltip('Expand Home'));
      check(true);
      expect(find.text('next'), findsOneWidget);
      await tap(t, branch);
      check(false);
      expect(find.text('next'), findsNothing);
      await tap(t, branch);
      check(true);
      final title = find.descendant(of: branch, matching: find.text('Home'));
      final focus = Focus.of(t.element(title));
      focus.requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      check(false);
      expect(focus.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      check(true);
      expect(focus.hasPrimaryFocus, isTrue);
      await tap(t, child);
      expect(find.text('cache@Home'), findsOneWidget);
      await t.tapAt(t.getTopRight(branch) + const Offset(-20, 24));
      await t.pumpAndSettle();
      check(false);
      expect(find.text('cache@Home'), findsOneWidget);
      await tap(t, find.byTooltip('Expand Home'));
      check(true);
      await tap(t, find.byTooltip('Collapse Home'));
      check(false);
      c.peerDeviceServicesErrors['second'] = 'timeout';
      await t.pumpAndSettle();
      check(false);
      await t.enterText(find.byType(TextField), 'cache');
      await t.pumpAndSettle();
      check(true);
      await tap(t, find.byTooltip('Collapse Home'));
      check(false);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'cache',
      );
      await tap(t, find.byTooltip('Expand Home'));
      check(true);
      await t.enterText(find.byType(TextField), '');
      await t.pumpAndSettle();
      check(false);
    },
  );

  testWidgets('manual refresh can finish after the directory unmounts', (
    t,
  ) async {
    final c = await home(t, 1200);
    await t.tap(find.byTooltip('Refresh services'));
    await t.pump();
    expect(c.remoteRefreshes, 1);
    await t.pumpWidget(const SizedBox());
    c.refreshDone.complete();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('a disconnected daemon disables pull and manual refresh', (
    t,
  ) async {
    final c = await home(t, 390);
    c.daemonConnectionState.value = DaemonConnectionState.failed;
    await t.pumpAndSettle();
    expect(find.byType(RefreshIndicator), findsNothing);
    expect(
      t
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.refresh).first,
          )
          .onPressed,
      isNull,
    );
    expect(c.remoteRefreshes, 0);
  });

  testWidgets('same daemon remount preserves additions and removals', (
    t,
  ) async {
    await GetStorage().erase();
    final c = await home(t, 1200);
    c.configFilePath.value = '/config/a';
    await t.pumpAndSettle();
    final old = t.widget<HomeShell>(find.byType(HomeShell)).onFavoriteChanged!;
    const other = 'local::next';
    Future<void> restart() async {
      c.generation++;
      c.daemonConnectionState.value = DaemonConnectionState.failed;
      await t.pumpAndSettle();
      c.generation++;
      c.daemonConnectionState.value = DaemonConnectionState.connected;
      await t.pumpAndSettle();
    }

    await tap(t, row);
    await tap(t, find.byTooltip('Add to favorites'));
    await restart();
    await tap(t, row);
    expect(find.byTooltip('Remove from favorites'), findsOneWidget);
    await tap(t, find.byKey(const ValueKey(other)));
    await tap(t, find.byTooltip('Add to favorites'));
    expect(GetStorage().read<List>('favorite_service_ids'), [id, other]);
    old(id, false);
    expect(c.favoriteServiceIds, {id, other});
    await restart();
    await tap(t, row);
    await tap(t, find.byTooltip('Remove from favorites'));
    await restart();
    await tap(t, row);
    expect(find.byTooltip('Add to favorites'), findsOneWidget);
    await tap(t, find.byKey(const ValueKey(other)));
    await tap(t, find.byTooltip('Remove from favorites'));
    expect(GetStorage().read<List>('favorite_service_ids'), isEmpty);
  });

  final remove = find.widgetWithText(TextButton, 'Remove');
  final confirm = find.widgetWithText(FilledButton, 'Remove');
  Future<void> twice(WidgetTester tester, Finder button) async {
    final position = tester.getCenter(button);
    await tester.tapAt(position);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    await tester.tapAt(position);
    await tester.pumpAndSettle();
  }

  for (final width in [320, 390, 600, 1200]) {
    testWidgets('home at $width confirms one removal and blocks stray taps', (
      tester,
    ) async {
      final c = await home(tester, width.toDouble());
      expect(Get.currentRoute, '/home');
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byType(TabBar), findsNothing);
      expect(find.text('Fungi'), findsNothing);
      expect(
        find.byKey(const ValueKey('local-compact-status')),
        findsOneWidget,
      );
      expect(find.byTooltip('Settings'), findsOneWidget);
      final directory = tester.widget<ServiceDirectory>(
        find.byType(ServiceDirectory),
      );
      expect(directory.onAddDevice, isNotNull);
      expect(directory.onInspectDevice, isNotNull);
      await tap(tester, row);
      await twice(tester, remove);
      expect(c.removed, isEmpty);
      expect(find.text('Remove cache?'), findsOneWidget);
      expect(find.textContaining('Device: Home'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(c.removed, isEmpty);
      await tap(tester, remove);
      await twice(tester, confirm);
      expect(c.removed, ['second::cache']);
      expect(tester.widget<TextButton>(remove).onPressed, isNull);
      c.removal.complete();
      await tester.pumpAndSettle();
      expect(row, findsNothing);
      expect(find.byKey(const ValueKey('details-local::next')), findsNothing);
      expect(find.byKey(const ValueKey('local::next')), findsOneWidget);
    });
  }

  for (final unconfirmed in [false, true]) {
    testWidgets('disconnect offline peer locally (unconfirmed: $unconfirmed)', (
      tester,
    ) async {
      final c = await home(tester, 1200);
      if (unconfirmed) {
        c.peerRemoteServices['second'] = [
          RemoteServiceListEntryView.fromJson({
            'service_name': 'cache',
            'running': true,
            'usage': {'kind': 'web', 'path': '/ready'},
            'endpoints': [
              {'protocol': 'tcp'},
            ],
          }),
        ];
      }
      c.forward('second', 15432);
      if (unconfirmed) {
        final s = c.peerRemoteServices['second']!.single;
        c.peerRemoteServices['second'] = [
          s.withAccess(s.localAccessEndpoints, unconfirmed: true),
        ];
      }
      c.peerConnections.clear();
      await tester.pumpAndSettle();
      await tap(tester, row);
      expect(find.text('These details may be out of date.'), findsOneWidget);
      expect(find.textContaining('127.0.0.1:15432'), findsNothing);
      final primary = find.ancestor(
        of: find.text(unconfirmed ? 'Open' : 'Copy address'),
        matching: find.bySubtype<FilledButton>(),
      );
      expect(tester.widget<FilledButton>(primary).onPressed, isNull);
      expect(tester.widget<TextButton>(remove).onPressed, isNull);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Stop'))
            .onPressed,
        isNull,
      );
      final disconnect = find.widgetWithText(TextButton, 'Disconnect');
      await tap(tester, disconnect);
      expect(c.detached, isEmpty);
      await tap(tester, find.widgetWithText(FilledButton, 'Disconnect'));
      expect(c.detached, ['second::cache']);
      expect(disconnect, findsNothing);
      expect(c.connectionCount, 0);
      expect(c.removed, isEmpty);
    });
  }

  testWidgets(
    'disconnect rechecks busy and local daemon state on confirmation',
    (tester) async {
      final c = await home(tester, 1200);
      c.forward('second', 15432);
      await tester.pumpAndSettle();
      await tap(tester, row);
      final disconnect = find.widgetWithText(TextButton, 'Disconnect');
      final accept = find.widgetWithText(FilledButton, 'Disconnect');
      await tap(tester, disconnect);
      c.remoteServicePendingActions['second::cache'] = 'connect';
      await tester.pumpAndSettle();
      await tap(tester, accept);
      expect(c.detached, isEmpty);
      expect(tester.widget<TextButton>(disconnect).onPressed, isNull);
      c.remoteServicePendingActions.clear();
      await tester.pumpAndSettle();
      await tap(tester, disconnect);
      c.daemonConnectionState.value = DaemonConnectionState.failed;
      await tester.pumpAndSettle();
      await tap(tester, accept);
      expect(c.detached, isEmpty);
      c.daemonConnectionState.value = DaemonConnectionState.connected;
      await tester.pumpAndSettle();
      await tap(tester, disconnect);
      await tap(tester, accept);
      expect(c.detached, ['second::cache']);
    },
  );

  testWidgets(
    'a stale confirmation does not affect a device that went offline',
    (tester) async {
      final c = await home(tester, 390);
      await tap(tester, row);
      await tap(tester, remove);
      c.peerConnections.clear();
      await tester.pumpAndSettle();
      await tap(tester, confirm);
      expect(c.removed, isEmpty);
      expect(tester.widget<TextButton>(remove).onPressed, isNull);
    },
  );

  testWidgets(
    'busy connect consumes a repeat tap and keeps selection unchanged',
    (tester) async {
      final c = await home(tester, 600);
      c.connecting = Completer<void>();
      await twice(tester, find.byKey(const ValueKey('quick-$id')));
      expect(c.connectionCount, 1);
      c.connecting!.complete();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse details'), findsNothing);
    },
  );

  testWidgets(
    'production device controls and settings preserve the service workspace',
    (tester) async {
      final c = await home(tester, 390);
      await tap(tester, find.text('All services'));
      await tap(tester, find.text('Add device'));
      expect(find.text('Discover via mDNS'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      await tap(tester, find.text('All services'));
      await tap(tester, find.text('Home').last);
      await tap(tester, find.byTooltip('Device details'));
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Remove device'), findsOneWidget);
      expect(find.text('Trust device'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      await tester.enterText(find.byType(TextField), 'cache');
      await tester.pumpAndSettle();
      await tap(tester, row);
      await tap(tester, find.byTooltip('Settings'));
      await tap(tester, find.text('Advanced'));
      await tap(tester, find.text('Path locations'));
      expect(find.text('Configuration'), findsOneWidget);
      expect(find.text('Logs'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      await tap(tester, find.byTooltip('Settings'));
      await tap(tester, find.text('Settings'));
      c.trustedDevices.add(c.addressBook.single);
      final trusted = find.text('Trusted devices');
      await tester.ensureVisible(trusted);
      await tester.pumpAndSettle();
      await tap(tester, trusted);
      expect(find.text('Revoke'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      await tap(tester, find.byType(BackButton));
      expect(find.byTooltip('Collapse details'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'cache',
      );
    },
  );

  testWidgets(
    'native shell observes session changes and retries without a duplicate header',
    (tester) async {
      final c = await home(tester, 390);
      c.daemonManagedExternally.value = true;
      c.isDaemonEnabled.value = true;
      await tester.pumpAndSettle();
      final badge = find.byKey(const ValueKey('local-compact-status'));
      await tap(tester, badge);
      expect(find.text('Device ID'), findsOneWidget);
      expect(find.text('Managed outside Fungi'), findsOneWidget);
      expect(find.text('Disconnect'), findsOneWidget);
      c.daemonConnectionState.value = DaemonConnectionState.failed;
      c.daemonError.value = 'Lost session';
      await tester.pumpAndSettle();
      expect(find.text('Lost session'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      expect(find.text('Retry'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.add))
            .onPressed,
        isNull,
      );
      await tap(tester, find.text('Retry'));
      expect(c.retries, 1);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('External'), findsOneWidget);
      c.daemonManagedExternally.value = false;
      c.daemonConnectionState.value = DaemonConnectionState.disabled;
      await tester.pumpAndSettle();
      expect(find.text('Connect or Start'), findsOneWidget);
      await tap(tester, find.byTooltip('Settings'));
      expect(find.text('Relay Setup'), findsOneWidget);
    },
  );

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.linux,
    TargetPlatform.windows,
    TargetPlatform.macOS,
  ]) {
    testWidgets('production /home uses platform identity at 390 on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await home(tester, 390);
        final phone =
            platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS;
        final shell = tester.widget<HomeShell>(find.byType(HomeShell));
        expect(shell.phone, phone);
        expect(find.text('Fungi'), findsNothing);
        final logo = find.byWidgetPredicate(
          (w) => w is Image && w.semanticLabel == 'Fungi',
        );
        expect(logo, phone ? findsOneWidget : findsNothing);
        if (phone) {
          expect(
            tester.getCenter(logo).dy,
            closeTo(tester.getCenter(find.byTooltip('Settings')).dy, 1),
          );
        }
        expect(
          find.byKey(const ValueKey('local-compact-status')),
          findsOneWidget,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  List<String> clipboard(WidgetTester tester) {
    final writes = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text'] as String);
        }
        return null;
      },
    );
    return writes;
  }

  for (final order in [
    'early',
    'late',
    'failure',
    'manual',
    'detail',
    'session',
  ]) {
    testWidgets('only the newest copy can write ($order)', (tester) async {
      final c = await home(tester, 390);
      final writes = clipboard(tester);
      c.addressBook.add(DeviceInfo(peerId: 'prod', name: 'Production'));
      c.peerConnections['prod'] = [ConnectionSnapshot()];
      c.peerRemoteServices['prod'] = c.peerRemoteServices['second']!;
      c.waits['second'] = Completer<int?>();
      c.waits['prod'] = Completer<int?>();
      if (order == 'manual' || order == 'detail') {
        c.forward('prod', 20000);
        c.verifiedPort = 25432;
      }
      await tester.pumpAndSettle();
      if (order == 'detail') {
        await tap(tester, find.byKey(const ValueKey('remote::prod::cache')));
      }
      await tap(tester, find.byKey(const ValueKey('quick-$id')));
      if (order == 'session') {
        c.peerId.value = 'replacement';
        await tester.pumpAndSettle();
      } else if (order == 'detail') {
        await tap(tester, find.text('Copy address'));
      } else {
        await tap(
          tester,
          find.byKey(const ValueKey('quick-remote::prod::cache')),
        );
      }
      if (order == 'early') {
        c.waits['second']!.complete(15432);
        await tester.pumpAndSettle();
      }
      c.waits['prod']!.complete(order == 'failure' ? null : 25432);
      await tester.pumpAndSettle();
      if (order != 'early') c.waits['second']!.complete(15432);
      await tester.pumpAndSettle();
      expect(
        writes,
        order == 'failure' || order == 'session'
            ? isEmpty
            : ['127.0.0.1:25432'],
      );
    });
  }

  for (final remote in [false, true]) {
    testWidgets('device ID beats an earlier Attach (remote=$remote)', (
      t,
    ) async {
      final c = await home(t, 390);
      final writes = clipboard(t);
      c.waits['second'] = Completer<int?>();
      if (remote) {
        await tap(t, find.text('All services'));
        await tap(t, find.text('Home').last);
      }
      await tap(t, find.byKey(const ValueKey('quick-$id')));
      await tap(
        t,
        remote
            ? find.byTooltip('Device details')
            : find.byKey(const ValueKey('local-compact-status')),
      );
      await tap(t, find.byTooltip('Copy device ID'));
      expect(
        t.getRect(find.text('Device ID copied')).bottom,
        lessThan(t.getRect(find.byType(BottomSheet)).top),
      );
      expect(c.connectionCount, 1);
      c.waits['second']!.complete(15432);
      await t.pumpAndSettle();
      expect(writes, [remote ? 'second' : c.peerId.value]);
    });
  }

  testWidgets('clipboard denial does not suggest selecting a remote address', (
    t,
  ) async {
    final c = await home(t, 390);
    c.verifiedPort = 15432;
    c.forward('second', 15432);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'denied');
        }
        return null;
      },
    );
    await t.pumpAndSettle();
    await tap(t, find.byKey(const ValueKey('quick-$id')));
    expect(find.textContaining('Check clipboard access'), findsOneWidget);
  });

  for (final width in [320.0, 1200.0]) {
    testWidgets('anchored Add menu opens both existing flows at $width', (
      t,
    ) async {
      await home(t, width);
      const tooltip = 'Add device or service';
      final add = find.byTooltip(tooltip);
      final anchor = t.getRect(add);
      expect(t.getSemantics(add).tooltip, tooltip);
      await tap(t, add);
      expect(find.bySemanticsLabel('Add device'), findsOneWidget);
      expect(find.bySemanticsLabel('Add service'), findsOneWidget);
      final first = t.getRect(find.text('Add device'));
      expect(first.top, greaterThanOrEqualTo(anchor.bottom));
      expect(first.right, lessThanOrEqualTo(width));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('Add service'), findsNothing);
      expect(find.text('Discover via mDNS'), findsNothing);

      await tap(t, add);
      await tap(t, find.text('Add device'));
      expect(find.text('Discover via mDNS'), findsOneWidget);
      await tap(t, find.byTooltip('Close'));
      await tap(t, add);
      await tap(t, find.text('Add service'));
      expect(find.text('Add service'), findsOneWidget);
      expect(find.text('Community recipes'), findsOneWidget);
      expect(find.text('sample'), findsOneWidget);
      expect(find.text('Choose service file'), findsNothing);
      await t.ensureVisible(find.text('Service file'));
      await t.pumpAndSettle();
      await tap(t, find.text('Service file'));
      expect(find.text('Choose service file'), findsOneWidget);
      await tap(t, find.text('Recipe'));
      expect(find.text('sample'), findsOneWidget);
    });
  }

  for (final width in [390.0, 1200.0]) {
    testWidgets('Community recipes info keeps the service draft at $width', (
      t,
    ) async {
      await home(t, width);
      final launches = <MethodCall>[];
      final messenger = t.binding.defaultBinaryMessenger;
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      messenger.setMockMethodCallHandler(launcher, (call) async {
        launches.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
      await tap(t, find.byTooltip('Add device or service'));
      await tap(t, find.text('Add service'));
      final target = find.byKey(const ValueKey('apply-target'));
      await tap(t, target);
      await tap(t, find.text('Home').last);
      final name = find.byKey(const ValueKey('apply-name'));
      await t.enterText(name, 'my-service');
      final info = find.byTooltip('About community recipes');
      await t.ensureVisible(info);
      await t.pumpAndSettle();
      await tap(t, info);
      expect(
        find.text(
          'Ready-to-use service templates shared by the Fungi community. '
          'Explore their source code, contribute your own recipes, and review permissions before use.',
        ),
        findsOneWidget,
      );
      expect(launches, isEmpty);
      expect(
        t.getSemantics(find.text('View on GitHub')),
        isSemantics(
          isLink: true,
          isButton: false,
          hasTapAction: true,
          label: 'View on GitHub',
        ),
      );
      await tap(t, find.text('View on GitHub'));
      expect(launches.single.method, 'launch');
      final args = launches.single.arguments as Map;
      expect(args['url'], 'https://github.com/enbop/fungi-service-recipes');
      expect(args['useWebView'], isFalse);
      expect(args['useSafariVC'], isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.state<FormFieldState<String>>(target).value, 'second');
      expect(t.widget<TextField>(name).controller!.text, 'my-service');
      expect(find.text('Apply to Device'), findsOneWidget);
      await tap(t, find.text('Service file'));
      expect(info, findsNothing);
      expect(launches, hasLength(1));
    });
  }

  testWidgets('remote apply fits long device names at 320', (t) async {
    final c = await home(t, 320);
    const label = 'engineering-data-warehouse-east-production';
    c.addressBook.add(DeviceInfo(peerId: 'prod', name: label));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Add device or service'));
    await tap(t, find.text('Add service'));
    await t.ensureVisible(find.text('Target device'));
    await t.pumpAndSettle();
    await tap(t, find.byType(DropdownButtonFormField<String>).first);
    await tap(t, find.text(label).last);
    expect(t.takeException(), isNull);
    expect(find.text(label), findsOneWidget);
  });

  testWidgets('failed address verification cannot copy a cached port', (
    tester,
  ) async {
    final c = await home(tester, 390);
    final writes = clipboard(tester);
    c.forward('second', 15432);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('quick-$id')));
    await tap(tester, row);
    await tap(tester, find.text('Copy address'));
    expect(writes, isEmpty);
  });

  testWidgets('trust confirmation expires when the local session changes', (
    tester,
  ) async {
    final c = await home(tester, 390);
    await tap(tester, find.text('All services'));
    await tap(tester, find.text('Home').last);
    await tap(tester, find.byTooltip('Device details'));
    await tap(tester, find.text('Trust device'));
    c.configFilePath.value = '/different/config.toml';
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(FilledButton, 'Trust'));
    expect(c.grants, 0);
  });

  for (final web in [false, true]) {
    testWidgets(
      'detail Copy verifies an unconfirmed ${web ? "Web" : "TCP"} listener',
      (tester) async {
        final c = await home(tester, 390);
        final writes = clipboard(tester);
        c.peerRemoteServices['second'] = [
          RemoteServiceListEntryView.fromJson({
            'service_name': 'cache',
            'running': true,
            if (web) 'usage': {'kind': 'web', 'path': '/ready'},
            'remote_endpoints': [
              {'name': 'main', 'protocol': 'tcp'},
            ],
          }).withAccess([
            const ServiceAccessEndpointView(
              name: 'main',
              localHost: '127.0.0.1',
              localPort: 15432,
              protocol: 'tcp',
            ),
          ], unconfirmed: true),
        ];
        c.verifiedPort = 25432;
        await tester.pumpAndSettle();
        await tap(tester, row);
        expect(find.textContaining('15432'), findsNothing);
        await tap(tester, find.text('Copy address'));
        expect(writes, [
          web ? 'http://127.0.0.1:25432/ready' : '127.0.0.1:25432',
        ]);
      },
    );
  }

  testWidgets('the sidebar and detail pane appear independently on resize', (
    t,
  ) async {
    const width = DirectoryLayout.sidebarThreshold;
    await home(t, width - 1);
    final tree = find.byKey(const ValueKey('branch-remote::second'));
    final details = find.byKey(const ValueKey('details-$id'));
    expect(tree, findsNothing);
    await tap(t, row);
    Future<void> resize(Size size) async {
      t.view.physicalSize = size;
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(details, findsOneWidget);
    }

    await resize(const Size(width, 720));
    expect(tree.hitTestable(), findsOneWidget);
    expect(t.getSize(find.byType(TextField)).width, greaterThanOrEqualTo(232));
    expect(t.getTopLeft(details).dy, greaterThan(t.getTopLeft(row).dy));
    await resize(const Size(880, 720));
    expect(t.getTopLeft(details).dx, greaterThan(t.getTopRight(row).dx));
    await resize(const Size(800, 620));
    expect(tree, findsOneWidget);
    expect(t.getTopLeft(details).dy, greaterThan(t.getTopLeft(row).dy));
    await resize(const Size(844, 390));
    expect(tree, findsNothing);
    await resize(const Size(390, 844));
    expect(tree, findsNothing);
  });

  testWidgets(
    'large text, display cutouts and search at the sidebar boundary',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await home(t, DirectoryLayout.sidebarThreshold);
      final tree = find.byKey(const ValueKey('branch-remote::second'));
      expect(tree, findsOneWidget);
      await tap(t, tree);
      expect(find.byTooltip('Device details').hitTestable(), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      final field = find.byType(TextField);
      expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await t.enterText(field, 'cache');
      await t.pumpAndSettle();
      expect(find.byTooltip('Search options').hitTestable(), findsOneWidget);
      expect(
        find.byTooltip('Sort names descending').hitTestable(),
        findsOneWidget,
      );
      expect(t.getSize(find.byType(EditableText)).width, greaterThan(48));
      t.view.padding = const FakeViewPadding(left: 24);
      addTearDown(t.view.resetPadding);
      await t.pumpAndSettle();
      expect(tree, findsNothing);
      expect(t.widget<TextField>(field).controller!.text, 'cache');
      expect(row.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'selecting an offscreen tree service reveals its inline details',
    (t) async {
      final c = await home(t, 800);
      t.view.physicalSize = const Size(800, 620);
      c.peerDeviceServices['second'] = [
        for (var i = 0; i < 40; i++)
          LocalServiceView.fromJson({
            'name': 'service-${i.toString().padLeft(2, '0')}',
            'running': true,
          }),
      ];
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('Expand Home'));
      final tree = find.byType(ListView);
      Future<void> select(String name, double delta) async {
        final entry = find.descendant(of: tree, matching: find.text(name));
        await t.scrollUntilVisible(
          entry,
          delta,
          scrollable: find.descendant(
            of: tree,
            matching: find.byType(Scrollable),
          ),
        );
        await t.pumpAndSettle();
        await tap(t, entry);
        final item = find.byKey(ValueKey('remote::second::$name'));
        expect(item.hitTestable(), findsOneWidget);
        expect(
          t.getTopLeft(item).dy,
          greaterThan(t.getBottomLeft(find.byType(TextField)).dy),
        );
        expect(
          find.byTooltip('Collapse details').hitTestable(),
          findsOneWidget,
        );
      }

      await select('service-39', 240);
      await select('service-00', -240);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await t.enterText(find.byType(TextField), 'service-');
      await t.pumpAndSettle();
      await select('service-30', 240);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'service-',
      );
    },
  );

  testWidgets('tablet directory controls keep their touch targets', (t) async {
    await home(t, 768);
    await t.enterText(find.byType(TextField), 'cache');
    await t.pumpAndSettle();
    for (final label in [
      'Clear search',
      'Search options',
      'Filter by status · All statuses',
      'Sort names descending',
    ]) {
      final control = find.byTooltip(label);
      expect(
        t.getSize(control).shortestSide,
        greaterThanOrEqualTo(48),
        reason: label,
      );
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('resizing the workspace retains the scroll position', (
    tester,
  ) async {
    final c = await home(tester, 1200);
    c.localServices.addAll(
      List.generate(
        40,
        (i) =>
            LocalServiceView.fromJson({'name': 'service-$i', 'running': true}),
      ),
    );
    await tester.pumpAndSettle();
    final list = find.byKey(const PageStorageKey('directory'));
    double offset() => tester.widget<CustomScrollView>(list).controller!.offset;
    await tester.drag(list, const Offset(0, -640));
    await tester.pumpAndSettle();
    final before = offset();
    expect(before, greaterThan(400));
    tester.view.physicalSize = const Size(390, 850);
    await tester.pumpAndSettle();
    expect(offset(), closeTo(before, 1));
  });
}
