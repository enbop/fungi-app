import 'package:flutter/material.dart';
import 'directory_device_controls.dart';

/// State and actions supplied by the active daemon or the preview fixture.
/// The detail route observes the same live source as the directory.
mixin WorkspaceSession {
  Widget watch(WidgetBuilder body);
  String get host;
  String get peer;
  String get platform;
  String get version;
  bool get offline;
  bool get external;
  bool get starting;
  bool get disabled => false;
  String get note => '';
  String get error => '';
  VoidCallback? get disconnect => null;
  VoidCallback? get toggle => null;
  VoidCallback? get relaySetup => null;
  Future<void> retry();

  String get label => starting
      ? 'Connecting…'
      : disabled
      ? 'Disabled'
      : offline
      ? 'Offline'
      : external
      ? 'External'
      : 'Online';
  String get retryLabel => disabled ? 'Connect or Start' : 'Retry';

  void show(BuildContext context, {List<Widget>? extras}) {
    final advanced = extras != null;
    showDevicePanel<void>(
      context,
      watch((ctx) {
        final theme = Theme.of(ctx);
        Widget line(String key, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 98,
                child: Text(
                  key,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(child: Text(value, style: theme.textTheme.bodyLarge)),
            ],
          ),
        );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 14, 18, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        advanced ? 'Advanced' : 'This device',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      advanced ? Icons.terminal : Icons.computer_outlined,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(host, style: theme.textTheme.titleMedium),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(),
                if (!advanced) ...[
                  line('System', platform),
                  Row(
                    children: [
                      Expanded(
                        child: line('Device ID', peer.isEmpty ? '—' : peer),
                      ),
                      DeviceIdCopyButton(peer),
                    ],
                  ),
                ],
                line(
                  'Connection',
                  external && !offline ? 'Online · External' : label,
                ),
                line(
                  'Daemon',
                  external ? 'Managed outside Fungi' : 'Managed by Fungi',
                ),
                line('Version', version),
                if (extras != null) ...extras,
                if (error.isNotEmpty)
                  Text(error, style: TextStyle(color: theme.colorScheme.error)),
                if (toggle != null && !disabled)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Run local daemon'),
                    value: true,
                    onChanged: starting ? null : (_) => toggle?.call(),
                  ),
                if (disconnect != null)
                  OutlinedButton(
                    onPressed: starting ? null : disconnect,
                    child: const Text('Disconnect'),
                  ),
                if (relaySetup != null && disabled)
                  TextButton(
                    onPressed: relaySetup,
                    child: const Text('Relay Setup'),
                  ),
                if (offline)
                  FilledButton.icon(
                    onPressed: starting ? null : retry,
                    icon: const Icon(Icons.refresh),
                    label: Text(starting ? 'Connecting…' : retryLabel),
                  ),
                if (external)
                  const Text(
                    'Restart this daemon in the tool that started it.',
                  ),
                const SizedBox(height: 14),
                if (note.isNotEmpty)
                  Text(note, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        );
      }),
    );
  }
}

class SessionBadge extends StatelessWidget {
  const SessionBadge(this.session, {super.key, this.inTree = false});
  final WorkspaceSession session;
  final bool inTree;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return session.watch((context) {
      final color = session.offline
          ? colors.error
          : theme.brightness == Brightness.dark
          ? const Color(0xff8dd9b0)
          : const Color(0xff287452);
      return Tooltip(
        message: 'This device · ${session.host} · ${session.label}',
        child: Material(
          color: inTree
              ? Colors.transparent
              : colors.onSurface.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            key: ValueKey(
              inTree ? 'local-tree-status' : 'local-compact-status',
            ),
            onTap: () => session.show(context),
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: inTree ? 0 : 10,
                vertical: inTree ? 3 : 7,
              ),
              child: LayoutBuilder(
                builder: (ctx, c) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    if (!inTree && c.maxWidth >= 215) ...[
                      Flexible(
                        flex: 2,
                        child: Text(
                          session.host,
                          style: theme.textTheme.labelLarge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        session.label,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: color,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      inTree ? Icons.info_outline : Icons.expand_more,
                      size: 15,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

class ConnectionWarning extends StatelessWidget {
  const ConnectionWarning(this.session, {super.key});
  final WorkspaceSession session;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
          child: Row(
            children: [
              Icon(
                Icons.cloud_off_outlined,
                color: colors.onErrorContainer,
                size: 21,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: () => session.show(context),
                  child: Text(
                    session.starting
                        ? 'Connecting…'
                        : session.disabled
                        ? 'Local daemon disabled'
                        : 'Local daemon offline · ${session.host}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
              ),
              TextButton(
                onPressed: session.starting ? null : session.retry,
                style: TextButton.styleFrom(
                  foregroundColor: colors.onErrorContainer,
                ),
                child: Text(session.retryLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
