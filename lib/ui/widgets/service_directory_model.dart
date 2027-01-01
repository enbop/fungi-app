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
    this.connectionNote,
    this.servicesStale = false,
    this.readError,
  });

  final String name, host, peer;
  final bool online, isLocal;
  final String? connectionNote, readError;
  final bool servicesStale;
  String get offlineLabel => connectionNote ?? 'Offline';
  String? get refreshIssue => !online
      ? null
      : servicesStale
      ? 'Refresh failed'
      : readError;
  String? get serviceNote => !online
      ? offlineLabel
      : refreshIssue != null
      ? 'Refresh failed'
      : null;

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
        device.servicesStale ||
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
}

typedef DeviceIdPart = ({String text, bool highlighted});
typedef DirectoryMatches = Map<DirectoryService, List<DeviceIdPart>>;

/// Both views consume the same snapshot. An empty list is a name-only hit.
DirectoryMatches searchDirectory(
  Iterable<DirectoryService> services,
  String input, {
  bool includeDeviceIds = false,
}) {
  final terms = input
      .trim()
      .split(RegExp(r'[\s@]+'))
      .where((t) => t.isNotEmpty)
      .toSet();
  final matches = <DirectoryService, List<DeviceIdPart>>{};
  final snippets = <String, List<DeviceIdPart>>{};
  for (final s in services) {
    final peer = s.device.peer;
    // With no alias or hostname the native adapter uses the ID as a label.
    // The same fallback can also appear in the qualified reference.
    final reference = s.reference.endsWith('@$peer')
        ? s.reference.substring(0, s.reference.length - peer.length - 1)
        : s.reference;
    final names = [
      s.name,
      if (s.displayName != null) s.displayName!,
      if (s.device.name != peer) s.device.name,
      if (reference != peer) reference,
    ].join(' ').toLowerCase();
    if (terms.every(
      (term) =>
          names.contains(term.toLowerCase()) ||
          (includeDeviceIds && peer.contains(term)),
    )) {
      matches[s] = includeDeviceIds
          ? snippets.putIfAbsent(peer, () => _idSnippet(peer, terms))
          : const [];
    }
  }
  return matches;
}

/// Keep every literal hit (including overlaps), with a few characters of
/// context. A long match can wrap, so the actual query is never elided.
List<DeviceIdPart> _idSnippet(String peer, Set<String> terms) {
  final marked = List.filled(peer.length, false);
  for (final term in terms) {
    var start = peer.indexOf(term);
    while (start >= 0) {
      marked.fillRange(start, start + term.length, true);
      start = peer.indexOf(term, start + 1);
    }
  }
  if (!marked.contains(true)) return const [];
  const context = 3;
  final parts = <DeviceIdPart>[];
  for (int i = 0; i < peer.length;) {
    final start = i;
    final hit = marked[i++];
    while (i < peer.length && marked[i] == hit) {
      i++;
    }
    var text = peer.substring(start, i);
    final left = start == 0 ? 0 : context;
    final right = i == peer.length ? 0 : context;
    if (!hit && text.length > left + right + 1) {
      text =
          '${peer.substring(start, start + left)}…${peer.substring(i - right, i)}';
    }
    parts.add((text: text, highlighted: hit));
  }
  return parts;
}
