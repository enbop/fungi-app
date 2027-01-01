import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:fungi_app/app/build_info.dart';
import 'package:fungi_app/app/foreground_task.dart';
import 'package:fungi_app/app/launch_at_login_manager.dart';
import 'package:fungi_app/app/models/daemon_models.dart';
import 'package:fungi_app/app/models/daemon_compatibility.dart';
import 'package:fungi_app/app/models/service_apply_result.dart';
import 'package:fungi_app/ui/utils/service_apply_client.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pbgrpc.dart';
import 'package:fungi_app/ui/pages/settings/relay_settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:fungi_app/ui/utils/daemon_client.dart';
import 'package:fungi_app/ui/utils/daemon_service_manager.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

const deviceConnectionFailureMessage =
    'Could not connect to this device. It may be offline or may not trust this device.';

String remoteDeviceErrorMessage(Object error) {
  final message = error.toString();
  const connectionFailureMarkers = [
    deviceConnectionFailureMessage,
    'failed to refresh remote service before attaching access',
    'No connections available to peer',
    'Failed to open service-control stream',
    'Failed to write service-control request',
    'Failed to read service-control response',
    'connection is closed',
    'Connection reset by peer',
    'unexpected end of file',
    'DeadlineExceeded',
    'deadline exceeded',
  ];
  return connectionFailureMarkers.any(message.contains)
      ? deviceConnectionFailureMessage
      : message;
}

enum ThemeOption { light, dark, system }

extension ThemeOptionExtension on ThemeOption {
  String get name {
    switch (this) {
      case ThemeOption.light:
        return 'Light';
      case ThemeOption.dark:
        return 'Dark';
      case ThemeOption.system:
        return 'Follow System';
    }
  }

  ThemeMode get themeMode {
    switch (this) {
      case ThemeOption.light:
        return ThemeMode.light;
      case ThemeOption.dark:
        return ThemeMode.dark;
      case ThemeOption.system:
        return ThemeMode.system;
    }
  }
}

enum DaemonConnectionState { disabled, connecting, connected, failed }

extension DaemonConnectionStateExtension on DaemonConnectionState {
  bool get isDisabled => this == DaemonConnectionState.disabled;
  bool get isConnecting => this == DaemonConnectionState.connecting;
  bool get isConnected => this == DaemonConnectionState.connected;
  bool get isFailed => this == DaemonConnectionState.failed;
}

enum StartupPrivacyNoticeAction { continueLaunch, openRelaySettings }

class ExistingDaemonCheckResult {
  const ExistingDaemonCheckResult._({
    required this.isFound,
    required this.isCompatible,
    this.version = '',
  });

  const ExistingDaemonCheckResult.absent()
    : this._(isFound: false, isCompatible: false);

  const ExistingDaemonCheckResult.compatible(String version)
    : this._(isFound: true, isCompatible: true, version: version);

  const ExistingDaemonCheckResult.incompatible(String version)
    : this._(isFound: true, isCompatible: false, version: version);

  final bool isFound;
  final bool isCompatible;
  final String version;
}

class _DeviceServiceSnapshotResult {
  const _DeviceServiceSnapshotResult({
    required this.servicesJson,
    required this.source,
    required this.error,
  });

  final String servicesJson;
  final String source;
  final String error;
}

class FungiController extends GetxController {
  static const documentationUrl = 'https://fungi.rs/docs/intro';
  static const daemonDisabledStorageKey = 'daemon_disabled';
  static const _recipeRequestTimeout = Duration(seconds: 20);
  static const _serviceListRequestTimeout = Duration(seconds: 10);
  static const _deviceServiceSnapshotRequestTimeout = Duration(seconds: 10);
  static const _remotePeerServicesRequestTimeout = Duration(seconds: 8);

  FungiDaemonClient _client = fungiDaemonClientPlaceholder();
  FungiDaemonClient get fungiClient => _client;
  Object get sessionKey => (_session, peerId.value, configFilePath.value);
  StreamSubscription<grpc.ConnectionState>? _transportWatch;

  set fungiClient(FungiDaemonClient raw) {
    final generation = _session;
    final external = daemonManagedExternally.value;
    final expectedId = peerId.value;
    final expectedPath = configFilePath.value;
    late final SessionClient guarded;
    bool current() => generation == _session && identical(_client, guarded);

    Future<void> probe(FungiDaemonClient client) async {
      final options = grpc.CallOptions(timeout: const Duration(seconds: 3));
      final (version, id, path) = await (
        client.version(Empty(), options: options),
        client.peerId(Empty(), options: options),
        client.configFilePath(Empty(), options: options),
      ).wait;
      if (!current()) throw StateError('Daemon session changed');
      if (!_isCompatibleDaemonVersion(version.version) ||
          expectedId.isEmpty ||
          expectedPath.isEmpty ||
          id.peerId != expectedId ||
          path.configFilePath != expectedPath ||
          peerId.value != expectedId ||
          configFilePath.value != expectedPath) {
        _loseSession('The daemon identity, configuration or version changed.');
        throw StateError('Daemon identity mismatch');
      }
    }

    // A cancelled RPC can retire the HTTP/2 transport. Let gRPC reconnect to
    // the same endpoint and recheck only identity, never replay the failed RPC.
    Future<void>? checking;
    Future<void> recheck() {
      if (!current() || !external) return Future.value();
      return checking ??= probe(raw)
          .catchError((Object error) {
            if (current()) {
              _loseSession(
                'Cannot verify the original external daemon. Retry to reconnect.',
              );
            }
          })
          .whenComplete(() => checking = null);
    }

    Future<void> verify(FungiDaemonClient client) async {
      if (!current()) throw StateError('Daemon session changed');
      if (!external) return;
      if (checking != null) {
        await checking;
        if (!current()) throw StateError('Daemon session changed');
      }
      try {
        await probe(client);
      } catch (_) {
        await recheck();
        rethrow;
      }
    }

    guarded = SessionClient(raw, verify, recheck, (peer, name) {
      if (current()) _publishAccess(peer, name, const []);
    });
    _client = guarded;
    if (external) {
      _transportWatch = guarded.watchDisconnect(() => unawaited(recheck()));
    }
  }

  void _loseSession(String message) {
    _resetDirectory();
    _setDaemonError(message);
  }

  late final DaemonServiceManager daemonManager;

  final daemonConnectionState = DaemonConnectionState.disabled.obs;
  final daemonError = ''.obs;
  final connectedDaemonVersion = ''.obs;
  final connectedDaemonBuildDetails = ''.obs;
  final appVersion = _defaultAppVersion.obs;
  final appBuildVersion = ''.obs;
  final appBuildDetails = ''.obs;

  final peerId = ''.obs;
  final hostname = ''.obs;
  final configFilePath = ''.obs;
  final logDirPath = ''.obs;
  final isDaemonEnabled = false.obs;
  final daemonManagedExternally = false.obs;

  final _storage = GetStorage();
  static const _favorites = 'favorite_service_ids';
  static const _favoriteOwner = 'favorite_service_owner';

  // The first verified daemon keeps the original list, including upgrades
  // from a build without owner metadata. A restart can change the RPC port
  // and session generation, but neither is part of this durable identity.
  String get _profile => jsonEncode([peerId.value, configFilePath.value]);

  String get _favoritesKey {
    final owner = _storage.read<String>(_favoriteOwner);
    return owner == null || owner == _profile
        ? _favorites
        : '$_favorites:$_profile';
  }

  Set<String> get favoriteServiceIds => peerId.value.isEmpty
      ? <String>{}
      : _storage.read<List>(_favoritesKey)?.whereType<String>().toSet() ??
            <String>{};

  void setServiceFavorite(Object session, String id, bool active) {
    if (session != sessionKey ||
        peerId.value.isEmpty ||
        !daemonConnectionState.value.isConnected) {
      return;
    }

    // Read/modify/publish synchronously, before a remount or another tap.
    // GetStorage updates memory immediately and queues whole-box flushes in
    // order. Never replace the list with a widget's potentially stale copy.
    final ids = favoriteServiceIds;
    if (!(active ? ids.add(id) : ids.remove(id))) return;
    if (!_storage.hasData(_favoriteOwner)) {
      _storage.writeInMemory(_favoriteOwner, _profile);
    }
    unawaited(_storage.write(_favoritesKey, ids.toList(growable: false)));
  }

  final _themeKey = 'theme_option';
  final _daemonDisabledKey = daemonDisabledStorageKey;
  final _launchAtLoginHideToTrayKey = LaunchAtLoginManager.hideToTrayStorageKey;
  final _startupNoticeVersionKey = 'startup_notice_version';
  static const _startupNoticeCurrentVersion = 'relay-privacy-v1';
  static const _defaultAppVersion = '0.8.1';

  final currentTheme = ThemeOption.system.obs;
  final preventClose = false.obs;
  final launchAtLoginSupported = false.obs;
  final launchAtLoginEnabled = false.obs;
  final launchAtLoginRequiresApproval = false.obs;
  final launchAtLoginHideToTray = true.obs;
  final launchAtLoginLoading = false.obs;
  final trustedDevices = <DeviceInfo>[].obs;
  final addressBook = <DeviceInfo>[].obs;
  final localServices = <LocalServiceView>[].obs;
  final peerRemoteServices = <String, List<RemoteServiceListEntryView>>{}.obs;
  final peerDeviceServices = <String, List<LocalServiceView>>{}.obs;
  final peerDeviceServicesLoading = <String, bool>{}.obs;
  final peerDeviceServicesErrors = <String, String>{}.obs;
  final peerConnections = <String, List<ConnectionSnapshot>>{}.obs;

  final localServicesLoading = false.obs;
  final availableServicesLoading = false.obs;
  final nodeManagementLoading = false.obs;
  final localServicePendingActions = <String, String>{}.obs;
  final remoteServicePendingActions = <String, String>{}.obs;

