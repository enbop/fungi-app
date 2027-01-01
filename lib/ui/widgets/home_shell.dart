import 'package:flutter/material.dart';
import 'directory_overlays.dart';
import 'service_directory.dart';
import 'service_directory_model.dart';
import 'workspace_session.dart';

/// The same content viewport is used inside a native window and the web lab.
/// The host owns the window frame, device data and platform-specific actions.
class HomeShell extends StatelessWidget {
  const HomeShell({
    super.key,
    required this.session,
    required this.devices,
    required this.services,
    required this.onApply,
    required this.onTrust,
    required this.onAdvanced,
    required this.onDocumentation,
    required this.phone,
    this.onSettings,
    this.onRefresh,
    this.onRetryDevice,
    this.refreshing = false,
    this.onAddDevice,
    this.onInspectDevice,
    this.initialDevice,
    this.initialFavorites = const {},
    this.onFavoriteChanged,
    this.notices = const [],
    this.empty,
    this.showBadge = true,
    this.showTreeStatus = false,
    this.inlineDetails = false,
    this.devicePageBuilder,
    this.extraActions = const [],
  });

  final WorkspaceSession session;
  final List<DirectoryDevice> devices;
  final List<DirectoryService> services;
  final Future<DirectoryService?> Function(DirectoryDevice?) onApply;
  final VoidCallback onTrust, onAdvanced, onDocumentation;
  final VoidCallback? onSettings;
  final RefreshCallback? onRefresh;
  final ValueChanged<DirectoryDevice>? onRetryDevice;
  final bool refreshing;
  final Future<DirectoryDevice?> Function()? onAddDevice;
  final ValueChanged<DirectoryDevice>? onInspectDevice;
  final DirectoryDevice? initialDevice;
  final Set<String> initialFavorites;
  final void Function(String id, bool active)? onFavoriteChanged;
  final List<Widget> notices, extraActions;
  final Widget? empty;
  final bool phone, showBadge, showTreeStatus, inlineDetails;
  final Widget Function(ValueChanged<DirectoryDevice>)? devicePageBuilder;

  Widget _menu(BuildContext context) {
    final online = !session.offline;
    PopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback? action,
    ) => directoryAction(context, icon, label, action);
    return directoryMenu<VoidCallback>(
      context: context,
      tooltip: 'Settings',
      icon: const Icon(Icons.settings_outlined),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        item(
          Icons.devices_outlined,
          'This device',
          () => session.show(context),
        ),
        item(Icons.shield_outlined, 'Trusted devices', online ? onTrust : null),
        item(Icons.terminal, 'Advanced', online ? onAdvanced : null),
        if (onSettings != null)
          item(Icons.settings_outlined, 'Settings', onSettings),
        if (onRefresh != null)
          item(
            Icons.refresh,
            'Refresh services',
            online && !refreshing ? onRefresh : null,
          ),
        if (session.disabled && session.relaySetup != null)
          item(Icons.hub_outlined, 'Relay Setup', session.relaySetup),
        const PopupMenuDivider(),
        if (onSettings != null)
          item(
            Icons.help_outline,
            'Service help',
            () => showDialog<void>(
              context: context,
              builder: (dialog) => AlertDialog(
                scrollable: true,
                insetPadding: const EdgeInsets.all(20),
                constraints: const BoxConstraints(maxWidth: 420),
                title: const Text('Services'),
                content: const Text(
                  'Search by service, device or name@device. Select a service to see addresses and available actions.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ),
        item(Icons.open_in_new, 'Documentation', onDocumentation),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final online = !session.offline;
    return ServiceDirectory(
      devices: devices,
      services: services,
      initialDevice: initialDevice,
      initialFavorites: initialFavorites,
      onFavoriteChanged: onFavoriteChanged,
      onApply: onApply,
      onRefresh: online ? onRefresh : null,
      onRetryDevice: online && !refreshing ? onRetryDevice : null,
      onAddDevice: online ? onAddDevice : null,
      onInspectDevice: onInspectDevice == null
          ? null
          : (device) {
              if (device.isLocal) {
                session.show(context);
              } else if (!session.offline) {
                onInspectDevice!(device);
              }
            },
      leading: phone
          ? Image.asset(
              'assets/images/logo.png',
              height: 19,
              semanticLabel: 'Fungi',
            )
          : null,
      compactStatus: showBadge ? SessionBadge(session) : null,
      localStatus: showTreeStatus ? SessionBadge(session, inTree: true) : null,
      warning: online ? null : ConnectionWarning(session),
      actions: [
        ...extraActions,
        if (onRefresh != null)
          IconButton(
            tooltip: 'Refresh services',
            onPressed: online && !refreshing ? onRefresh : null,
            icon: const Icon(Icons.refresh),
          ),
        _menu(context),
      ],
      devicePageBuilder: devicePageBuilder,
      inlineDetails: inlineDetails,
      notices: online ? notices : const [],
      empty: online ? empty : null,
    );
  }
}
