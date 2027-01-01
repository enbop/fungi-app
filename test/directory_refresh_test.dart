import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get_storage/get_storage.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pbgrpc.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:fungi_app/ui/pages/home/directory_devices.dart';
import 'package:fungi_app/ui/utils/daemon_client.dart';

import 'test_storage.dart';

/// Count actual HTTP/2 connections, not client wrappers sharing one socket.
class _Server extends grpc.Server {
  _Server(_Daemon daemon) : super.create(services: [daemon]);

  int accepted = 0;
  late Future<void> Function() dropTransport;
  final reconnected = Completer<void>();

  @override
  Future<void> serveConnection({
    required connection,
    clientCertificate,
    remoteAddress,
  }) {
    accepted++;
    if (accepted == 1) {
      dropTransport = () => connection.terminate(1);
    } else if (!reconnected.isCompleted) {
      reconnected.complete();
    }
    return super.serveConnection(
      connection: connection,
      clientCertificate: clientCertificate,
      remoteAddress: remoteAddress,
    );
  }
}

/// Delay one real loopback RPC after the client has already read its accesses.
class _Daemon extends FungiDaemonServiceBase {
  final blocked = Completer<void>();
  final release = Completer<void>();
  bool cold = false;
  int port = 15432;
  int attaches = 0;
  int grants = 0;
  int failedProbes = 0;
  bool attached = false;

  @override
  Future<Empty> trustDevice(
    grpc.ServiceCall call,
    TrustDeviceRequest request,
  ) async {
    grants++;
    return Empty();
  }

  bool web = false;
  String id = 'local';
  String config = '/fungi/config.toml';
  String coreVersion = '0.8.1';

  @override
  Future<VersionResponse> version(grpc.ServiceCall call, Empty request) async {
    if (failedProbes > 0) {
      failedProbes--;
      throw grpc.GrpcError.unavailable('temporary transport loss');
    }
    return VersionResponse(version: coreVersion);
  }

  @override
  Future<PeerIdResponse> peerId(grpc.ServiceCall call, Empty request) async =>
      PeerIdResponse(peerId: id);

  @override
  Future<ConfigFilePathResponse> configFilePath(
    grpc.ServiceCall call,
    Empty request,
  ) async => ConfigFilePathResponse(configFilePath: config);

  bool connected = false;
  String snapshotError = '';
  bool failSecondPeer = false;
  bool secondConnected = false;
  bool hasSecond = false;
  bool failConnections = false;
  bool failAccesses = false;
  bool removed = false;
  bool cacheOnly = false;
  int snapshots = 0;
  final livePeers = <String>[];
  @override
  Future<HostnameResponse> hostname(
    grpc.ServiceCall call,
    Empty request,
  ) async => HostnameResponse(hostname: 'local');

  @override
  Future<TrustedDevicesListResponse> listTrustedDevices(
    grpc.ServiceCall call,
    Empty request,
  ) async => TrustedDevicesListResponse();

  @override
  Future<RelayConfigResponse> getRelayConfig(
    grpc.ServiceCall call,
    Empty request,
  ) async => RelayConfigResponse();

  @override
  Future<DeviceInfoListResponse> listDevices(
    grpc.ServiceCall call,
    Empty request,
  ) async => DeviceInfoListResponse(
    devices: [
      DeviceInfo(peerId: 'a'),
      if (failSecondPeer || hasSecond) DeviceInfo(peerId: 'b'),
    ],
  );

  @override
  Future<ListConnectionsResponse> listConnections(
    grpc.ServiceCall call,
    ListConnectionsRequest request,
  ) async {
    if (failConnections) {
      throw grpc.GrpcError.internal('connection list failed');
    }
    return ListConnectionsResponse(
      connections: [
        if (connected) ConnectionSnapshot(peerId: 'a'),
        if (secondConnected) ConnectionSnapshot(peerId: 'b'),
      ],
    );
  }

  @override
  Future<ListServicesResponse> listServices(
    grpc.ServiceCall call,
    Empty request,
  ) async => throw grpc.GrpcError.unavailable('daemon stopped');