  final localServicesError = ''.obs;
  final availableServicesError = ''.obs;
  final nodeManagementError = ''.obs;
  final checkingConnections = false.obs;
  // A live inventory can become actionable while slower peers are still
  // starting up. The connection list must independently confirm the peer.
  final _startupReady = <String>{}.obs;
  bool waitingForInitialServices(String peerId) =>
      checkingConnections.value && !_startupReady.contains(peerId);

  final _accessErrors = <String>{}.obs;
  bool accessSettingsFailedForPeer(String peerId) =>
      _accessErrors.contains(peerId);
  Future<void>? _directoryRefresh;
  String? _refreshPeer;
  // Full refreshes and post-action refreshes overlap. Only the latest request
  // for each peer may publish its snapshot, including errors and loading state.
  final _accessRequests = <String, Object>{};
  final _inventoryRequests = <String, Object>{};
  int _loadingAccessRequests = 0;
  int _localRequest = 0;
  int _nodeRequest = 0;
  int _addressBookRequest = 0;
  Timer? _sessionCheck;
  int _session = 0;
  int _trustedRequest = 0;
  final Future<FungiDaemonClient> Function() _discoverDaemon;
  final relayConfig = const RelayConfigView.empty().obs;
  final relayConfigLoading = false.obs;
  final relayConfigError = ''.obs;
  final relayConfigNotice = ''.obs;

  FungiController({
    Future<FungiDaemonClient> Function() discoverDaemon = getFungiClient,
  }) : _discoverDaemon = discoverDaemon {
    daemonManager = DaemonServiceManager.create();
  }

  @override
  void onInit() {
    super.onInit();
    loadThemeOption();
    loadLaunchAtLoginHideToTray();

    if (Platform.isAndroid) {
      FlutterForegroundTask.addTaskDataCallback(onReceiveTaskData);
      setDaemonProcessExitCallback(_onDaemonProcessExit);
    } else {
      setDesktopDaemonProcessExitCallback(_onDaemonProcessExit);
    }

    _initializeAppVersionAndDaemon();
    unawaited(loadLaunchAtLoginStatus());
  }

  Future<void> _initializeAppVersionAndDaemon() async {
    await _loadAppVersion();
    await _initializeAndStartDaemon();
  }

  Future<void> _initializeAndStartDaemon() async {
    await loadDaemonEnabledState();

    if (isDaemonEnabled.value && !daemonManager.isRunning) {
      await startDaemon();
    } else if (isDaemonEnabled.value) {
      await initFungi();
    } else {
      await refreshRelayConfig();
    }
  }

  @override
  void onClose() {
    _closeDirectorySession();
    if (Platform.isAndroid) {
      FlutterForegroundTask.removeTaskDataCallback(onReceiveTaskData);
      setDaemonProcessExitCallback(null);
    } else {
      setDesktopDaemonProcessExitCallback(null);
    }
    super.onClose();
  }

  void _onDaemonProcessExit(int exitCode) {
    if (!isDaemonEnabled.value) {
      return;
    }

    unawaited(_handleDaemonProcessCrash(exitCode));
  }

