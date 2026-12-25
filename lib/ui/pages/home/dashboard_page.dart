import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/models/daemon_models.dart';
import 'package:fungi_app/ui/pages/home/daemon_session.dart';
import 'package:fungi_app/ui/pages/home/directory_devices.dart';
import 'package:fungi_app/ui/pages/settings/settings.dart';
import 'package:fungi_app/ui/widgets/create_service_dialog.dart';
import 'package:fungi_app/ui/widgets/enhanced_card.dart';
import 'package:fungi_app/ui/widgets/home_shell.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';
import 'package:get/get.dart';

class DashboardPage extends GetView<FungiController> {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final sessionKey = controller.sessionKey;
      final controls = DirectoryDevices(controller);
      final session = DaemonSession(controller, context);
      void openPage(String title, Widget body) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: AppBar(title: Text(title)),
              body: SafeArea(child: body),
            ),
          ),
        );
      }

      final local = DirectoryDevice(
        'This device',
        controller.hostname.value,
        controller.peerId.value,
        isLocal: true,
        online: !session.offline,
      );
      final devices = [local];
      final services = [
        for (final service in controller.localServices) _local(local, service),
      ];

      for (final peer in controller.addressBook) {
        final id = peer.peerId;
        final device = controls.device(peer);
        devices.add(device);

        // The managed inventory owns lifecycle state. Advertisements supply
        // access endpoints and can also exist without an inventory entry.
        final advertised = {
          for (final s
              in controller.peerRemoteServices[id] ??
                  const <RemoteServiceListEntryView>[])
            if (s.isWeb || s.isTcp) s.canonicalName: s,
        };
        for (final managed in controller.deviceServicesForPeer(id)) {
          services.add(
            _remote(device, managed, advertised.remove(managed.name)),
          );
        }
        for (final snapshot in advertised.values) {
          services.add(_remote(device, null, snapshot));
        }
      }

      final refreshing =
          controller.localServicesLoading.value ||
          controller.availableServicesLoading.value ||
          controller.peerDeviceServicesLoading.values.any((value) => value);

      return HomeShell(
        session: session,
        phone: switch (defaultTargetPlatform) {
          TargetPlatform.android || TargetPlatform.iOS => true,
          _ => false,
        },
        onTrust: () => controls.showTrustList(context),
        onSettings: () => openPage('Settings', const Settings()),
        onAdvanced: () => session.advanced(context),
        onDocumentation: controller.openDocumentation,
        onRefresh: () async {
          if (session.offline) return;
          await Future.wait([
            controller.refreshLocalServicesData(),
            controller.refreshDirectoryAccesses(),
            controller.refreshNodeManagementData(),
          ]);
        },
        key: ValueKey(sessionKey),
        devices: devices,
        services: services,
        onAddDevice: () => controls.edit(context, devices),
        onInspectDevice: (device) => controls.inspect(
          context,
          devices,
          device,
          services.where((s) => s.device == device).length,
        ),
        initialFavorites: controller.favoriteServiceIds,
        onFavoriteChanged: (id, active) =>
            controller.setServiceFavorite(sessionKey, id, active),
        onApply: (scope) async {
          final target = controller.addressBook
              .where((peer) => peer.peerId == scope?.peer)
              .firstOrNull;
          await showCreateServiceDialog(context, initialPeer: target);
          return null;
        },
        notices: [
          if (refreshing) const LinearProgressIndicator(),
          if (controller.localServicesError.value.isNotEmpty)
            _StatusCard(
              message: controller.localServicesError.value,
              actionLabel: 'Retry local',
              onPressed: controller.refreshLocalServicesData,
            ),
          if (controller.availableServicesError.value.isNotEmpty)
            _StatusCard(
              message: controller.availableServicesError.value,
              actionLabel: 'Retry remote',
              onPressed: controller.retryRemoteServices,
            ),
        ],
        empty: _HomeOnboardingPanel(
          hasDevices: controller.addressBook.isNotEmpty,
          onCreateService: () => showCreateServiceDialog(context),
        ),
      );
    });
  }

  DirectoryService _local(DirectoryDevice device, LocalServiceView service) {
    final name = service.name;
    final uri = controller.localServiceLaunchUri(service);
    return DirectoryService(
      device: device,
      name: name,
      reference: name,
      kind: _localServiceTypeLabel(service),
      runtime: service.runtime,
      running: service.running,
      state: service.state,
      pending: controller.localServicePendingActions[name],
      addresses: uri == null
          ? _configuredAddresses(service)
          : [
              (
                label: service.running ? 'Local URL' : 'Configured URL',
                value: uri.toString(),
              ),
            ],
      onOpen: service.canOpen ? () => controller.openLocalService(name) : null,
      onStart: service.canStart
          ? () => controller.startLocalService(name)
          : null,
      onStop: service.running ? () => controller.stopLocalService(name) : null,
      onRemove: !service.running
          ? () => controller.removeLocalService(name)
          : null,
    );
  }

  DirectoryService _remote(
    DirectoryDevice device,
    LocalServiceView? managed,
    RemoteServiceListEntryView? remote,
  ) {
    assert(managed != null || remote != null);
    final peerId = device.peer;
    final name = managed?.name ?? remote!.canonicalName;
    final canControl = (managed?.name ?? remote!.serviceName).trim().isNotEmpty;
    final running = managed?.running ?? remote!.running;
    final actionKey = controller.remoteServiceActionKey(peerId, name);
    final uri = remote != null && remote.isWeb
        ? controller.remoteWebLaunchUri(remote)
        : null;
    final addresses = remote == null || !remote.accessAttached || !running
        ? const <DirectoryAddress>[]
        : <DirectoryAddress>[
            if (uri != null)
              (label: 'Local URL', value: uri.toString())
            else
              for (final endpoint in remote.localAccessEndpoints)
                if (endpoint.hasUsableLocalAddress)
                  (
                    label: _localAccessEndpointLabel(endpoint),
                    value: _localAccessEndpointValue(endpoint),
                  ),
          ];
    final canOpen =
        remote != null &&
        remote.isWeb &&
        (remote.remoteEndpoints.isNotEmpty ||
            (remote.accessAttached && remote.hasUsableLocalAccessAddress));
    final canConnect =
        remote != null &&
        !remote.isWeb &&
        !remote.accessAttached &&
        remote.remoteEndpoints.isNotEmpty;
    return DirectoryService(
      device: device,
      name: name,
      reference:
          remote?.qualifiedName(device.name) ??
          (name.contains('@') ? name : '$name@${device.name}'),
      kind: remote != null
          ? _remoteServiceTypeLabel(remote)
          : _localServiceTypeLabel(managed!),
      displayName: remote?.displayName,
      iconUrl: remote?.iconUrl,
      running: running,
      state: managed?.state ?? remote!.state,
      runtime: managed?.runtime ?? remote!.runtime,
      pending: controller.remoteServicePendingActions[actionKey],
      addresses: addresses,
      hint: remote?.unconfirmed == true && running
          ? 'Copy verifies the local address and reconnects if needed.'
          : remote?.accessAttached == true && addresses.isEmpty
          ? 'Local forwarding is being prepared.'
          : null,
      onStart: canControl && !running
          ? () =>
                controller.startRemoteService(peerId: peerId, serviceName: name)
          : null,
      onOpen: canControl && running && canOpen
          ? () => controller.openRemoteWebService(
              peerId: peerId,
              serviceName: name,
            )
          : null,
      onConnect: canControl && running && canConnect
          ? () => controller.attachRemoteServiceAccess(
              peerId: peerId,
              serviceName: name,
            )
          : null,
      onConfirmAddress:
          remote != null &&
              (remote.accessAttached || remote.unconfirmed) &&
              running
          ? () => controller.confirmAccessForCopy(peerId, name)
          : null,
      onDisconnect:
          controller.daemonConnectionState.value.isConnected &&
              canControl &&
              remote != null &&
              (remote.accessAttached || remote.unconfirmed)
          ? () => controller.detachRemoteServiceAccess(
              peerId: peerId,
              serviceName: name,
            )
          : null,
      onStop: managed != null && running
          ? () =>
                controller.stopRemoteService(peerId: peerId, serviceName: name)
          : null,
      onRemove: managed != null
          ? () => controller.removeRemoteService(
              peerId: peerId,
              serviceName: name,
            )
          : null,
    );
  }
}

