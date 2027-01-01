import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pb.dart';
import 'package:fungi_app/ui/widgets/directory_device_controls.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';
import 'package:get/get.dart';

/// Bind the shared panels to saved devices. Trust is always a separate RPC.
class DirectoryDevices {
  DirectoryDevices(this.controller) : _session = controller.sessionKey;
  final Object _session;
  bool get _current => _session == controller.sessionKey;
  final FungiController controller;

  DirectoryDevice device(DeviceInfo info) => DirectoryDevice(
    info.name.isNotEmpty
        ? info.name
        : info.hostname.isNotEmpty
        ? info.hostname
        : info.peerId,
    info.hostname,
    info.peerId,
    online:
        !controller.waitingForInitialServices(info.peerId) &&
        controller.nodeManagementError.value.isEmpty &&
        controller.connectionsForPeer(info.peerId).isNotEmpty,
    connectionNote:
        controller.checkingConnections.value ||
            controller.nodeManagementLoading.value
        ? 'Checking…'
        : controller.nodeManagementError.value.isNotEmpty
        ? 'Unknown'
        : 'Offline',
    readError: controller.accessSettingsFailedForPeer(info.peerId)
        ? 'Could not read saved service access settings.'
        : null,
    servicesStale: controller.peerDeviceServicesError(info.peerId).isNotEmpty,
  );

  DeviceInfo? saved(String id) =>
      controller.addressBook.where((item) => item.peerId == id).firstOrNull;

  Future<DirectoryDevice?> edit(
    BuildContext context,
    List<DirectoryDevice> devices, [
    DirectoryDevice? target,
  ]) async {
    final discovered = <String, DeviceInfo>{};
    final result = await showDevicePanel<DeviceInput>(
      context,
      DeviceEditor(
        devices: devices,
        device: target,
        onDiscover: () async {
          if (!_current) return [];
          final response = await controller.fungiClient.listMdnsDevices(
            Empty(),
          );
          discovered.clear();
          for (final info in response.devices) {
            if (!devices.any((d) => d.peer == info.peerId)) {
              discovered[info.peerId] = info;
            }
          }
          return discovered.values.map(device).toList();
        },
      ),
    );
    if (result == null || !context.mounted || !_current) return null;
    final current = saved(result.peer);
    if ((target == null) != (current == null)) {
      Get.snackbar('Device list changed', 'Refresh and try again.');
      return null;
    }
    // Preserve discovery addresses and metadata without mutating a live snapshot.
    final original = current ?? discovered[result.peer];
    final info = original == null
        ? DeviceInfo(peerId: result.peer)
        : DeviceInfo.fromBuffer(original.writeToBuffer());
    info.name = result.name;
    try {
      await controller.saveAddressBookPeer(info);
    } catch (_) {
      // The controller reports the failure and rethrows to keep the old selection.
      return null;
    }
    final updated = saved(result.peer);
    if (!_current || updated == null || updated.name != result.name) {
      return null;
    }
    return device(updated);
  }

  Future<bool> changeTrust(
    BuildContext context,
    DirectoryDevice target,
    bool grant,
  ) async {
    if (!_current) return false;
    final confirmed = await confirmDeviceAction(
      context,
      target,
      grant ? 'Trust' : 'Revoke trust for',
      grant
          ? 'Only trust a device if you recognize its ID.'
          : 'This keeps the device in your saved list.',
      confirmLabel: grant ? 'Trust' : 'Revoke trust',
    );
    if (!context.mounted || !_current || !confirmed) return false;
    try {
      if (grant) {
        final info = saved(target.peer);
        if (info == null) return false;
        await controller.addTrustedDevice(info);
      } else {
        await controller.removeTrustedDevice(target.peer);
      }
      return controller.trustedDevices.any((p) => p.peerId == target.peer) ==
          grant;
    } catch (error) {
      Get.snackbar('Trust update failed', '$error');
      return false;
    }
  }

  Future<void> showTrustList(BuildContext context) async {
    try {
      await controller.updateTrustedDevices();
    } catch (error) {
      Get.snackbar('Failed to refresh trusted devices', '$error');
    }
    if (!context.mounted || !_current) return;
    await showDevicePanel<void>(
      context,
      DeviceTrustList(
        devices: controller.addressBook.map(device).toList(),
        trusted: {
          for (final info in controller.trustedDevices)
            info.peerId: device(saved(info.peerId) ?? info),
        },
        onChange: (target, grant) => changeTrust(context, target, grant),
      ),
    );
  }

  Future<void> inspect(
    BuildContext context,
    List<DirectoryDevice> devices,
    DirectoryDevice target,
    int count,
  ) async {
    final id = target.peer;
    final info = saved(id);
    final connections = controller.connectionsForPeer(id);
    final latency = controller.bestLatencyForPeer(id);
    final error = controller.peerDeviceServicesError(id);
    final action = await showDevicePanel<DeviceAction>(
      context,
      DeviceDetails(
        device: target,
        serviceCount: count,
        trusted: controller.trustedDevices.any((info) => info.peerId == id),
        diagnostics: {
          if (info != null) ...{
            if (info.os.isNotEmpty) 'OS': info.os,
            if (info.version.isNotEmpty) 'Version': info.version,
            if (info.publicIp.isNotEmpty) 'Public IP': info.publicIp,
            if (info.privateIps.isNotEmpty)
              'Private IPs': info.privateIps.join(', '),
            if (info.multiaddrs.isNotEmpty)
              'Multiaddrs': info.multiaddrs.join('\n'),
            if (latency != null) 'Best latency': '$latency ms',
            'Connections': '${connections.length}',
            for (final connection in connections)
              '${connection.direction} ${connection.connectionId}': [
                connection.isRelay ? 'Relay' : 'Direct',
                if (connection.hasLastRttMs()) '${connection.lastRttMs} ms',
                '${connection.activeStreamsTotal} streams',
                connection.remoteAddr,
              ].join(' · '),
            if (error.isNotEmpty) 'Last refresh error': error,
          },
        },
      ),
    );
    if (!context.mounted || !_current || action == null || saved(id) == null) {
      return;
    }
    switch (action) {
      case DeviceAction.rename:
        await edit(context, devices, target);
      case DeviceAction.remove:
        final confirmed = await confirmDeviceAction(
          context,
          target,
          'Remove',
          'This removes the saved device and its services from this directory and revokes its trust.',
        );
        if (!context.mounted || !_current || !confirmed) return;
        try {
          await controller.deleteDevice(id);
        } catch (_) {
          // deleteDevice already reports daemon errors.
        }
      case DeviceAction.trust:
      case DeviceAction.revoke:
        await changeTrust(context, target, action == DeviceAction.trust);
      case DeviceAction.refresh:
        await controller.refreshServiceDirectory(peerId: id);
    }
  }
}