  @override
  Future<ServiceAccessResponse> attachServiceAccess(
    grpc.ServiceCall call,
    AttachServiceAccessRequest request,
  ) async {
    attaches++;
    attached = true;
    return ServiceAccessResponse(
      serviceAccessJson: jsonEncode({
        'peer_id': request.peerId,
        'service_name': request.serviceName,
        'endpoints': [
          {'local_host': '127.0.0.1', 'local_port': port},
        ],
      }),
    );
  }

  @override
  Future<Empty> detachServiceAccess(
    grpc.ServiceCall call,
    DetachServiceAccessRequest request,
  ) async {
    attached = false;
    return Empty();
  }

  @override
  Future<ServiceAccessesResponse> listServiceAccesses(
    grpc.ServiceCall call,
    ListServiceAccessesRequest request,
  ) async {
    if (failAccesses) throw grpc.GrpcError.internal('access list failed');
    return ServiceAccessesResponse(
      serviceAccessesJson: jsonEncode([
        if (!cold)
          for (final id
              in request.peerId.isEmpty ? ['a', 'b'] : [request.peerId])
            {
              'peer_id': id,
              'service_name': 'cache',
              'endpoints': [
                {'local_host': '127.0.0.1', 'local_port': port},
              ],
            },
      ]),
    );
  }

  @override
  Future<DeviceServiceSnapshotResponse> getDeviceServiceSnapshot(
    grpc.ServiceCall call,
    DeviceServiceSnapshotRequest request,
  ) async {
    snapshots++;
    if (request.refresh) livePeers.add(request.deviceId);
    if (failSecondPeer && request.deviceId == 'b') {
      throw grpc.GrpcError.deadlineExceeded('peer unreachable');
    }
    final delay = request.refresh && !cold && !blocked.isCompleted;
    if (delay) {
      blocked.complete();
      await release.future;
    }
    final live = request.refresh && snapshotError.isEmpty && !cacheOnly;
    return DeviceServiceSnapshotResponse(
      error: request.refresh ? snapshotError : '',
      source: live
          ? 'live'
          : cold
          ? 'empty'
          : 'cache',
      snapshotJson: jsonEncode({
        'services': [
          if (!removed && (!cold || live))
            {
              'name': 'cache',
              if (web) 'usage': {'kind': 'web', 'path': '/health'},
              'status': {'phase': delay ? 'stopped' : 'running'},
              'endpoints': [
                {'name': 'main', 'protocol': 'tcp'},
              ],
            },
        ],
      }),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  setUpAll(() async {
    folder = await setUpTestStorage('fungi-directory-refresh');
  });

  late _Daemon daemon;
  late _Server server;
  late String endpoint;
  late FungiDaemonClient other;
  late FungiController controller;
  setUp(() async {
    daemon = _Daemon();
    server = _Server(daemon);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    endpoint = '127.0.0.1:${server.port}';
    final channel = grpc.ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const grpc.ChannelOptions(
        credentials: grpc.ChannelCredentials.insecure(),
      ),
    );
    final secondChannel = grpc.ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const grpc.ChannelOptions(
        credentials: grpc.ChannelCredentials.insecure(),
      ),
    );
    other = FungiDaemonClient(secondChannel);
    addTearDown(() async {
      await secondChannel.shutdown();
      if (!daemon.release.isCompleted) daemon.release.complete();
      await channel.shutdown();
      await server.shutdown();
    });
    controller = FungiController()..fungiClient = FungiDaemonClient(channel);
    controller.addressBook.addAll([
      DeviceInfo(peerId: 'a'),
      DeviceInfo(peerId: 'b'),
    ]);
  });

  for (final oldPeer in ['a', 'b', null]) {
    test(
      'delayed refresh for ${oldPeer ?? "all"} preserves the latest access on a',
      () async {
        final old = controller.refreshAvailableServicesData(peerId: oldPeer);
        await daemon.blocked.future.timeout(const Duration(seconds: 4));
        daemon.port = 15433;
        await controller.refreshAvailableServicesData(
          peerId: 'a',
          cached: true,
        );
        daemon.release.complete();
        await old;
        final service = controller.peerRemoteServices['a']!.single;
        expect(service.usableLocalAccessEndpoint!.localPort, 15433);
        expect(service.running, isTrue);
        if (oldPeer != 'a') {
          expect(
            controller
                .peerRemoteServices['b']!
                .single
                .usableLocalAccessEndpoint!
                .localPort,
            15432,
          );
        }
        expect(controller.availableServicesLoading.value, isFalse);
      },
    );
  }

