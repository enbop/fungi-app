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
import 'package:fungi_app/ui/widgets/service_directory.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';

import 'test_storage.dart';

class _TestController extends FungiController {
  // Do not start the native daemon or desktop services under flutter_test.
  @override
  // ignore: must_call_super
  void onInit() {}

  int generation = 0;
  @override
  Object get sessionKey => (generation, super.sessionKey);

  int retries = 0;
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
      expect(find.text('Home · first'), findsOneWidget);
      expect(find.text('Home · second'), findsOneWidget);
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
      expect(find.textContaining('Device offline'), findsOneWidget);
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

  testWidgets('remote apply fits long device names at 320', (t) async {
    final c = await home(t, 320);
    const label = 'engineering-data-warehouse-east-production';
    c.addressBook.add(DeviceInfo(peerId: 'prod', name: label));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Apply service'));
    await tap(t, find.widgetWithText(ChoiceChip, 'Remote'));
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
