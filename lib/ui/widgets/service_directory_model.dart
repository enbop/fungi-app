import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:fungi_app/app/models/service_list_entry_order.dart';

@immutable
class DirectoryDevice {
  const DirectoryDevice(
    this.name,
    this.host,
    this.peer, {
    this.online = true,
    this.isLocal = false,
  });

  final String name, host, peer;
  final bool online, isLocal;

  // Device labels may change while the user is browsing the directory.
  String get id => isLocal ? 'local' : 'remote::$peer';
  String serviceId(String name) => '$id::$name';

  @override
  bool operator ==(Object other) => other is DirectoryDevice && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

typedef DirectoryAddress = ({String label, String value});

enum ServiceQuickAction {
  open('Open web service'),
  connect('Connect and copy address'),
  copy('Copy local address'),
  start('Start service'),
  addresses('Show addresses');

  const ServiceQuickAction(this.label);
  final String label;
}

/// A snapshot. The source supplies only the operations supported by this entry.
@immutable
class DirectoryService {
  const DirectoryService({
    required this.device,
    required this.name,
    required this.reference,
    required this.kind,
    required this.running,
    this.state = 'Stopped',
    this.pending,
    this.runtime,
    this.displayName,
    this.iconUrl,
    this.port,
    this.addresses = const [],
    this.hint,
    this.onStart,
    this.onOpen,
    this.onConnect,
    this.onConfirmAddress,
    this.onDisconnect,
    this.onStop,
    this.onRemove,
  });

  final DirectoryDevice device;
  final String name, reference, kind, state;
  final String? pending, runtime, displayName, hint, iconUrl;
  final int? port;
  final bool running;
  final List<DirectoryAddress> addresses;
  final FutureOr<void> Function()? onStart, onOpen, onConnect;
  final Future<bool> Function()? onConfirmAddress;
  final FutureOr<void> Function()? onDisconnect, onStop, onRemove;

  String get id => device.serviceId(name);
  ServiceListEntryOrder get order =>
      ServiceListEntryOrder(reference: reference, stableId: id);

  bool get starting =>
      pending == 'start' || state.trim().toLowerCase() == 'starting';
  bool get busy => pending != null || starting;

  String get status {
    if (!device.online ||
        starting ||
        (!running &&
            (state.trim().isEmpty ||
                state.trim().toLowerCase() == 'unknown'))) {
      return 'Unknown';
    }
    return running ? 'Running' : 'Stopped';
  }

  ServiceQuickAction? get quickAction {
    if (status == 'Unknown' || busy) return null;
    if (!running) return onStart == null ? null : ServiceQuickAction.start;
    if (onOpen != null) return ServiceQuickAction.open;
    if (onConnect != null) return ServiceQuickAction.connect;
    // Configured ports on a remote device are not local forwarded addresses.
    if (!device.isLocal && onDisconnect == null) return null;
    if (addresses.isEmpty) return null;
    return addresses.length == 1
        ? ServiceQuickAction.copy
        : ServiceQuickAction.addresses;
  }

  String get label => starting
      ? 'Starting'
      : switch (pending) {
          'connect' => 'Connecting',
          'open' => 'Opening',
          'disconnect' => 'Disconnecting',
          'stop' => 'Stopping',
          'remove' => 'Removing',
          _ => status,
        };

  bool matches(String input) {
    final text =
        '$name $reference ${displayName ?? ''} ${device.name} ${device.host} ${device.peer}'
            .toLowerCase();
    return input.toLowerCase().split(RegExp(r'[\s@]+')).every(text.contains);
  }
}