  test('delayed inventory cannot undo a newer running snapshot', () async {
    final old = controller.refreshPeerDeviceServicesData(peerId: 'a');
    await daemon.blocked.future.timeout(const Duration(seconds: 4));
    await controller.refreshPeerDeviceServicesData(peerId: 'a');
    daemon.release.complete();
    await old;
    expect(controller.peerDeviceServices['a']!.single.running, isTrue);
    expect(controller.peerRemoteServices['a']!.single.running, isTrue);
  });

  test(
    'live startup inventory supplies TCP endpoints after an empty cache',
    () async {
      daemon.cold = true;
      await Future.wait([
        controller.refreshAvailableServicesData(cached: true),
        controller.refreshPeerDeviceServicesData(cached: true),
      ]);
      expect(controller.peerRemoteServices['a'], isEmpty);
      await controller.refreshPeerDeviceServicesData();
      expect(controller.peerDeviceServices['a']!.single.running, isTrue);
      expect(controller.peerRemoteServices['a']!.single.canConnect, isTrue);
    },
  );

  void bindExternal() {
    controller.daemonManagedExternally.value = true;
    controller.daemonConnectionState.value = DaemonConnectionState.connected;
    controller.peerId.value = daemon.id;
    controller.configFilePath.value = daemon.config;
    controller.fungiClient = fungiClientForAddress(endpoint);
    addTearDown(controller.onClose);
  }