List<DirectoryAddress> _configuredAddresses(LocalServiceView service) => [
  for (final endpoint in service.localEndpoints)
    if (endpoint.hasUsableLocalAddress)
      (
        label:
            '${service.running ? '' : 'Configured '}${endpoint.name ?? endpoint.protocol}',
        value: '${endpoint.localHost}:${endpoint.localPort}',
      ),
];

String _remoteServiceTypeLabel(RemoteServiceListEntryView service) {
  if (service.isWeb) {
    return 'Web';
  }

  final transport = service.transportKind.trim();
  if (transport.isEmpty) {
    return 'TCP';
  }

  return transport.toUpperCase();
}

String _localAccessEndpointLabel(ServiceAccessEndpointView endpoint) {
  final name = endpoint.name.trim();
  if (name.isNotEmpty) {
    return name;
  }

  final protocol = endpoint.protocol.trim();
  if (protocol.isNotEmpty) {
    return protocol.toUpperCase();
  }

  return 'Local address';
}

String _localAccessEndpointValue(ServiceAccessEndpointView endpoint) {
  return '${endpoint.localHost}:${endpoint.localPort}';
}

String _localServiceTypeLabel(LocalServiceView service) {
  if (service.webEndpoint != null) {
    return 'Web';
  }

  final protocol = service.localEndpoints.isEmpty
      ? ''
      : service.localEndpoints.first.protocol.trim();
  if (protocol.isEmpty) {
    return 'TCP';
  }
  return protocol.toUpperCase();
}

class _HomeOnboardingPanel extends GetView<FungiController> {
  const _HomeOnboardingPanel({
    required this.hasDevices,
    required this.onCreateService,
  });

  final bool hasDevices;
  final VoidCallback onCreateService;

  @override
  Widget build(BuildContext context) {
    return EnhancedCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hasDevices ? 'No services are ready yet.' : 'No services yet.',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              hasDevices
                  ? 'This device has no local services yet, and your saved devices are not currently publishing any Web or TCP services you can use here.'
                  : 'Apply a service on this device, or save a device that can host one remotely.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: onCreateService,
                  icon: const Icon(Icons.add_circle),
                  label: const Text('Apply Service'),
                ),
                OutlinedButton.icon(
                  onPressed: controller.openDocumentation,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open Docs'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.message,
    required this.actionLabel,
    required this.onPressed,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return EnhancedCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: onPressed, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}
