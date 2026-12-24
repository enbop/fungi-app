import 'dart:io';
import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/ui/pages/settings/relay_settings_dialog.dart';
import 'package:fungi_app/ui/widgets/workspace_session.dart';
import 'package:get/get.dart';

/// Live adapter. Only a verified session can report a connected state.
class DaemonSession with WorkspaceSession {
  DaemonSession(this.controller, this.context);
  final FungiController controller;
  final BuildContext context;

  DaemonConnectionState get _state => controller.daemonConnectionState.value;
  @override
  Widget watch(WidgetBuilder body) =>
      Builder(builder: (ctx) => Obx(() => body(ctx)));
  @override
  String get host => controller.hostname.value.isEmpty
      ? 'This device'
      : controller.hostname.value;
  @override
  String get peer => controller.peerId.value;
  @override
  String get platform => switch (Platform.operatingSystem) {
    'linux' => 'Linux',
    'macos' => 'macOS',
    'windows' => 'Windows',
    'android' => 'Android',
    'ios' => 'iOS',
    final other => other,
  };
  @override
  String get version => controller.connectedDaemonVersion.value.isEmpty
      ? '—'
      : controller.connectedDaemonVersion.value;
  @override
  bool get external => controller.daemonManagedExternally.value;
  @override
  bool get starting => _state.isConnecting;
  @override
  bool get disabled => _state.isDisabled;
  @override
  bool get offline => !_state.isConnected;
  @override
  String get error => controller.daemonError.value;
  @override
  String get note => disabled
      ? 'Connect to a compatible running daemon or start one on this device. Upgrade or stop an incompatible daemon first.'
      : 'App ${controller.appBuildVersion.value}';
  @override
  VoidCallback? get disconnect => controller.canDisconnectDaemonSession
      ? controller.disconnectDaemonSession
      : null;
  @override
  VoidCallback? get toggle =>
      controller.canStopDaemon ? controller.toggleDaemon : null;
  @override
  VoidCallback get relaySetup => () async {
    await controller.openRelaySettingsDialog();
    if (context.mounted) await showRelaySettingsDialog(context);
  };
  // Core 0.8 removed the managed runtime settings. Show the current
  // daemon's diagnostic paths using the same panel as the preview.
  void advanced(BuildContext context) => show(
    context,
    extras: [
      const Divider(),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Path locations'),
        children: [
          for (final (label, path) in [
            ('Configuration', controller.configFilePath),
            ('Logs', controller.logDirPath),
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(label),
              subtitle: Obx(
                () => SelectableText(path.value.isEmpty ? '—' : path.value),
              ),
            ),
        ],
      ),
    ],
  );

  @override
  Future<void> retry() =>
      disabled || (!external && !controller.isDaemonEnabled.value)
      ? controller.startDaemon(showPrivacyNotice: true)
      : controller.retryConnection();
}