  test(
    'live peer deadline does not interrupt the control channel or other peers',
    () async {
      bindExternal();
      final client = controller.fungiClient;
      await client.version(Empty());
      expect(server.accepted, 1);
      final slow = client.getDeviceServiceSnapshot(
        DeviceServiceSnapshotRequest(deviceId: 'b', refresh: true),
        options: grpc.CallOptions(timeout: const Duration(milliseconds: 600)),
      );
      final deadline = expectLater(
        slow,
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.deadlineExceeded,
          ),
        ),
      );
      await daemon.blocked.future.timeout(const Duration(seconds: 2));
      expect(server.accepted, 2);
      await controller.refreshPeerDeviceServicesData(peerId: 'a');
      expect(server.accepted, 3);
      await deadline;
      daemon.release.complete();
      await controller.refreshAvailableServicesData(peerId: 'a', cached: true);
      expect(server.accepted, 3);
      expect(controller.fungiClient, same(client));
      expect(controller.daemonConnectionState.value.isConnected, isTrue);
      expect(controller.peerRemoteServices['a']!.single.running, isTrue);
      expect(controller.addressBook, hasLength(2));
    },
  );

  test('losing the control socket rechecks the original endpoint', () async {
    bindExternal();
    final client = controller.fungiClient;
    await client.version(Empty());
    await server.dropTransport();
    await server.reconnected.future.timeout(const Duration(seconds: 4));
    await client.version(Empty());
    expect(controller.fungiClient, same(client));
    expect(controller.addressBook, hasLength(2));
    expect(controller.daemonConnectionState.value.isConnected, isTrue);
  });

  test(
    'remote retry replaces stale managed state and access together',
    () async {
      bindExternal();
      controller.addressBook.removeLast();
      daemon.snapshotError = 'offline';
      daemon.release.complete();
      await controller.refreshPeerDeviceServicesData();
      expect(controller.deviceServicesForPeer('a').single.running, isFalse);
      expect(controller.peerDeviceServicesError('a'), isNotEmpty);
      expect(controller.availableServicesError.value, isEmpty);

      daemon.snapshotError = '';
      daemon.connected = true;
      await controller.retryRemoteServices();
      expect(controller.deviceServicesForPeer('a').single.running, isTrue);
      expect(controller.remoteServiceForPeer('a', 'cache')!.canConnect, isTrue);
      expect(controller.peerDeviceServicesError('a'), isEmpty);
      expect(controller.availableServicesError.value, isEmpty);
      expect(controller.connectionsForPeer('a'), hasLength(1));
      expect(daemon.snapshots, 2);
      expect(daemon.attaches, 0);
    },
  );

  test(
    'overlapping retries retain another peer’s error and reject late state',
    () async {
      bindExternal();
      daemon.failSecondPeer = true;
      final first = controller.retryRemoteServices();
      await daemon.blocked.future.timeout(const Duration(seconds: 2));
      daemon.connected = true;
      await controller.retryRemoteServices();
      daemon.release.complete();
      await first;
      expect(controller.deviceServicesForPeer('a').single.running, isTrue);
      expect(controller.remoteServiceForPeer('a', 'cache')!.running, isTrue);
      expect(controller.connectionsForPeer('a'), hasLength(1));
      expect(controller.peerDeviceServicesError('a'), isEmpty);
      expect(controller.peerDeviceServicesError('b'), isNotEmpty);
      expect(controller.availableServicesError.value, isEmpty);
      expect(daemon.attaches, 0);
      daemon.failSecondPeer = false;
      await controller.retryRemoteServices();
      expect(controller.availableServicesError.value, isEmpty);
    },
  );

  test(
    'targeted retry preserves cached services through a timeout and disconnect',
    () async {
      bindExternal();
      daemon.blocked.complete();
      daemon.hasSecond = true;
      daemon.connected = true;
      daemon.secondConnected = true;
      await controller.retryRemoteServices();
      final cached = controller.deviceServicesForPeer('b').single;
      daemon.livePeers.clear();
      daemon.failSecondPeer = true;
      await controller.refreshServiceDirectory(peerId: 'b');
      expect(controller.connectionsForPeer('b'), isNotEmpty);
      expect(controller.peerDeviceServicesError('b'), isNotEmpty);
      expect(controller.nodeManagementError.value, isEmpty);
      daemon.secondConnected = false;
      await controller.refreshServiceDirectory(peerId: 'b');
      expect(controller.connectionsForPeer('b'), isEmpty);
      expect(controller.peerDeviceServicesError('b'), isNotEmpty);
      expect(controller.deviceServicesForPeer('b').single, same(cached));
      expect(controller.remoteServiceForPeer('b', 'cache'), isNotNull);
      expect(controller.connectionsForPeer('a'), isNotEmpty);
      expect(controller.peerDeviceServicesError('a'), isEmpty);
      daemon.failSecondPeer = false;
      daemon.secondConnected = true;
      await controller.refreshServiceDirectory(peerId: 'b');
      expect(controller.peerDeviceServicesError('b'), isEmpty);
      expect(controller.connectionsForPeer('b'), isNotEmpty);
      expect(daemon.livePeers, ['b', 'b', 'b']);
    },
  );

  test('access setting errors and retries are per device', () async {
    bindExternal();
    daemon.blocked.complete();
    daemon.hasSecond = true;
    daemon.connected = true;
    daemon.secondConnected = true;
    daemon.failAccesses = true;
    await controller.refreshServiceDirectory(peerId: 'b');
    expect(controller.accessSettingsFailedForPeer('b'), isTrue);
    expect(controller.accessSettingsFailedForPeer('a'), isFalse);
    daemon.failAccesses = false;
    await controller.refreshServiceDirectory(peerId: 'a');
    expect(controller.accessSettingsFailedForPeer('b'), isTrue);
    await controller.refreshServiceDirectory(peerId: 'b');
    expect(controller.accessSettingsFailedForPeer('b'), isFalse);
  });

  test('remote retry reads actual connections after the snapshot', () async {
    bindExternal();
    controller.addressBook.removeLast();
    final retry = controller.retryRemoteServices();
    await daemon.blocked.future.timeout(const Duration(seconds: 2));
    daemon.connected = true;
    daemon.release.complete();
    await retry;
    expect(controller.connectionsForPeer('a'), hasLength(1));
    daemon.connected = false;
    await controller.retryRemoteServices();
    expect(controller.connectionsForPeer('a'), isEmpty);
    expect(daemon.attaches, 0);
  });

  test(
    'a slow startup lookup does not block an already verified device',
    () async {
      daemon.hasSecond = true;
      daemon.connected = true;
      daemon.secondConnected = true;
      final c = FungiController(discoverDaemon: () async => other);
      addTearDown(c.onClose);
      c.isDaemonEnabled.value = true;
      await c.initFungi();
      await daemon.blocked.future.timeout(const Duration(seconds: 3));
      final slow = daemon.livePeers.first;
      final ready = slow == 'a' ? 'b' : 'a';
      if (c.isPeerDeviceServicesLoading(ready)) {
        await c.peerDeviceServicesLoading.stream
            .firstWhere((loading) => loading[ready] != true)
            .timeout(const Duration(seconds: 3));
      }
      expect(c.checkingConnections.value, isTrue);
      final directory = DirectoryDevices(c);
      final waiting = directory.device(directory.saved(slow)!);
      expect(waiting.online, isFalse);
      expect(waiting.offlineLabel, 'Checking…');
      expect(c.connectionsForPeer(ready), isNotEmpty);
      expect(c.deviceServicesForPeer(ready), hasLength(1));
      expect(directory.device(directory.saved(ready)!).online, isTrue);
      final done = c.checkingConnections.stream.firstWhere(
        (checking) => !checking,
      );
      daemon.release.complete();
      await done.timeout(const Duration(seconds: 3));
      expect(daemon.attaches, 0);
    },
  );

  test('startup checks live connections after reading the cache', () async {
    final c = FungiController(discoverDaemon: () async => other);
    addTearDown(c.onClose);
    c.isDaemonEnabled.value = true;
    c.availableServicesError.value = 'previous session';
    await c.initFungi();
    await daemon.blocked.future.timeout(const Duration(seconds: 3));
    expect(c.checkingConnections.value, isTrue);
    expect(c.connectionsForPeer('a'), isEmpty);
    expect(c.availableServicesError.value, isEmpty);
    final done = c.checkingConnections.stream.firstWhere(
      (checking) => !checking,
    );
    daemon.connected = true;
    daemon.release.complete();
    await done.timeout(const Duration(seconds: 3));
    expect(c.connectionsForPeer('a'), hasLength(1));
    expect(daemon.livePeers, ['a']);
    expect(daemon.attaches, 0);
  });

  test(
    'manual requests share one live snapshot and release on failure',
    () async {
      bindExternal();
      final pending = controller.refreshServiceDirectory();
      await daemon.blocked.future.timeout(const Duration(seconds: 3));
      expect(controller.refreshServiceDirectory(), same(pending));
      daemon.failConnections = true;
      daemon.release.complete();
      await pending;
      expect(daemon.livePeers, ['a']);
      expect(controller.nodeManagementError.value, isNotEmpty);
      expect(controller.nodeManagementLoading.value, isFalse);
      expect(controller.deviceServicesForPeer('a'), hasLength(1));
      daemon.failConnections = false;
      daemon.connected = true;
      daemon.failSecondPeer = true;
      await controller.refreshServiceDirectory(peerId: 'a');
      expect(daemon.livePeers, ['a', 'a']);
      expect(controller.nodeManagementError.value, isEmpty);
      expect(controller.connectionsForPeer('a'), hasLength(1));
      expect(daemon.attaches, 0);
    },
  );

  test('a targeted refresh cannot swallow a wider refresh', () async {
    bindExternal();
    daemon.failSecondPeer = true;
    final pending = controller.refreshServiceDirectory(peerId: 'a');
    await daemon.blocked.future.timeout(const Duration(seconds: 3));
    expect(controller.refreshServiceDirectory(peerId: 'a'), same(pending));
    final full = controller.refreshServiceDirectory();
    daemon.release.complete();
    await full;
    expect(daemon.livePeers, unorderedEquals(['a', 'a', 'b']));
    expect(controller.peerDeviceServicesError('b'), isNotEmpty);
  });

  test('controller close invalidates an outstanding snapshot', () async {
    final pending = controller.refreshPeerDeviceServicesData(peerId: 'a');
    await daemon.blocked.future.timeout(const Duration(seconds: 3));
    controller.onClose();
    daemon.release.complete();
    await pending;
    expect(controller.peerRemoteServices, isEmpty);
    expect(controller.peerDeviceServices, isEmpty);
  });

  test('access failures cannot resurrect a removed service', () async {
    bindExternal();
    daemon.blocked.complete();
    await controller.retryRemoteServices();
    expect(controller.remoteServiceForPeer('a', 'cache'), isNotNull);
    daemon.failAccesses = true;
    daemon.removed = true;
    await controller.retryRemoteServices();
    expect(controller.availableServicesError.value, contains('access'));
    expect(controller.peerDeviceServicesError('a'), isEmpty);
    expect(controller.peerRemoteServices['a'], isEmpty);
    daemon.failAccesses = false;
    daemon.removed = false;
    await controller.retryRemoteServices();
    expect(controller.availableServicesError.value, isEmpty);
    expect(controller.remoteServiceForPeer('a', 'cache'), isNotNull);
  });

  test(
    'an empty cache cannot evict services or clear a live failure',
    () async {
      bindExternal();
      daemon.blocked.complete();
      await controller.retryRemoteServices();
      daemon.cacheOnly = true;
      await controller.retryRemoteServices();
      expect(controller.peerDeviceServicesError('a'), isNotEmpty);
      daemon.cacheOnly = false;
      daemon.cold = true;
      daemon.snapshotError = 'unreachable';
      await controller.retryRemoteServices();
      await controller.refreshPeerDeviceServicesData(cached: true);
      await controller.refreshAvailableServicesData(cached: true);
      expect(controller.peerDeviceServicesError('a'), isNotEmpty);
      expect(controller.availableServicesError.value, isEmpty);
      expect(controller.deviceServicesForPeer('a'), hasLength(1));
      expect(controller.remoteServiceForPeer('a', 'cache'), isNotNull);
      daemon.snapshotError = '';
      daemon.removed = true;
      await controller.retryRemoteServices();
      expect(controller.peerDeviceServicesError('a'), isEmpty);
      expect(controller.deviceServicesForPeer('a'), isEmpty);
      expect(controller.peerRemoteServices['a'], isEmpty);
    },
  );

  test(
    'favorite changes are scoped, ordered and survive a new controller',
    () async {
      FungiController open(String peer, String path) {
        final c = FungiController();
        c.peerId.value = peer;
        c.configFilePath.value = path;
        c.daemonConnectionState.value = DaemonConnectionState.connected;
        return c;
      }

      const id = 'remote::second::cache';
      final box = GetStorage();
      await box.erase();
      final a = open('owner', '/owner');
      final b = open('other', '/owner');
      final alt = open('owner', '/other');
      const second = 'remote::other::cache';
      a.setServiceFavorite(a.sessionKey, id, true);
      for (int i = 0; i < 50; i++) {
        a.setServiceFavorite(a.sessionKey, second, i.isEven);
      }
      expect(b.favoriteServiceIds, isEmpty);
      expect(alt.favoriteServiceIds, isEmpty);
      b.setServiceFavorite(b.sessionKey, second, true);
      expect(open('owner', '/owner').favoriteServiceIds, {id});
      expect(open('other', '/owner').favoriteServiceIds, {second});
      expect(alt.favoriteServiceIds, isEmpty);
      a.setServiceFavorite(a.sessionKey, id, false);
      expect(open('owner', '/owner').favoriteServiceIds, isEmpty);
      // Let GetStorage's scheduled microtask enqueue the final flush.
      await Future<void>.delayed(Duration.zero);
      await box.queue.add<void>(() async {});
      final file = File('${folder.path}/GetStorage.gs');
      final disk = jsonDecode(await file.readAsString()) as Map;
      expect(disk['favorite_service_ids'], isEmpty);
      expect(disk.values.whereType<List>().expand((ids) => ids), [second]);
    },
  );

  test('an unavailable local RPC must not evict a verified session', () async {
    bindExternal();
    await controller.refreshLocalServicesData();
    expect(controller.localServicesError.value, isNotEmpty);
    expect(controller.daemonConnectionState.value.isConnected, isTrue);
    expect(controller.addressBook, hasLength(2));
  });

  test('one failed identity probe aborts the write with no replay', () async {
    bindExternal();
    daemon.failedProbes = 1;
    await expectLater(
      controller.fungiClient.trustDevice(TrustDeviceRequest(peerId: 'a')),
      throwsA(isA<grpc.GrpcError>()),
    );
    expect(daemon.grants, 0);
    expect(controller.daemonConnectionState.value.isConnected, isTrue);
    await controller.fungiClient.trustDevice(TrustDeviceRequest(peerId: 'a'));
    expect(daemon.grants, 1);
  });

  test(
    'an incompatible live version blocks Trust on the same socket',
    () async {
      bindExternal();
      await controller.fungiClient.version(Empty());
      daemon.coreVersion = '0.9.0';
      await expectLater(
        controller.fungiClient.trustDevice(TrustDeviceRequest(peerId: 'a')),
        throwsA(isA<grpc.GrpcError>()),
      );
      expect(daemon.grants, 0);
      expect(controller.daemonConnectionState.value.isFailed, isTrue);
      expect(controller.addressBook, isEmpty);
    },
  );

  test(
    'a different identity on the live snapshot socket fails closed',
    () async {
      bindExternal();
      daemon.id = 'replacement';
      await controller.refreshPeerDeviceServicesData(peerId: 'a');
      expect(daemon.blocked.isCompleted, isFalse);
      expect(controller.daemonConnectionState.value.isFailed, isTrue);
      expect(controller.addressBook, isEmpty);
    },
  );

  test(
    'lost external session clears stale data and rejects a different daemon',
    () async {
      int discoveries = 0;
      final old = controller.fungiClient;
      final c = FungiController(
        discoverDaemon: () async {
          discoveries++;
          return old;
        },
      );
      c.isDaemonEnabled.value = true;
      c.daemonManagedExternally.value = true;
      c.daemonConnectionState.value = DaemonConnectionState.connected;
      c.peerId.value = daemon.id;
      c.localServices.value = List.empty(growable: false);
      c.configFilePath.value = daemon.config;
      c.fungiClient = other;
      c.addressBook.add(DeviceInfo(peerId: 'a'));
      daemon.blocked.complete();
      await c.refreshAvailableServicesData();
      expect(c.peerRemoteServices, isNotEmpty);
      // Identity is unreachable on both the initial probe and recheck.
      daemon.failedProbes = 2;
      await c.refreshLocalServicesData();
      expect(c.daemonConnectionState.value, DaemonConnectionState.failed);
      expect(c.peerRemoteServices, isEmpty);
      expect(c.canDisconnectDaemonSession, isTrue);
      daemon.id = 'other';
      await c.retryConnection();
      expect(discoveries, 1);
      expect(c.daemonError.value, contains('device ID'));
      daemon.id = 'local';
      daemon.config = '/elsewhere/config.toml';
      await c.retryConnection();
      expect(c.daemonError.value, contains('configuration path'));
      daemon.config = c.configFilePath.value;
      daemon.coreVersion = '0.7.0';
      await c.retryConnection();
      expect(c.daemonError.value, contains('supports daemon 0.8.x'));
      expect(c.daemonConnectionState.value, DaemonConnectionState.failed);
      expect(discoveries, 3);
      expect(c.peerId.value, 'local');
      expect(c.daemonManager.isRunning, isFalse);
    },
  );

  for (final mutation in [true, false]) {
    test(
      'identity swap blocks ${mutation ? "Trust" : "reads"} before heartbeat',
      () async {
        controller.daemonManagedExternally.value = true;
        controller.daemonConnectionState.value =
            DaemonConnectionState.connected;
        controller.peerId.value = daemon.id;
        controller.configFilePath.value = daemon.config;
        controller.fungiClient = other;
        daemon.id = 'replacement';
        if (mutation) {
          await expectLater(
            controller.addTrustedDevice(DeviceInfo(peerId: 'a')),
            throwsA(isA<grpc.GrpcError>()),
          );
        } else {
          await controller.refreshAvailableServicesData();
        }
        expect(daemon.grants, 0);
        expect(
          controller.daemonConnectionState.value,
          DaemonConnectionState.failed,
        );
        expect(controller.peerRemoteServices, isEmpty);
        expect(controller.addressBook, isEmpty);
      },
    );
  }

  for (final web in [false, true]) {
    test(
      'second client detach leaves ${web ? "Web" : "TCP"} unconfirmed until user Copy',
      () async {
        daemon.blocked.complete();
        daemon.web = web;
        await controller.refreshAvailableServicesData();
        expect(await controller.confirmAccessForCopy('a', 'cache'), isTrue);
        expect(daemon.attached, isTrue);
        await other.detachServiceAccess(
          DetachServiceAccessRequest(peerId: 'a', serviceName: 'cache'),
        );
        controller.daemonConnectionState.value =
            DaemonConnectionState.connected;
        await controller.refreshServiceDirectory(peerId: 'a');
        final previous = controller.peerRemoteServices['a']!.single;
        expect(daemon.attached, isFalse);
        expect(daemon.attaches, 1);
        expect(previous.accessAttached, isFalse);
        expect(previous.unconfirmed, isTrue);
        expect(controller.remoteWebLaunchUri(previous), isNull);
        daemon.port = 25432;
        expect(await controller.confirmAccessForCopy('a', 'cache'), isTrue);
        expect(daemon.attaches, 2);
        final latest = controller.peerRemoteServices['a']!.single;
        expect(latest.usableLocalAccessEndpoint!.localPort, 25432);
        if (web) expect(controller.remoteWebLaunchUri(latest)!.port, 25432);
      },
    );
    testWidgets(
      'detach and refresh never resurrect saved ${web ? 'Web' : 'TCP'} ports',
      (tester) async {
        daemon.blocked.complete();
        daemon.web = web;
        final opened = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            opened.add(call.arguments['url'] as String);
            return true;
          },
        );
        await tester.pumpWidget(
          GetMaterialApp(
            builder: FlutterSmartDialog.init(),
            home: const Scaffold(),
          ),
        );
        addTearDown(Get.reset);
        final result = await tester.runAsync(() async {
          await controller.refreshAvailableServicesData();
          final peer = controller.peerRemoteServices;
          expect(peer['a']!.single.accessAttached, isFalse);
          expect(controller.remoteWebLaunchUri(peer['a']!.single), isNull);
          Future<void> connect(String id) => web
              ? controller.openRemoteWebService(
                  peerId: id,
                  serviceName: 'cache',
                )
              : controller.attachRemoteServiceAccess(
                  peerId: id,
                  serviceName: 'cache',
                );
          await connect('b');
          await connect('a');
          await controller.refreshAvailableServicesData();
          expect(peer['a']!.single.accessAttached, isTrue);
          await controller.detachRemoteServiceAccess(
            peerId: 'a',
            serviceName: 'cache',
          );
          await controller.refreshAvailableServicesData();
          expect(peer['a']!.single.accessAttached, isFalse);
          expect(peer['a']!.single.canShowAddress, isFalse);
          expect(controller.remoteWebLaunchUri(peer['a']!.single), isNull);
          expect(peer['b']!.single.accessAttached, isTrue);
          daemon.port = 15500;
          await connect('a');
          expect(daemon.attaches, 3);
          expect(peer['a']!.single.usableLocalAccessEndpoint!.localPort, 15500);
          if (web) expect(opened.last, 'http://127.0.0.1:15500/health');
          // Let the unawaited post-attach inventory RPC finish before
          // leaving the real I/O zone and shutting down the test channel.
          while (controller.peerDeviceServicesLoading.values.any((v) => v)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          return true;
        });
        expect(result, isTrue);
        await tester.pumpAndSettle();
        for (var i = 0; i < 4 && Get.isSnackbarOpen; i++) {
          unawaited(Get.closeCurrentSnackbar());
          await tester.pumpAndSettle();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pumpAndSettle();
        }
      },
    );
  }
}