  Future<void> _handleDaemonProcessCrash(int exitCode) async {
    await daemonManager.stop();
    isDaemonEnabled.value = false;
    saveDaemonEnabledState(false);
    daemonConnectionState.value = DaemonConnectionState.failed;
    _resetDirectory();
    daemonError.value = 'Daemon process crashed (exit code: $exitCode)';

    Get.snackbar(
      'Daemon crashed',
      'Daemon process exited with code $exitCode',
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 5),
    );
  }

  Future<void> toggleDaemon() async {
    if (isDaemonEnabled.value) {
      if (daemonManagedExternally.value) {
        await disconnectDaemonSession();
        return;
      }
      await stopDaemon();
    } else {
      await startDaemon(showPrivacyNotice: true);
    }
  }

  Future<void> startDaemon({bool showPrivacyNotice = false}) async {
    try {
      daemonError.value = '';

      final existingDaemon = await _checkExistingDaemonCompatibility();
      if (existingDaemon.isCompatible) {
        isDaemonEnabled.value = true;
        saveDaemonEnabledState(true);
        daemonManagedExternally.value = true;
        connectedDaemonVersion.value = existingDaemon.version;
        await initFungi();
        return;
      }

      if (existingDaemon.isFound) {
        final message = _buildIncompatibleDaemonMessage(existingDaemon.version);
        isDaemonEnabled.value = false;
        saveDaemonEnabledState(false);
        daemonManagedExternally.value = false;
        daemonConnectionState.value = DaemonConnectionState.disabled;
        daemonError.value = message;
        if (showPrivacyNotice) {
          await _showIncompatibleDaemonDialog(existingDaemon.version);
        }
        return;
      }

      if (showPrivacyNotice) {
        final shouldContinue = await _maybeShowStartupPrivacyNotice();
        if (!shouldContinue) {
          return;
        }
      }

      // For Android, check notification permission before starting
      if (Platform.isAndroid) {
        final hasPermission = await _checkAndRequestNotificationPermission();
        if (!hasPermission) {
          // User cancelled or denied permission
          return;
        }
      }

      final success = await daemonManager.start();
      isDaemonEnabled.value = success;
      daemonManagedExternally.value = false;
      saveDaemonEnabledState(success);

      if (success) {
        await initFungi();
      } else {
        _setDaemonError('Failed to start daemon service');
      }
    } catch (e) {
      debugPrint('Failed to start daemon: $e');
      _setDaemonError(e.toString());
    }
  }

  /// Check and request notification permission for Android
  /// Returns true if permission is granted or user confirmed to proceed
  /// Returns false if user cancelled
  Future<bool> _checkAndRequestNotificationPermission() async {
    final notificationPermission =
        await FlutterForegroundTask.checkNotificationPermission();

    // If already granted, proceed directly
    if (notificationPermission == NotificationPermission.granted) {
      return true;
    }

    // Show dialog to inform user about notification permission
    bool? userConfirmed = await SmartDialog.show<bool>(
      builder: (context) {
        return AlertDialog(
          title: const Text('Notification Permission Required'),
          content: const Text(
            'Background service requires notification permission to run properly. '
            'Without this permission, the service may not work correctly.\n\n'
            'Please grant notification permission when prompted.',
          ),
          actions: [
            TextButton(
              onPressed: () => SmartDialog.dismiss(result: false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => SmartDialog.dismiss(result: true),
              child: const Text('Continue'),
            ),
          ],
        );
      },
    );

    // User cancelled
    if (userConfirmed != true) {
      return false;
    }

    // Request permission
    await FlutterForegroundTask.requestNotificationPermission();

    // Return true to proceed even if permission is denied
    // The service might still work without notification
    return true;
  }

  void _setDaemonError(String error) {
    daemonConnectionState.value = DaemonConnectionState.failed;
    daemonError.value = error;
  }

  Future<void> stopDaemon() async {
    try {
      if (daemonManagedExternally.value) {
        await disconnectDaemonSession();
        return;
      }

      await daemonManager.stop();
      isDaemonEnabled.value = false;
      saveDaemonEnabledState(false);
      daemonManagedExternally.value = false;
      _clearDaemonState();
      await refreshRelayConfig();
    } catch (e) {
      debugPrint('Failed to stop daemon: $e');
    }
  }

  Future<void> disconnectDaemonSession() async {
    isDaemonEnabled.value = false;
    saveDaemonEnabledState(false);
    daemonManagedExternally.value = false;
    _clearDaemonState();
    await refreshRelayConfig();
  }

  Future<void> restartDaemon() async {
    if (daemonManagedExternally.value) {
      Get.snackbar(
        'Restart required',
        'Connected daemon is managed outside the app. Please restart it manually.',
      );
      return;
    }

    final wasEnabled = isDaemonEnabled.value;
    if (!wasEnabled) {
      return;
    }

    await stopDaemon();
    isDaemonEnabled.value = true;
    saveDaemonEnabledState(true);
    await startDaemon();
  }

  void _closeDirectorySession() {
    ++_session;
    unawaited(_transportWatch?.cancel());
    _transportWatch = null;
    _sessionCheck?.cancel();
    unawaited(closeFungiClient(fungiClient));
    _client = fungiDaemonClientPlaceholder();
    ++_trustedRequest;
    ++_localRequest;
    ++_nodeRequest;
    ++_addressBookRequest;
    _accessRequests.clear();
    _inventoryRequests.clear();
    _startupReady.clear();
    _directoryRefresh = null;
  }

  void _resetDirectory() {
    _closeDirectorySession();
    _accessErrors.clear();
    checkingConnections.value = false;
    localServicesError.value = '';
    availableServicesError.value = '';
    nodeManagementError.value = '';
    _loadingAccessRequests = 0;
    availableServicesLoading.value = false;
    remoteServicePendingActions.clear();
    localServicePendingActions.clear();
    localServicesLoading.value = false;
    nodeManagementLoading.value = false;
    localServices.value = [];
    peerConnections.clear();
    peerDeviceServices.clear();
    peerDeviceServicesLoading.clear();
    peerDeviceServicesErrors.clear();
    peerRemoteServices.clear();
    trustedDevices.value = [];
    addressBook.value = [];
  }

  // External daemons can restart on a new port without a process-exit signal.
  // Retry goes through initFungi and discovers the endpoint again.
  Future<void> _handleSessionError(
    Object error,
    FungiDaemonClient client,
  ) async {
    if (identical(client, fungiClient) &&
        client is SessionClient &&
        daemonManagedExternally.value &&
        daemonConnectionState.value.isConnected &&
        error is grpc.GrpcError &&
        error.code == grpc.StatusCode.unavailable) {
      await client.recheck();
    }
  }

  Future<void> _checkExternalDaemon(FungiDaemonClient client) async {
    if (client != fungiClient || !daemonManagedExternally.value) return;
    try {
      if (client is SessionClient) await client.verify();
    } catch (_) {
      // verify already checked the original endpoint before failing closed.
    }
  }

  void _watchExternalDaemon() {
    _sessionCheck?.cancel();
    if (!daemonManagedExternally.value) return;
    final client = fungiClient;
    _sessionCheck = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _checkExternalDaemon(client),
    );
  }

  void _clearDaemonState() {
    _resetDirectory();
    daemonConnectionState.value = DaemonConnectionState.disabled;
    daemonError.value = '';
    connectedDaemonVersion.value = '';
    connectedDaemonBuildDetails.value = '';
    peerId.value = '';
    hostname.value = '';
    configFilePath.value = '';
    logDirPath.value = '';
  }

  String get daemonLifecycleLabel {
    if (!isDaemonEnabled.value || daemonConnectionState.value.isDisabled) {
      return 'Disconnected';
    }
    return daemonManagedExternally.value
        ? 'User-managed daemon'
        : 'App-managed daemon';
  }

  String get daemonSessionSummary {
    if (daemonConnectionState.value.isFailed) return 'Daemon connection lost.';
    if (daemonManagedExternally.value) {
      final version = connectedDaemonVersion.value.trim();
      return version.isEmpty
          ? 'Connected to a daemon started outside the app.'
          : 'Connected to an external daemon ($version).';
    }

    return 'The app starts and stops this daemon session.';
  }

  bool get canStopDaemon =>
      isDaemonEnabled.value && !daemonManagedExternally.value;

  bool get canDisconnectDaemonSession =>
      isDaemonEnabled.value && daemonManagedExternally.value;

  String _deriveLogDirPath(String configPath) {
    if (configPath.isEmpty) {
      return '';
    }

    return p.join(File(configPath).parent.path, 'logs');
  }

  void saveDaemonEnabledState(bool enabled) {
    _storage.write(_daemonDisabledKey, !enabled);
  }

  Future<void> loadDaemonEnabledState() async {
    final savedState = _storage.read(_daemonDisabledKey);
    final isDisabled = savedState is bool ? savedState : false;
    final userWantsEnabled = !isDisabled;

    if (daemonManager is MobileDaemonServiceManager) {
      final manager = daemonManager as MobileDaemonServiceManager;
      final isRunning = await manager.isRunningAsync;

      // If service is running, enable it regardless of saved state
      // Otherwise, use the user's saved preference
      isDaemonEnabled.value = isRunning || userWantsEnabled;

      // Update daemon connection state based on service running state
      daemonConnectionState.value = isRunning
          ? DaemonConnectionState.connecting
          : DaemonConnectionState.disabled;
    } else {
      // Desktop platform
      isDaemonEnabled.value = userWantsEnabled;
    }
  }

  void loadThemeOption() {
    final savedTheme = _storage.read(_themeKey);
    if (savedTheme != null) {
      currentTheme.value = ThemeOption.values[savedTheme];
    }
  }

  void changeTheme(ThemeOption option) {
    currentTheme.value = option;
    Get.changeThemeMode(option.themeMode);
    _storage.write(_themeKey, option.index);
  }

  void loadLaunchAtLoginHideToTray() {
    final saved = _storage.read(_launchAtLoginHideToTrayKey);
    launchAtLoginHideToTray.value = saved is bool ? saved : true;
  }

  Future<void> setLaunchAtLoginHideToTray(bool enabled) async {
    launchAtLoginHideToTray.value = enabled;
    await _storage.write(_launchAtLoginHideToTrayKey, enabled);

    if (Platform.isWindows && launchAtLoginEnabled.value) {
      await setLaunchAtLoginEnabled(true);
    }
  }

  Future<void> loadLaunchAtLoginStatus() async {
    if (!LaunchAtLoginManager.isSupportedPlatform) {
      launchAtLoginSupported.value = false;
      launchAtLoginEnabled.value = false;
      launchAtLoginRequiresApproval.value = false;
      return;
    }

    launchAtLoginLoading.value = true;

    try {
      final status = await LaunchAtLoginManager.getStatus();
      launchAtLoginSupported.value = status.supported;
      launchAtLoginEnabled.value = status.enabled;
      launchAtLoginRequiresApproval.value = status.requiresApproval;
    } catch (e) {
      launchAtLoginSupported.value = false;
      launchAtLoginEnabled.value = false;
      launchAtLoginRequiresApproval.value = false;
      debugPrint('Failed to load launch-at-login status: $e');
    } finally {
      launchAtLoginLoading.value = false;
    }
  }

  Future<void> setLaunchAtLoginEnabled(bool enabled) async {
    if (!LaunchAtLoginManager.isSupportedPlatform ||
        launchAtLoginLoading.value) {
      return;
    }

    launchAtLoginLoading.value = true;

    try {
      final status = await LaunchAtLoginManager.setEnabled(
        enabled,
        hideToTray: launchAtLoginHideToTray.value,
      );
      launchAtLoginSupported.value = status.supported;
      launchAtLoginEnabled.value = status.enabled;
      launchAtLoginRequiresApproval.value = status.requiresApproval;

      if (enabled && status.requiresApproval) {
        SmartDialog.showToast(
          'macOS requires approval in System Settings > General > Login Items.',
        );
      }
    } catch (e) {
      debugPrint('Failed to update launch-at-login status: $e');
      SmartDialog.showToast('Failed to update launch at login: $e');
      await loadLaunchAtLoginStatus();
    } finally {
      launchAtLoginLoading.value = false;
    }
  }

  Future<void> updateTrustedDevices() async {
    final request = ++_trustedRequest;
    final result = await fungiClient.listTrustedDevices(
      Empty(),
      options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
    );
    if (request == _trustedRequest) trustedDevices.value = result.devices;
  }

  Future<void> updateAddressBook() async {
    final request = ++_addressBookRequest;
    final result = await fungiClient.listDevices(
      Empty(),
      options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
    );
    if (request != _addressBookRequest) return;
    addressBook.value = result.devices;
    final saved = addressBook.map((peer) => peer.peerId).toSet();
    _accessRequests.removeWhere((id, _) => !saved.contains(id));
    _inventoryRequests.removeWhere((id, _) => !saved.contains(id));
    peerDeviceServicesLoading.removeWhere((id, _) => !saved.contains(id));
    peerDeviceServicesErrors.removeWhere((id, _) => !saved.contains(id));
    _startupReady.retainAll(saved);
    _accessErrors.retainAll(saved);
    _syncAvailableServicesError();
  }

  Future<void> addTrustedDevice(DeviceInfo peerInfo) async {
    final client = fungiClient;
    await client.trustDevice(TrustDeviceRequest()..peerId = peerInfo.peerId);

    if (client != fungiClient) return;
    try {
      await persistDeviceMetadata(peerInfo);
    } catch (e) {
      debugPrint('Device trust succeeded, but saving its details failed: $e');
      try {
        await updateTrustedDevices();
      } catch (refreshError) {
        debugPrint(
          'Failed to refresh trusted devices after partial success: '
          '$refreshError',
        );
      }
      Get.snackbar(
        'Trusted with incomplete details',
        'Device trust succeeded, but saving its details failed: $e',
      );
      return;
    }

    try {
      await Future.wait([updateAddressBook(), updateTrustedDevices()]);
    } catch (e) {
      debugPrint('Failed to refresh local lists after trusting device: $e');
      Get.snackbar(
        'Trusted device saved',
        'Device was trusted and its details were saved, but refreshing the lists failed: $e',
      );
    }

    // Remote refresh is deliberately left in the background so the dialog is
    // not held open by an unavailable or untrusted peer.
    unawaited(refreshNodeManagementData());
  }

  Future<void> removeTrustedDevice(String peerId) async {
    await fungiClient.untrustDevice(UntrustDeviceRequest()..peerId = peerId);
    await updateTrustedDevices();
  }

  Future<void> persistDeviceMetadata(DeviceInfo peerInfo) async {
    await fungiClient.updateDevice(UpdateDeviceRequest()..device = peerInfo);
  }

  Future<void> updateAddressBookPeer(DeviceInfo peerInfo) async {
    await persistDeviceMetadata(peerInfo);
    await updateAddressBook();
  }

  Future<void> saveAddressBookPeer(DeviceInfo peerInfo) async {
    try {
      await updateAddressBookPeer(peerInfo);
      await updateTrustedDevices();
      Get.snackbar('Success', 'Device saved');
      unawaited(refreshNodeManagementData());
    } catch (e) {
      Get.snackbar('Save failed', '$e');
      rethrow;
    }
  }

  Future<void> removeAddressBookPeer(String peerId) async {
    await fungiClient.removeDevice(RemoveDeviceRequest()..peerId = peerId);
    await updateAddressBook();
  }

  Future<void> deleteDevice(String peerId) async {
    try {
      await removeAddressBookPeer(peerId);
      // RemoveDevice also revokes trust and forgets the device's accesses.
      ++_trustedRequest;
      trustedDevices.value = trustedDevices
          .where((device) => device.peerId != peerId)
          .toList();
      peerRemoteServices.remove(peerId);
      final nextDeviceServices = Map<String, List<LocalServiceView>>.from(
        peerDeviceServices,
      )..remove(peerId);
      peerDeviceServices.value = nextDeviceServices;

      final nextDeviceServicesLoading = Map<String, bool>.from(
        peerDeviceServicesLoading,
      )..remove(peerId);
      peerDeviceServicesLoading.value = nextDeviceServicesLoading;

      final nextDeviceServicesErrors = Map<String, String>.from(
        peerDeviceServicesErrors,
      )..remove(peerId);
      peerDeviceServicesErrors.value = nextDeviceServicesErrors;

      final nextConnections = Map<String, List<ConnectionSnapshot>>.from(
        peerConnections,
      )..remove(peerId);
      peerConnections.value = nextConnections;

      Get.snackbar('Success', 'Device deleted');
      unawaited(refreshAvailableServicesData());
    } catch (e) {
      Get.snackbar('Delete failed', '$e');
      rethrow;
    }
  }

  Future<void> initFungi() async {
    if (!isDaemonEnabled.value) {
      daemonConnectionState.value = DaemonConnectionState.disabled;
      daemonError.value = '';
      return;
    }

    _resetDirectory();
    final session = _session;
    final external = daemonManagedExternally.value;
    final recovering = external && peerId.value.isNotEmpty;
    final attempts = external ? 1 : 5;
    daemonConnectionState.value = DaemonConnectionState.connecting;
    daemonError.value = '';

    for (int i = 0; i < attempts; i++) {
      FungiDaemonClient? candidate;
      try {
        candidate = await _discoverDaemon();
        final options = grpc.CallOptions(timeout: const Duration(seconds: 3));
        final version = await candidate.version(Empty(), options: options);
        if (!_isCompatibleDaemonVersion(version.version)) {
          throw StateError(_buildIncompatibleDaemonMessage(version.version));
        }
        final id = (await candidate.peerId(Empty(), options: options)).peerId;
        final path = (await candidate.configFilePath(
          Empty(),
          options: options,
        )).configFilePath;
        if (external &&
            (id.isEmpty ||
                path.isEmpty ||
                (peerId.value.isNotEmpty && peerId.value != id) ||
                (configFilePath.value.isNotEmpty &&
                    configFilePath.value != path))) {
          throw StateError(
            'The device ID or configuration path changed. Reconnect the original daemon.',
          );
        }
        final host = (await candidate.hostname(
          Empty(),
          options: options,
        )).hostname;
        if (session != _session) {
          await closeFungiClient(candidate);
          return;
        }
        unawaited(closeFungiClient(fungiClient));
        peerId.value = id;
        configFilePath.value = path;
        if (id.isNotEmpty &&
            _storage.hasData(_favorites) &&
            !_storage.hasData(_favoriteOwner)) {
          unawaited(_storage.write(_favoriteOwner, _profile));
        }
        fungiClient = candidate;
        hostname.value = host;
        connectedDaemonVersion.value = version.version;
        connectedDaemonBuildDetails.value = _buildDaemonDetailsLabel(version);
        daemonConnectionState.value = DaemonConnectionState.connected;
        break;
      } catch (e) {
        if (candidate != null) await closeFungiClient(candidate);
        if (session != _session) return;
        if (i + 1 < attempts) {
          await Future.delayed(Duration(seconds: i + 1));
          if (session != _session) return;
          continue;
        }
        _setDaemonError(
          external && e is! StateError
              ? 'External daemon unavailable. Start it and retry.'
              : e.toString(),
        );
        if (!external) await _handleStartupFailureAndStopService(e.toString());
        return;
      }
    }

    try {
      logDirPath.value = _deriveLogDirPath(configFilePath.value);
      checkingConnections.value = true;
      await updateTrustedDevices();
      if (session != _session) return;
      await updateAddressBook();
      if (session != _session) return;
      await refreshRelayConfig();
      if (session != _session) return;
      await Future.wait([
        refreshLocalServicesData(),
        refreshAvailableServicesData(cached: true),
        refreshPeerDeviceServicesData(cached: true),
        refreshNodeManagementData(refreshDeviceServices: false),
      ]);
      if (session != _session || !daemonConnectionState.value.isConnected) {
        return;
      }
      _watchExternalDaemon();
      unawaited(
        _refreshLiveDirectory(recovering).whenComplete(() {
          if (session == _session) {
            checkingConnections.value = false;
            _startupReady.clear();
          }
        }),
      );
    } catch (e) {
      if (session != _session) return;
      _resetDirectory();
      _setDaemonError(e.toString());
      debugPrint('Failed to init, error: $e');
    }
  }

  Future<void> _refreshLiveDirectory(bool recovering) async {
    final client = fungiClient;
    await refreshPeerDeviceServicesData();
    if (client != fungiClient || !daemonConnectionState.value.isConnected) {
      return;
    }
    // A live lookup can establish a connection after the cached startup pass.
    await refreshNodeManagementData(refreshDeviceServices: false);
    // Peer discovery may lag behind the local RPC socket after a restart.
    // Re-read once, unless another refresh/session has already taken over.
    if (!recovering ||
        client != fungiClient ||
        !addressBook.any((p) => connectionsForPeer(p.peerId).isEmpty)) {
      return;
    }
    final request = _nodeRequest;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (client == fungiClient &&
        request == _nodeRequest &&
        !nodeManagementLoading.value) {
      await refreshNodeManagementData();
    }
  }

  Future<void> refreshRelayConfig() async {
    relayConfigLoading.value = true;
    relayConfigError.value = '';
    relayConfigNotice.value = '';

    try {
      if (daemonConnectionState.value.isConnected) {
        try {
          final response = await fungiClient.getRelayConfig(
            Empty(),
            options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
          );
          relayConfig.value = RelayConfigView(
            relayEnabled: response.relayEnabled,
            useCommunityRelays: response.useCommunityRelays,
            customRelayAddresses: response.customRelayAddresses.toList(
              growable: false,
            ),
            effectiveRelayAddresses: response.effectiveRelayAddresses
                .map(
                  (entry) => RelayEffectiveAddressView(
                    address: entry.address,
                    source: entry.source,
                  ),
                )
                .toList(growable: false),
          );
        } catch (error) {
          if (!_isUnimplementedGrpcError(error)) {
            rethrow;
          }

          relayConfig.value = await _readRelayConfigFromCli();
          relayConfigNotice.value =
              'This daemon does not expose relay settings over gRPC yet. Showing local config only.';
        }
      } else {
        relayConfig.value = await _readRelayConfigFromCli();
      }
    } catch (e) {
      relayConfigError.value = _friendlyRelayFailureMessage(e);
      debugPrint(relayConfigError.value);
    } finally {
      relayConfigLoading.value = false;
    }
  }

  Future<void> setRelayEnabled(bool enabled) async {
    await _applyRelayConfigChange(
      onlineAction: () =>
          fungiClient.setRelayEnabled(RelayEnabledRequest()..enabled = enabled),
      offlineArgs: [
        enabled ? 'relay' : 'relay',
        enabled ? 'enable' : 'disable',
      ],
      successMessage: enabled ? 'Relay enabled' : 'Relay disabled',
    );
  }

  Future<void> setUseCommunityRelays(bool enabled) async {
    await _applyRelayConfigChange(
      onlineAction: () => fungiClient.setUseCommunityRelays(
        UseCommunityRelaysRequest()..enabled = enabled,
      ),
      offlineArgs: ['relay', 'use-community', enabled ? 'on' : 'off'],
      successMessage: enabled
          ? 'Community relay enabled'
          : 'Community relay disabled',
    );
  }

  Future<void> addCustomRelayAddress(String address) async {
    await _applyRelayConfigChange(
      onlineAction: () => fungiClient.addCustomRelayAddress(
        RelayAddressRequest()..address = address,
      ),
      offlineArgs: ['relay', 'add', address],
      successMessage: 'Custom relay added',
    );
  }

  Future<void> removeCustomRelayAddress(String address) async {
    await _applyRelayConfigChange(
      onlineAction: () => fungiClient.removeCustomRelayAddress(
        RelayAddressRequest()..address = address,
      ),
      offlineArgs: ['relay', 'remove', address],
      successMessage: 'Custom relay removed',
    );
  }

  Future<void> _applyRelayConfigChange({
    required Future<dynamic> Function() onlineAction,
    required List<String> offlineArgs,
    required String successMessage,
  }) async {
    try {
      var usedCliFallback = false;
      if (daemonConnectionState.value.isConnected) {
        try {
          await onlineAction();
        } catch (error) {
          if (!_isUnimplementedGrpcError(error)) {
            rethrow;
          }

          usedCliFallback = true;
          await _runRelayCliCommand(offlineArgs);
        }
      } else {
        await _runRelayCliCommand(offlineArgs);
      }
      await refreshRelayConfig();
      Get.snackbar(
        successMessage,
        usedCliFallback
            ? 'Relay config saved through the local config file. Restart the daemon to apply changes.'
            : 'Relay config updated. Restart daemon to fully apply changes.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (e) {
      Get.snackbar('Relay update failed', _friendlyRelayFailureMessage(e));
    }
  }

  Future<void> openRelaySettingsDialog() async {
    await refreshRelayConfig();
  }

  Future<ExistingDaemonCheckResult> _checkExistingDaemonCompatibility() async {
    final client = await tryGetFungiClient();
    if (client == null) {
      return const ExistingDaemonCheckResult.absent();
    }

    try {
      final version = (await client.version(Empty())).version;
      if (_isCompatibleDaemonVersion(version)) {
        return ExistingDaemonCheckResult.compatible(version);
      }

      return ExistingDaemonCheckResult.incompatible(version);
    } catch (_) {
      return const ExistingDaemonCheckResult.absent();
    } finally {
      await closeFungiClient(client);
    }
  }

  Future<bool> _maybeShowStartupPrivacyNotice() async {
    final shownVersion = _storage.read(_startupNoticeVersionKey) as String?;
    if (shownVersion == _startupNoticeCurrentVersion) {
      return true;
    }

    final completer = Completer<bool>();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final action = await Get.dialog<StartupPrivacyNoticeAction>(
        AlertDialog(
          title: const Text('Network Relay Notice'),
          content: const Text(
            'Fungi may use community relay servers to improve connectivity across NATs and restricted networks. \n\nRelay servers may observe your local addresses and network metadata. \n\nYou can change this in Settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(
                result: StartupPrivacyNoticeAction.openRelaySettings,
              ),
              child: const Text('Open Relay Settings'),
            ),
            FilledButton(
              onPressed: () =>
                  Get.back(result: StartupPrivacyNoticeAction.continueLaunch),
              child: const Text('Continue'),
            ),
          ],
        ),
        barrierDismissible: true,
      );

      _storage.write(_startupNoticeVersionKey, _startupNoticeCurrentVersion);

      if (action == StartupPrivacyNoticeAction.openRelaySettings) {
        await openRelaySettingsDialog();
        final context = Get.context;
        if (context != null && context.mounted) {
          await showRelaySettingsDialog(context);
        }
        completer.complete(false);
        return;
      }

      await refreshRelayConfig();
      completer.complete(true);
    });

    return completer.future;
  }

  Future<void> resetStartupPrivacyNoticeForDebug() async {
    await _storage.remove(_startupNoticeVersionKey);
    Get.snackbar(
      'Startup notice reset',
      'The relay notice will appear again the next time you manually start the daemon.',
      snackPosition: SnackPosition.BOTTOM,
    );
  }

  Future<void> _loadAppVersion() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final version = packageInfo.version.trim();
      if (version.isNotEmpty) {
        appVersion.value = version;
      }
      appBuildVersion.value = _buildAppVersionLabel(packageInfo);
      appBuildDetails.value = _buildAppDetailsLabel(packageInfo);
    } catch (error) {
      debugPrint('Failed to load app version: $error');
      appVersion.value = _defaultAppVersion;
      appBuildVersion.value =
          '${AppBuildInfo.channelLabel} $_defaultAppVersion';
      appBuildDetails.value =
          'App\n'
          'Name: ${AppBuildInfo.appName}\n'
          'Channel: ${AppBuildInfo.channelLabel}\n'
          'Version: $_defaultAppVersion\n'
          'Commit: ${AppBuildInfo.commitLabel}\n'
          'Built: ${AppBuildInfo.buildTimeLabel}';
    }
  }

  String _buildAppVersionLabel(PackageInfo packageInfo) {
    final version = packageInfo.version.trim().isEmpty
        ? _defaultAppVersion
        : packageInfo.version.trim();
    final buildNumber = packageInfo.buildNumber.trim();
    final versionWithBuild = buildNumber.isEmpty
        ? version
        : '$version+$buildNumber';
    return '${AppBuildInfo.channelLabel} $versionWithBuild';
  }

  String _buildAppDetailsLabel(PackageInfo packageInfo) {
    final version = packageInfo.version.trim().isEmpty
        ? _defaultAppVersion
        : packageInfo.version.trim();
    final buildNumber = packageInfo.buildNumber.trim();
    final packageName = packageInfo.packageName.trim();

    return [
      'App',
      'Name: ${AppBuildInfo.appName}',
      'Channel: ${AppBuildInfo.channelLabel}',
      'Version: $version',
      if (buildNumber.isNotEmpty) 'Build: $buildNumber',
      if (packageName.isNotEmpty) 'App ID: $packageName',
      'Commit: ${AppBuildInfo.commitLabel}',
      'Built: ${AppBuildInfo.buildTimeLabel}',
    ].join('\n');
  }

  String get versionDetails {
    final daemonDetails = connectedDaemonBuildDetails.value.trim();
    if (daemonDetails.isEmpty) {
      return '${appBuildDetails.value}\n\n${_buildDaemonUnavailableLabel()}';
    }
    return '${appBuildDetails.value}\n\n$daemonDetails';
  }

  String _buildDaemonDetailsLabel(VersionResponse response) {
    final values = [
      'Daemon',
      'Name: fungi',
      'Channel: ${_buildInfoValue(response.channel)}',
      'Version: ${_buildInfoValue(response.version)}',
      'Commit: ${_buildInfoValue(response.commit)}',
      'Built: ${_buildInfoValue(response.buildTime)}',
      'Default config: ${_buildInfoValue(response.defaultFungiDir)}',
      'Default gRPC: ${_buildInfoValue(response.defaultRpcAddress)}',
    ];
    return values.join('\n');
  }

  String _buildDaemonUnavailableLabel() {
    final state = daemonConnectionState.value;
    if (state.isDisabled) {
      return 'Daemon\nStatus: Not connected';
    }
    if (state.isConnecting) {
      return 'Daemon\nStatus: Connecting';
    }
    if (state.isFailed) {
      final error = daemonError.value.trim();
      return [
        'Daemon',
        'Status: Failed',
        if (error.isNotEmpty) 'Error: $error',
      ].join('\n');
    }
    return 'Daemon\nStatus: Connected\nVersion details: unavailable';
  }

  String _buildInfoValue(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? 'unknown' : trimmed;
  }

  bool _isCompatibleDaemonVersion(String version) =>
      DaemonCompatibility.supports(version);

  String _buildIncompatibleDaemonMessage(String version) {
    final detectedVersion = version.trim().isEmpty ? 'unknown' : version.trim();
    return 'Detected daemon $detectedVersion, but this app supports daemon ${DaemonCompatibility.supportedVersions}. Stop this daemon or install a compatible version before connecting.';
  }

  bool _isUnimplementedGrpcError(Object error) {
    return error is grpc.GrpcError &&
        error.code == grpc.StatusCode.unimplemented;
  }

  String _friendlyRelayFailureMessage(Object error) {
    if (_isUnimplementedGrpcError(error)) {
      return 'This daemon does not support relay settings. Install a compatible ${DaemonCompatibility.supportedVersions} daemon.';
    }

    if (error is ProcessException) {
      final stderr = error.message.trim();
      return stderr.isEmpty ? 'Failed to update relay config.' : stderr;
    }

    return 'Failed to load relay config: $error';
  }

  Future<RelayConfigView> _readRelayConfigFromCli() async {
    final result = await runFungiCommand(['relay', 'show']);
    if (result.exitCode != 0) {
      throw ProcessException(
        result.stderr?.toString() ?? 'fungi relay show',
        const ['relay', 'show'],
        result.stderr.toString(),
        result.exitCode,
      );
    }

    return RelayConfigView.fromCliShowOutput(result.stdout.toString());
  }

  Future<void> _runRelayCliCommand(List<String> args) async {
    final result = await runFungiCommand(args);
    if (result.exitCode != 0) {
      throw ProcessException(
        args.first,
        args,
        result.stderr.toString(),
        result.exitCode,
      );
    }
  }

  Future<void> _showIncompatibleDaemonDialog(String version) async {
    final detectedVersion = version.trim().isEmpty ? 'unknown' : version.trim();
    await Get.dialog<void>(
      AlertDialog(
        title: const Text('Incompatible Daemon'),
        content: Text(
          'An incompatible fungi daemon is already running on this device ($detectedVersion). This app supports daemon ${DaemonCompatibility.supportedVersions}. Stop this daemon or install a compatible version, then try again.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Get.back<void>(),
            child: const Text('Close'),
          ),
        ],
      ),
      barrierDismissible: true,
    );
  }

  Future<void> _handleStartupFailureAndStopService(String error) async {
    if (!Platform.isAndroid) return;

    try {
      await stopDaemon();
      Get.snackbar(
        'Daemon startup failed',
        'Foreground service has been stopped automatically.\n$error',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 5),
      );
    } catch (e) {
      debugPrint('Failed to stop foreground service after startup failure: $e');
    }
  }

  Future<void> retryConnection() async {
    if (daemonConnectionState.value.isConnecting) return;
    await initFungi();
  }

  Future<void> refreshLocalServicesPageData() async {
    await Future.wait([refreshLocalServicesData(), updateTrustedDevices()]);
  }

  Future<void> refreshLocalServicesData() async {
    if (daemonConnectionState.value.isFailed) return;
    final client = fungiClient;
    final request = ++_localRequest;
    localServicesLoading.value = true;

    try {
      final response = await client.listServices(
        Empty(),
        options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
      );
      if (request != _localRequest) return;
      localServices.value = decodeJsonStringList(
        response.servicesJson,
        LocalServiceView.fromJson,
      );
      localServicesError.value = '';
    } catch (e) {
      await _handleSessionError(e, client);
      if (request != _localRequest) return;
      localServicesError.value = 'Failed to load local services: $e';
      debugPrint(localServicesError.value);
    } finally {
      if (request == _localRequest) localServicesLoading.value = false;
    }
  }

  // ListServiceAccesses returns durable preferences, not the active forwarding rules.
  // On explicit refresh withdraw addresses, but keep Disconnect available
  // for a listener the user may still want to close. Never Attach in background.
  void _markAccessesUnconfirmed({String? peerId}) {
    for (final id in peerRemoteServices.keys.toList()) {
      if (peerId != null && peerId != id) continue;
      peerRemoteServices[id] = [
        for (final service in peerRemoteServices[id]!)
          if (service.accessAttached)
            service.withAccess(service.localAccessEndpoints, unconfirmed: true)
          else
            service,
      ];
    }
  }

  // Only coalesce explicit directory refreshes. Mutations must still be able
  // to supersede an in-flight snapshot with a newer one.
  Future<void> refreshServiceDirectory({String? peerId}) {
    final session = _session;
    final pending = _directoryRefresh;
    if (pending != null) {
      if (_refreshPeer == null || _refreshPeer == peerId) return pending;
      // A targeted refresh cannot satisfy a wider or different request.
      return pending.then<void>((_) {
        if (session == _session) return refreshServiceDirectory(peerId: peerId);
      });
    }
    if (isClosed ||
        !daemonConnectionState.value.isConnected ||
        checkingConnections.value ||
        nodeManagementLoading.value) {
      return Future.value();
    }
    _refreshPeer = peerId;
    return _directoryRefresh =
        Future.wait([
          if (peerId == null) refreshLocalServicesData(),
          retryRemoteServices(peerId: peerId),
        ]).whenComplete(() {
          if (session == _session) _directoryRefresh = null;
        });
  }

  Future<void> retryRemoteServices({String? peerId}) async {
    if (!daemonConnectionState.value.isConnected) return;
    _markAccessesUnconfirmed(peerId: peerId);
    // Supersede pending access reads without opening any listeners. A live
    // inventory refresh derives both views from one snapshot per device,
    // then reads the connections established by those lookups.
    for (final peer in addressBook) {
      if (peerId != null && peer.peerId != peerId) continue;
      _accessRequests[peer.peerId] = Object();
    }
    await refreshNodeManagementData(peerId: peerId);
  }

  Future<void> refreshAvailableServicesData({
    String? peerId,
    bool cached = false,
    bool showLoading = true,
  }) => _refreshAccesses(
    peerId: peerId,
    cached: cached,
    showLoading: showLoading,
  );

  Future<void> _refreshAccesses({
    required String? peerId,
    required bool cached,
    required bool showLoading,
    _DeviceServiceSnapshotResult? liveSnapshot,
  }) async {
    final client = fungiClient;
    final request = Object();
    final peerIds = peerId == null
        ? addressBook.map((peer) => peer.peerId).toList(growable: false)
        : <String>[peerId];
    for (final id in peerIds) {
      _accessRequests[id] = request;
    }
    bool current(String id) =>
        _accessRequests[id] == request &&
        addressBook.any((peer) => peer.peerId == id);
    if (showLoading) {
      _loadingAccessRequests++;
      availableServicesLoading.value = true;
    }
    try {
      final accessByService = <String, Map<String, dynamic>>{};
      try {
        final accessResponse = await client.listServiceAccesses(
          ListServiceAccessesRequest()..peerId = peerId ?? '',
          options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
        );
        if (client != fungiClient) return;
        final savedAccesses = decodeJsonStringList(
          accessResponse.serviceAccessesJson,
          (json) => json,
        );
        for (final access in savedAccesses) {
          final peerId = access['peer_id'] as String? ?? '';
          final serviceName = access['service_name'] as String? ?? '';
          if (peerId.isEmpty || serviceName.isEmpty) {
            continue;
          }
          accessByService['$peerId::$serviceName'] = access;
        }

        _accessErrors.removeAll(peerIds.where(current));
      } catch (e) {
        await _handleSessionError(e, client);
        if (client != fungiClient) return;
        if (!peerIds.any(current) && addressBook.isNotEmpty) return;
        _accessErrors.addAll(peerIds.where(current));
        _syncAvailableServicesError();
        debugPrint('Failed to load service accesses: $e');
        // A live snapshot remains authoritative even if local preferences
        // are unavailable. Never republish old advertisements as current.
        if (liveSnapshot == null) return;
      }
      for (final currentPeerId in peerIds) {
        if (!current(currentPeerId)) continue;
        try {
          final snapshot =
              liveSnapshot ??
              await _loadDeviceServiceSnapshot(
                currentPeerId,
                refresh: !cached,
                timeout: _deviceServiceSnapshotRequestTimeout,
              );
          if (!current(currentPeerId)) continue;
          if (liveSnapshot == null && snapshot.error.isNotEmpty) {
            _setPeerDeviceServicesError(
              currentPeerId,
              deviceConnectionFailureMessage,
            );
          }
          if (snapshot.source == 'empty' &&
              peerRemoteServices.containsKey(currentPeerId)) {
            continue;
          }
          // ListServiceAccesses returns saved preferences even after detach.
          // Only retain listeners acknowledged by this daemon session, never
          // infer a live listener from the presence of a preferred port.
          final active = {
            for (final s
                in peerRemoteServices[currentPeerId] ??
                    const <RemoteServiceListEntryView>[])
              if (s.accessAttached || s.unconfirmed) s.serviceName: s,
          };
          final services = decodeJsonStringList(snapshot.servicesJson, (
            serviceJson,
          ) {
            final serviceName =
                serviceJson['name'] as String? ??
                serviceJson['service_name'] as String? ??
                '';
            final access = accessByService['$currentPeerId::$serviceName'];

            final entry = RemoteServiceListEntryView.fromJson(
              Map<String, dynamic>.from(serviceJson)
                ..['display_name'] = serviceName
                ..['service_name'] = serviceName
                ..['service_id'] = serviceName
                ..['access_attached'] = false
                ..['remote_endpoints'] = serviceJson['endpoints'] ?? const []
                ..['local_access_endpoints'] = access?['endpoints'] ?? const [],
            );
            final listeners = active[serviceName];
            if (listeners == null) return entry;
            if (_accessErrors.contains(currentPeerId)) {
              return entry.withAccess(
                listeners.localAccessEndpoints,
                unconfirmed: true,
              );
            }
            return entry.withAccess([
              for (final saved in entry.localAccessEndpoints)
                if (listeners.localAccessEndpoints.any(
                  (e) =>
                      e.name == saved.name &&
                      e.localHost == saved.localHost &&
                      e.localPort == saved.localPort,
                ))
                  saved,
            ], unconfirmed: listeners.unconfirmed);
          });
          peerRemoteServices[currentPeerId] = services;
        } catch (e) {
          debugPrint(
            'Failed to load device service snapshot for $currentPeerId: $e',
          );
          if (current(currentPeerId)) {
            _setPeerDeviceServicesError(
              currentPeerId,
              deviceConnectionFailureMessage,
            );
          }
        }
      }
      if (client != fungiClient) return;
      if (peerId == null) {
        final saved = addressBook.map((peer) => peer.peerId).toSet();
        peerRemoteServices.removeWhere((id, _) => !saved.contains(id));
        _accessErrors.retainAll(saved);
      }
      if (peerIds.any(current) || addressBook.isEmpty) {
        _syncAvailableServicesError();
      }
    } finally {
      if (showLoading &&
          identical(client, fungiClient) &&
          --_loadingAccessRequests == 0) {
        availableServicesLoading.value = false;
      }
    }
  }

  void _syncAvailableServicesError() {
    availableServicesError.value = _accessErrors.isEmpty
        ? ''
        : 'Could not read saved service access settings.';
  }

  Future<void> refreshNodeManagementData({
    bool refreshDeviceServices = true,
    String? peerId,
  }) async {
    final client = fungiClient;
    final session = sessionKey;
    final request = ++_nodeRequest;
    bool current() => request == _nodeRequest && session == sessionKey;
    nodeManagementLoading.value = true;

    try {
      await updateAddressBook();
      if (!current()) return;
      if (refreshDeviceServices &&
          (peerId == null || addressBook.any((p) => p.peerId == peerId))) {
        await refreshPeerDeviceServicesData(peerId: peerId);
        if (!current()) return;
      }
      // Live lookups can open the first connection to a saved peer.
      final response = await client.listConnections(
        ListConnectionsRequest(),
        options: grpc.CallOptions(timeout: _serviceListRequestTimeout),
      );
      if (!current()) return;
      final grouped = <String, List<ConnectionSnapshot>>{};
      for (final connection in response.connections) {
        grouped.putIfAbsent(connection.peerId, () => []).add(connection);
      }
      peerConnections.value = grouped;
      nodeManagementError.value = '';
    } catch (e) {
      await _handleSessionError(e, client);
      if (!current()) return;
      nodeManagementError.value = 'Could not refresh devices or connections.';
      debugPrint('Failed to refresh node management data: $e');
    } finally {
      if (request == _nodeRequest) nodeManagementLoading.value = false;
    }
  }

  Future<void> refreshPeerDeviceServicesData({
    String? peerId,
    bool cached = false,
  }) async {
    final peers = peerId == null
        ? addressBook.map((peer) => peer.peerId).toList(growable: false)
        : <String>[peerId];

    await Future.wait(
      peers.map((peerId) {
        return _refreshPeerDeviceServicesForPeer(peerId, cached: cached);
      }),
    );
  }

  void _refreshPeerDeviceServicesInBackground({String? peerId}) {
    unawaited(refreshPeerDeviceServicesData(peerId: peerId, cached: false));
  }

  // A live inventory refresh also updates access data from the same snapshot.
  void _refreshRemoteDeviceInBackground(String peerId) {
    _refreshPeerDeviceServicesInBackground(peerId: peerId);
  }

  Future<void> _refreshRemoteDeviceFromCache(String peerId) async {
    await Future.wait([
      refreshPeerDeviceServicesData(peerId: peerId, cached: true),
      refreshAvailableServicesData(
        peerId: peerId,
        cached: true,
        showLoading: false,
      ),
    ]);
  }

  Future<void> _refreshPeerDeviceServicesForPeer(
    String peerId, {
    required bool cached,
  }) async {
    final request = _inventoryRequests[peerId] = Object();
    final previousAccessRequest = _accessRequests[peerId];
    _setPeerDeviceServicesLoading(peerId, true);

    try {
      final snapshot = await _loadDeviceServiceSnapshot(
        peerId,
        refresh: !cached,
        timeout: _remotePeerServicesRequestTimeout,
      );
      if (_inventoryRequests[peerId] != request) return;
      final services = decodeJsonStringList(
        snapshot.servicesJson,
        LocalServiceView.fromJson,
      )..sort((left, right) => left.name.compareTo(right.name));
      // An empty cache is not a live report that all services were removed.
      if (snapshot.source != 'empty' ||
          !peerDeviceServices.containsKey(peerId)) {
        _setPeerDeviceServices(peerId, services);
      }
      final verified =
          !cached && snapshot.source == 'live' && snapshot.error.isEmpty;
      if (verified) {
        _setPeerDeviceServicesError(peerId, '');
      } else if (!cached || snapshot.error.isNotEmpty) {
        debugPrint(
          'Failed to refresh device service snapshot for $peerId: '
          '${snapshot.error}',
        );
        _setPeerDeviceServicesError(peerId, deviceConnectionFailureMessage);
      }
      // The live inventory contains the advertised endpoints too. Reuse it
      // when the cold cache is empty, without superseding a newer access RPC.
      if (!cached && previousAccessRequest == _accessRequests[peerId]) {
        await _refreshAccesses(
          peerId: peerId,
          cached: true,
          showLoading: false,
          liveSnapshot: snapshot,
        );
      }
      if (verified &&
          checkingConnections.value &&
          _inventoryRequests[peerId] == request) {
        _startupReady.add(peerId);
      }
    } catch (e) {
      if (_inventoryRequests[peerId] != request) return;
      debugPrint('Failed to load device service snapshot for $peerId: $e');
      if (!peerDeviceServices.containsKey(peerId)) {
        _setPeerDeviceServices(peerId, const []);
      }
      _setPeerDeviceServicesError(peerId, deviceConnectionFailureMessage);
    } finally {
      if (_inventoryRequests[peerId] == request) {
        _setPeerDeviceServicesLoading(peerId, false);
      }
    }
  }

  Future<_DeviceServiceSnapshotResult> _loadDeviceServiceSnapshot(
    String peerId, {
    required bool refresh,
    required Duration timeout,
  }) async {
    final response = await fungiClient.getDeviceServiceSnapshot(
      DeviceServiceSnapshotRequest()
        ..deviceId = peerId
        ..refresh = refresh,
      options: grpc.CallOptions(timeout: timeout),
    );
    final snapshot = decodeJsonStringObject(
      response.snapshotJson,
      (json) => json,
    );
    final services = snapshot?['services'];
    return _DeviceServiceSnapshotResult(
      servicesJson: services is List ? jsonEncode(services) : '[]',
      source: response.source.isEmpty ? 'empty' : response.source,
      error: response.error,
    );
  }

  void _setPeerDeviceServices(String peerId, List<LocalServiceView> services) {
    final next = Map<String, List<LocalServiceView>>.from(peerDeviceServices);
    next[peerId] = services;
    peerDeviceServices.value = next;
  }

  void _setPeerDeviceServicesLoading(String peerId, bool loading) {
    final next = Map<String, bool>.from(peerDeviceServicesLoading);
    if (loading) {
      next[peerId] = true;
    } else {
      next.remove(peerId);
    }
    peerDeviceServicesLoading.value = next;
  }

  void _setPeerDeviceServicesError(String peerId, String error) {
    final next = Map<String, String>.from(peerDeviceServicesErrors);
    if (error.isEmpty) {
      next.remove(peerId);
    } else {
      next[peerId] = error;
    }
    peerDeviceServicesErrors.value = next;
  }

  List<PeerServicesSectionView> get availableServiceSections {
    return addressBook
        .map(
          (peer) => PeerServicesSectionView(
            peerId: peer.peerId,
            alias: peer.name,
            hostname: peer.hostname,
            services: peerRemoteServices[peer.peerId] ?? const [],
          ),
        )
        .where((section) => section.services.isNotEmpty)
        .toList(growable: false);
  }

  List<LocalServiceView> deviceServicesForPeer(String peerId) {
    return peerDeviceServices[peerId] ?? const [];
  }

  bool isPeerDeviceServicesLoading(String peerId) {
    return peerDeviceServicesLoading[peerId] ?? false;
  }

  String peerDeviceServicesError(String peerId) {
    return peerDeviceServicesErrors[peerId] ?? '';
  }

  Iterable<String> remoteServiceReferenceCandidates(String peerId) sync* {
    yield peerId;

    for (final peer in addressBook) {
      if (peer.peerId != peerId) {
        continue;
      }

      if (peer.name.isNotEmpty) {
        yield peer.name;
      }
      if (peer.hostname.isNotEmpty) {
        yield peer.hostname;
      }
      break;
    }
  }

  RemoteServiceListEntryView? _matchRemoteServiceForPeer(
    String peerId,
    String serviceName,
  ) {
    final normalizedServiceName = serviceName.trim();
    if (normalizedServiceName.isEmpty) {
      return null;
    }

    final services = peerRemoteServices[peerId] ?? const [];
    for (final service in services) {
      if (service.serviceName == normalizedServiceName ||
          service.serviceId == normalizedServiceName) {
        return service;
      }

      for (final candidate in remoteServiceReferenceCandidates(peerId)) {
        if (service.qualifiedName(candidate) == normalizedServiceName) {
          return service;
        }
      }
    }

    return null;
  }

  String normalizeRemoteServiceName(String peerId, String serviceName) {
    final matched = _matchRemoteServiceForPeer(peerId, serviceName);
    return matched?.serviceName ?? serviceName.trim();
  }

  RemoteServiceListEntryView? remoteServiceForPeer(
    String peerId,
    String serviceName,
  ) {
    return _matchRemoteServiceForPeer(peerId, serviceName);
  }

  void _publishAccess(
    String peerId,
    String name,
    List<ServiceAccessEndpointView> endpoints,
  ) {
    final services = peerRemoteServices[peerId];
    if (services == null) return;
    // Invalidate any preference read started before the completed mutation.
    _accessRequests[peerId] = Object();
    peerRemoteServices[peerId] = [
      for (final service in services)
        if (service.serviceName == name)
          service.withAccess(endpoints)
        else
          service,
    ];
  }

  Future<void> _attachAccess(String peerId, String name) async {
    final client = fungiClient;
    final response = await client.attachServiceAccess(
      AttachServiceAccessRequest()
        ..peerId = peerId
        ..serviceName = name,
    );
    if (client != fungiClient || remoteServiceForPeer(peerId, name) == null) {
      throw StateError('Daemon session or service changed');
    }
    final access = decodeJsonStringObject(
      response.serviceAccessJson,
      (json) => json,
    );
    if (access == null ||
        access['peer_id'] != peerId ||
        access['service_name'] != name) {
      throw StateError('No matching service access returned');
    }
    final endpoints =
        decodeJsonList(access['endpoints'], ServiceAccessEndpointView.fromJson)
            .where(
              (e) =>
                  e.hasUsableLocalAddress &&
                  e.localPort <= 65535 &&
                  e.localHost == '127.0.0.1',
            )
            .toList();
    if (endpoints.isEmpty) throw StateError('No local listener returned');
    _publishAccess(peerId, name, endpoints);
  }

  Future<void> _reportAccessError(
    FungiDaemonClient client,
    String title,
    Object error,
  ) async {
    if (client != fungiClient) return;
    // A remote peer may be unavailable even when our daemon is healthy.
    if (error is grpc.GrpcError && error.code == grpc.StatusCode.unavailable) {
      await _checkExternalDaemon(client);
    }
    if (client == fungiClient) {
      Get.snackbar(title, remoteDeviceErrorMessage(error));
    }
  }

  Future<void> attachRemoteServiceAccess({
    required String peerId,
    required String serviceName,
  }) async {
    final client = fungiClient;
    final name = normalizeRemoteServiceName(peerId, serviceName);
    final key = remoteServiceActionKey(peerId, name);
    if (remoteServicePendingActions.containsKey(key)) return;
    remoteServicePendingActions[key] = 'connect';
    try {
      await _attachAccess(peerId, name);
      _refreshRemoteDeviceInBackground(peerId);
    } catch (e) {
      await _reportAccessError(client, 'Connect failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(key);
    }
  }

  /// Reconfirm the listener on explicit Copy. A separate client may have
  /// closed it since the last successful Attach, even without a GUI refresh.
  Future<bool> confirmAccessForCopy(String peerId, String name) async {
    final client = fungiClient;
    final key = remoteServiceActionKey(peerId, name);
    if (remoteServicePendingActions.containsKey(key)) return false;
    remoteServicePendingActions[key] = 'connect';
    try {
      await _attachAccess(peerId, name);
      return client == fungiClient;
    } catch (error) {
      if (client == fungiClient) _publishAccess(peerId, name, const []);
      await _reportAccessError(client, 'Copy failed', error);
      return false;
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(key);
    }
  }

  Future<void> detachRemoteServiceAccess({
    required String peerId,
    required String serviceName,
  }) async {
    final client = fungiClient;
    final name = normalizeRemoteServiceName(peerId, serviceName);
    final key = remoteServiceActionKey(peerId, name);
    if (remoteServicePendingActions.containsKey(key)) return;
    remoteServicePendingActions[key] = 'disconnect';
    try {
      await client.detachServiceAccess(
        DetachServiceAccessRequest()
          ..peerId = peerId
          ..serviceName = name,
      );
      if (client != fungiClient) return;
      Get.snackbar('Success', 'Disconnected');
    } catch (e) {
      await _reportAccessError(client, 'Disconnect failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(key);
    }
  }

  Future<void> openRemoteWebService({
    required String peerId,
    required String serviceName,
  }) async {
    final client = fungiClient;
    final normalizedServiceName = normalizeRemoteServiceName(
      peerId,
      serviceName,
    );
    final key = remoteServiceActionKey(peerId, normalizedServiceName);
    if (remoteServicePendingActions.containsKey(key)) return;
    remoteServicePendingActions[key] = 'open';
    try {
      var service = remoteServiceForPeer(peerId, normalizedServiceName);
      if (service == null) {
        throw Exception('Service not found in current device snapshot');
      }
      if (!service.isWeb) {
        throw Exception('Only web services can be opened in the browser');
      }
      if (!service.running) {
        throw Exception('Remote service is not running. Start it first.');
      }

      // Attach is idempotent and also restores a listener closed outside the app.
      await _attachAccess(peerId, normalizedServiceName);
      service = remoteServiceForPeer(peerId, normalizedServiceName);
      if (service == null) throw StateError('Service no longer available');

      final uri = remoteWebLaunchUri(service);
      if (uri == null) {
        throw Exception('No local web endpoint available');
      }

      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        throw Exception('Browser launch request was rejected');
      }
      _refreshRemoteDeviceInBackground(peerId);
    } catch (e) {
      if (client == fungiClient && e is grpc.GrpcError) {
        _publishAccess(peerId, normalizedServiceName, const []);
      }
      await _reportAccessError(client, 'Open failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(key);
    }
  }

  Future<ServiceApplyResult> pullRemoteServiceFromPath({
    required String peerId,
    required String manifestPath,
    bool startAfterApply = false,
  }) async {
    try {
      final session = sessionKey;
      final file = File(manifestPath);
      final manifest = await file.readAsString();
      if (session != sessionKey) {
        return ServiceApplyResult.failed(
          'Daemon changed. Reopen Apply Service.',
        );
      }
      return await _applyManifest(
        manifestYaml: manifest,
        peerId: peerId,
        startAfterApply: startAfterApply,
      );
    } catch (error) {
      return ServiceApplyResult.failed(remoteDeviceErrorMessage(error));
    }
  }

  Future<List<RecipeSummary>> listServiceRecipes({bool refresh = false}) async {
    final response = await fungiClient.listRecipes(
      ListRecipesRequest()..refresh = refresh,
      options: grpc.CallOptions(timeout: _recipeRequestTimeout),
    );
    return response.recipes;
  }

  Future<RecipeDetail> getServiceRecipeDetail({
    required String recipeId,
    bool refresh = false,
  }) async {
    final response = await fungiClient.getRecipe(
      GetRecipeRequest()
        ..recipeId = recipeId
        ..refresh = refresh,
      options: grpc.CallOptions(timeout: _recipeRequestTimeout),
    );
    if (!response.hasDetail()) {
      throw Exception('Recipe detail was missing from the daemon response');
    }
    return response.detail;
  }

  Future<ResolveRecipeResponse> resolveServiceRecipe({
    required String recipeId,
    String? serviceName,
    String? peerId,
    bool refresh = false,
  }) async {
    final response = await fungiClient.resolveRecipe(
      ResolveRecipeRequest()
        ..recipeId = recipeId
        ..serviceName = serviceName ?? ''
        ..peerId = peerId ?? ''
        ..refresh = refresh,
      options: grpc.CallOptions(timeout: _recipeRequestTimeout),
    );
    if (!response.hasDetail()) {
      throw Exception('Recipe detail was missing from the daemon response');
    }
    if (!response.hasManifestYaml()) {
      throw Exception(
        'Resolved recipe manifest was missing from the daemon response',
      );
    }
    return response;
  }

  Future<ServiceApplyResult> createLocalServiceFromResolvedRecipe(
    ResolveRecipeResponse resolved, {
    bool startAfterApply = false,
  }) => _applyManifest(
    manifestYaml: resolved.manifestYaml,
    manifestBaseDir: resolved.manifestBaseDir,
    startAfterApply: startAfterApply,
  );

  Future<ServiceApplyResult> createRemoteServiceFromResolvedRecipe({
    required String peerId,
    required ResolveRecipeResponse resolved,
    bool startAfterApply = false,
  }) => _applyManifest(
    manifestYaml: resolved.manifestYaml,
    peerId: peerId,
    startAfterApply: startAfterApply,
  );

  Future<ServiceApplyResult> _applyManifest({
    required String manifestYaml,
    String? manifestBaseDir,
    String? peerId,
    bool startAfterApply = false,
  }) async {
    final client = fungiClient;
    try {
      var result = await applyServiceManifest(
        client: client,
        manifestYaml: manifestYaml,
        manifestBaseDir: manifestBaseDir,
        peerId: peerId,
        startAfterApply: startAfterApply,
      );
      if (peerId != null &&
          result.disposition == ServiceApplyDisposition.failed) {
        result = ServiceApplyResult.failed(
          remoteDeviceErrorMessage(result.message),
        );
      }
      if (client == fungiClient && result.isComplete) {
        Get.snackbar('Apply complete', result.message);
      }
      return result;
    } finally {
      if (client == fungiClient) unawaited(_refreshAfterServiceApply(peerId));
    }
  }

  Future<void> _refreshAfterServiceApply(String? peerId) async {
    try {
      if (peerId == null) {
        await refreshLocalServicesData();
      } else {
        await _refreshRemoteDeviceFromCache(peerId);
        _refreshRemoteDeviceInBackground(peerId);
      }
    } catch (error) {
      debugPrint('Failed to refresh after service apply: $error');
    }
  }

  String remoteServiceActionKey(String peerId, String serviceName) {
    return '$peerId::$serviceName';
  }

  Future<void> startRemoteService({
    required String peerId,
    required String serviceName,
  }) async {
    final actionKey = remoteServiceActionKey(peerId, serviceName);
    if (remoteServicePendingActions.containsKey(actionKey)) return;
    remoteServicePendingActions[actionKey] = 'start';
    remoteServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.remoteStartService(
        RemoteServiceNameRequest()
          ..peerId = peerId
          ..name = serviceName,
      );
      if (client != fungiClient) return;
      _publishAccess(peerId, serviceName, const []);
      await _refreshRemoteDeviceFromCache(peerId);
      if (client != fungiClient) return;
      _refreshRemoteDeviceInBackground(peerId);
      Get.snackbar('Success', 'Remote service started');
    } catch (e) {
      await _reportAccessError(client, 'Remote start failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(actionKey);
    }
  }

  Future<void> stopRemoteService({
    required String peerId,
    required String serviceName,
  }) async {
    final actionKey = remoteServiceActionKey(peerId, serviceName);
    if (remoteServicePendingActions.containsKey(actionKey)) return;
    remoteServicePendingActions[actionKey] = 'stop';
    remoteServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.remoteStopService(
        RemoteServiceNameRequest()
          ..peerId = peerId
          ..name = serviceName,
      );
      if (client != fungiClient) return;
      _publishAccess(peerId, serviceName, const []);
      await _refreshRemoteDeviceFromCache(peerId);
      if (client != fungiClient) return;
      _refreshRemoteDeviceInBackground(peerId);
      Get.snackbar('Success', 'Remote service stopped');
    } catch (e) {
      await _reportAccessError(client, 'Remote stop failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(actionKey);
    }
  }

  Future<void> removeRemoteService({
    required String peerId,
    required String serviceName,
  }) async {
    final actionKey = remoteServiceActionKey(peerId, serviceName);
    if (remoteServicePendingActions.containsKey(actionKey)) return;
    remoteServicePendingActions[actionKey] = 'remove';
    remoteServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.remoteRemoveService(
        RemoteServiceNameRequest()
          ..peerId = peerId
          ..name = serviceName,
      );
      if (client != fungiClient) return;
      _publishAccess(peerId, serviceName, const []);
      await _refreshRemoteDeviceFromCache(peerId);
      if (client != fungiClient) return;
      _refreshRemoteDeviceInBackground(peerId);
      Get.snackbar('Success', 'Remote service removed');
    } catch (e) {
      await _reportAccessError(client, 'Remote remove failed', e);
    } finally {
      if (client == fungiClient) remoteServicePendingActions.remove(actionKey);
    }
  }

  Future<void> openDocumentation() async {
    final uri = Uri.parse(documentationUrl);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      Get.snackbar('Open failed', 'Could not open documentation');
    }
  }

  Uri? remoteWebLaunchUri(RemoteServiceListEntryView service) {
    final endpoint = service.usableLocalAccessEndpoint;
    if (!service.isWeb || !service.accessAttached || endpoint == null) {
      return null;
    }

    final path = service.usagePath;
    final normalizedPath = path == null || path.isEmpty
        ? '/'
        : (path.startsWith('/') ? path : '/$path');

    return Uri(
      scheme: 'http',
      host: endpoint.localHost,
      port: endpoint.localPort,
      path: normalizedPath,
    );
  }

  Uri? localServiceLaunchUri(LocalServiceView service) {
    final endpoint = service.webEndpoint;
    if (endpoint == null || !endpoint.hasUsableLocalAddress) {
      return null;
    }

    return Uri(
      scheme: 'http',
      host: endpoint.localHost,
      port: endpoint.localPort,
      path: '/',
    );
  }

  Future<void> openLocalService(String serviceName) async {
    try {
      final service = localServices.firstWhere(
        (service) => service.name == serviceName || service.id == serviceName,
      );
      if (!service.running) {
        throw Exception('Service is not running. Start it first.');
      }
      final uri = localServiceLaunchUri(service);
      if (uri == null) {
        throw Exception('No local web endpoint is available');
      }
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        throw Exception('Open request was rejected');
      }
    } catch (e) {
      Get.snackbar('Open failed', '$e');
    }
  }

  String peerDisplayLabel(String peerId) {
    for (final peer in addressBook) {
      if (peer.peerId != peerId) {
        continue;
      }
      if (peer.name.isNotEmpty) {
        return peer.name;
      }
      if (peer.hostname.isNotEmpty) {
        return peer.hostname;
      }
      break;
    }
    return peerId;
  }

  List<ConnectionSnapshot> connectionsForPeer(String peerId) {
    return peerConnections[peerId] ?? const [];
  }

  int? bestLatencyForPeer(String peerId) {
    final values = connectionsForPeer(peerId)
        .where((connection) => connection.hasLastRttMs())
        .map((connection) => connection.lastRttMs.toInt())
        .toList();
    if (values.isEmpty) {
      return null;
    }
    values.sort();
    return values.first;
  }

  Future<ServiceApplyResult> pullLocalServiceFromPath(
    String manifestPath, {
    bool startAfterApply = false,
  }) async {
    try {
      final session = sessionKey;
      final file = File(manifestPath);
      final manifest = await file.readAsString();
      if (session != sessionKey) {
        return ServiceApplyResult.failed(
          'Daemon changed. Reopen Apply Service.',
        );
      }
      return await _applyManifest(
        manifestYaml: manifest,
        manifestBaseDir: file.parent.path,
        startAfterApply: startAfterApply,
      );
    } catch (error) {
      return ServiceApplyResult.failed(serviceApplyErrorMessage(error));
    }
  }

  Future<void> startLocalService(String name) async {
    if (localServicePendingActions.containsKey(name)) return;
    localServicePendingActions[name] = 'start';
    localServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.startService(ServiceNameRequest()..name = name);
      if (client != fungiClient) return;
      await refreshLocalServicesPageData();
      Get.snackbar('Success', 'Service started');
    } catch (e) {
      if (client != fungiClient) return;
      await _handleSessionError(e, client);
      Get.snackbar('Start failed', '$e');
    } finally {
      if (client == fungiClient) localServicePendingActions.remove(name);
    }
  }

  Future<void> stopLocalService(String name) async {
    if (localServicePendingActions.containsKey(name)) return;
    localServicePendingActions[name] = 'stop';
    localServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.stopService(ServiceNameRequest()..name = name);
      if (client != fungiClient) return;
      await refreshLocalServicesPageData();
      Get.snackbar('Success', 'Service stopped');
    } catch (e) {
      if (client != fungiClient) return;
      await _handleSessionError(e, client);
      Get.snackbar('Stop failed', '$e');
    } finally {
      if (client == fungiClient) localServicePendingActions.remove(name);
    }
  }

  Future<void> removeLocalService(String name) async {
    if (localServicePendingActions.containsKey(name)) return;
    localServicePendingActions[name] = 'remove';
    localServicePendingActions.refresh();
    final client = fungiClient;
    try {
      await fungiClient.removeService(ServiceNameRequest()..name = name);
      if (client != fungiClient) return;
      await refreshLocalServicesPageData();
      Get.snackbar('Success', 'Service removed');
    } catch (e) {
      if (client != fungiClient) return;
      await _handleSessionError(e, client);
      Get.snackbar('Remove failed', '$e');
    } finally {
      if (client == fungiClient) localServicePendingActions.remove(name);
    }
  }
}
