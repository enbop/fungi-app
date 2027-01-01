import 'dart:async';
import 'package:flutter/material.dart';
import 'workspace_clipboard.dart';
import 'directory_overlays.dart';
import 'service_directory_model.dart';

Future<T?> showDevicePanel<T>(BuildContext context, Widget content) =>
    showDirectoryPanel<T>(
      context,
      content,
      // A sheet drag calls Navigator.pop directly, bypassing Form.canPop.
      enableDrag: content is! DeviceEditor,
    );

/// The page's SnackBar is behind the device sheet. Keep transient feedback
/// in this route's overlay so closing the sheet also dismisses the message.
class DeviceIdCopyButton extends StatefulWidget {
  const DeviceIdCopyButton(this.id, {super.key, this.size = 18});
  final String id;
  final double size;

  @override
  State<DeviceIdCopyButton> createState() => _DeviceIdCopyButtonState();
}

class _DeviceIdCopyButtonState extends State<DeviceIdCopyButton> {
  final overlay = OverlayPortalController();
  Timer? timer;
  String message = '';

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  void showFeedback(String text) {
    timer?.cancel();
    setState(() => message = text);
    overlay.show();
    timer = Timer(const Duration(seconds: 3), overlay.hide);
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: overlay,
    overlayChildBuilder: (context) => Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: 12,
      right: 12,
      child: IgnorePointer(
        child: Center(
          child: Semantics(
            liveRegion: true,
            child: Material(
              color: Theme.of(context).colorScheme.inverseSurface,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Text(
                  message,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onInverseSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    child: IconButton(
      tooltip: 'Copy device ID',
      onPressed: widget.id.isEmpty
          ? null
          : () => WorkspaceClipboard.begin().write(
              context,
              widget.id,
              'Device ID copied',
              feedback: showFeedback,
            ),
      icon: Icon(Icons.copy_outlined, size: widget.size),
    ),
  );
}

typedef DeviceInput = ({String name, String peer});

class DeviceEditor extends StatefulWidget {
  const DeviceEditor({
    super.key,
    this.device,
    required this.devices,
    this.nearby = const [],
    this.onDiscover,
  });
  final DirectoryDevice? device;
  final List<DirectoryDevice> devices, nearby;
  final Future<List<DirectoryDevice>> Function()? onDiscover;

  @override
  State<DeviceEditor> createState() => _DeviceEditorState();
}

class _DeviceEditorState extends State<DeviceEditor> {
  late final id = TextEditingController(text: widget.device?.peer);
  late final name = TextEditingController(text: widget.device?.name);
  final form = GlobalKey<FormState>();
  bool discovering = false, loading = false;
  bool dirty = false, confirming = false;

  void trackChanges() {
    final changed =
        id.text != (widget.device?.peer ?? '') ||
        name.text != (widget.device?.name ?? '');
    if (dirty != changed) setState(() => dirty = changed);
  }

  Future<void> cancel(bool popped, Object? result) async {
    if (popped || !dirty || confirming) return;
    confirming = true;
    final discard = await showDiscardChanges(context);
    if (mounted && discard && ModalRoute.of(context)!.isCurrent) {
      Navigator.pop(context);
    }
    confirming = false;
  }

  String? discoveryError;
  late List<DirectoryDevice> nearby = widget.nearby;

  Future<void> discover() async {
    setState(() => discovering = !discovering);
    if (!discovering || widget.onDiscover == null) return;
    setState(() {
      loading = true;
      discoveryError = null;
    });
    try {
      nearby = await widget.onDiscover!();
    } catch (error) {
      nearby = [];
      discoveryError = 'Discovery failed: $error';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    id.dispose();
    name.dispose();
    super.dispose();
  }

  void save() {
    if (confirming ||
        !ModalRoute.of(context)!.isCurrent ||
        !form.currentState!.validate()) {
      return;
    }
    Navigator.pop(context, (peer: id.text.trim(), name: name.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final adding = widget.device == null;
    final colors = Theme.of(context).colorScheme;
    InputDecoration field(String label) => InputDecoration(
      labelText: label,
      errorMaxLines: 3,
      filled: true,
      fillColor: colors.onSurface.withValues(alpha: .055),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderSide: BorderSide.none,
        borderRadius: BorderRadius.circular(10),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: colors.primary),
        borderRadius: BorderRadius.circular(10),
      ),
    );
    return Form(
      key: form,
      canPop: !dirty,
      onChanged: trackChanges,
      onPopInvokedWithResult: cancel,
      child: DirectoryPanel(
        adding ? 'Add device' : 'Rename device',
        [
          if (adding) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              minTileHeight: 48,
              minLeadingWidth: 20,
              horizontalTitleGap: 10,
              leading: const Icon(Icons.radar, size: 20),
              title: const Text('Discover via mDNS'),
              trailing: Icon(
                discovering ? Icons.expand_less : Icons.expand_more,
              ),
              onTap: loading ? null : discover,
            ),
            if (loading)
              const LinearProgressIndicator()
            else if (discovering && nearby.isEmpty)
              Text(discoveryError ?? 'No new devices found.')
            else if (discovering)
              for (final d in nearby)
                ListTile(
                  title: Text(d.name),
                  subtitle: Text(d.peer),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() {
                    id.text = d.peer;
                    name.text = d.name;
                    discovering = false;
                  }),
                ),
            const SizedBox(height: 4),
            TextFormField(
              controller: id,
              decoration: field('Device ID'),
              autocorrect: false,
              textInputAction: TextInputAction.next,
              validator: (value) {
                final peer = value?.trim();
                if (peer == null || peer.isEmpty) return 'Enter a device ID';
                return widget.devices.any((d) => d.peer == peer)
                    ? 'Device already saved'
                    : null;
              },
            ),
            const SizedBox(height: 10),
          ],
          TextFormField(
            controller: name,
            autofocus: !adding,
            decoration: field('Device name'),
            validator: (value) =>
                value == null || value.trim().isEmpty ? 'Enter a name' : null,
            onFieldSubmitted: (_) => save(),
          ),
          if (adding) ...[
            const SizedBox(height: 10),
            const Text('Saving a device does not grant it trust.'),
          ],
        ],
        action: FilledButton(
          onPressed: save,
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          child: Text(adding ? 'Save device' : 'Save name'),
        ),
      ),
    );
  }
}

Future<bool> confirmDeviceAction(
  BuildContext context,
  DirectoryDevice device,
  String action,
  String note, {
  String? confirmLabel,
}) => showDirectoryConfirmation(
  context,
  title: '$action ${device.name}?',
  action: confirmLabel ?? action,
  note: note,
  identity: SelectableText(device.peer),
  destructive: action == 'Remove' || action == 'Revoke trust for',
);

enum DeviceAction { rename, remove, trust, revoke, refresh }

class DeviceDetails extends StatelessWidget {
  const DeviceDetails({
    super.key,
    required this.device,
    required this.trusted,
    required this.serviceCount,
    required this.diagnostics,
  });
  final DirectoryDevice device;
  final bool trusted;
  final int serviceCount;
  final Map<String, String> diagnostics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = device.isLocal
        ? 'Local'
        : !device.online
        ? device.offlineLabel
        : device.servicesStale
        ? 'Refresh failed'
        : 'Connected';
    return DirectoryPanel(device.name, [
      Text(
        [
          status,
          '$serviceCount ${serviceCount == 1 ? 'service' : 'services'}',
          if (!device.isLocal) trusted ? 'Trusted' : 'Not trusted',
        ].join(' · '),
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 16),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Device ID'),
        subtitle: SelectableText(device.peer),
        trailing: DeviceIdCopyButton(device.peer, size: 19),
      ),
      if (device.host.isNotEmpty)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Hostname'),
          subtitle: Text(device.host),
        ),
      if (diagnostics.isNotEmpty)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Connection details'),
          children: [
            for (final e in diagnostics.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.key),
                subtitle: SelectableText(e.value),
              ),
          ],
        ),
      if (!device.isLocal) ...[
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(context, DeviceAction.rename),
              icon: const Icon(Icons.edit_outlined, size: 17),
              label: const Text('Rename'),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(context, DeviceAction.refresh),
              icon: const Icon(Icons.refresh, size: 17),
              label: const Text('Refresh'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.shield_outlined),
          title: Text(trusted ? 'Revoke trust' : 'Trust device'),
          onTap: () => Navigator.pop(
            context,
            trusted ? DeviceAction.revoke : DeviceAction.trust,
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          textColor: theme.colorScheme.error,
          iconColor: theme.colorScheme.error,
          leading: const Icon(Icons.delete_outline),
          title: const Text('Remove device'),
          onTap: () => Navigator.pop(context, DeviceAction.remove),
        ),
      ],
    ]);
  }
}

class DeviceTrustList extends StatefulWidget {
  const DeviceTrustList({
    super.key,
    required this.devices,
    required this.trusted,
    required this.onChange,
  });
  final List<DirectoryDevice> devices;
  final Map<String, DirectoryDevice> trusted;
  final Future<bool> Function(DirectoryDevice device, bool trust) onChange;
  @override
  State<DeviceTrustList> createState() => _DeviceTrustListState();
}

class _DeviceTrustListState extends State<DeviceTrustList> {
  late final trusted = Map.of(widget.trusted);
  bool changing = false;

  Widget entry(DirectoryDevice device, bool grant) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(device.name),
    subtitle: Text(device.peer),
    trailing: TextButton(
      onPressed: changing
          ? null
          : () async {
              if (changing) return;
              setState(() => changing = true);
              final changed = await widget.onChange(device, grant);
              if (!mounted) return;
              setState(() => changing = false);
              if (!changed) return;
              setState(() {
                if (grant) {
                  trusted[device.peer] = device;
                } else {
                  trusted.remove(device.peer);
                }
              });
            },
      child: Text(grant ? 'Trust' : 'Revoke'),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final others = widget.devices.where(
      (d) => !d.isLocal && !trusted.containsKey(d.peer),
    );
    return DirectoryPanel('Trusted devices', [
      const Text(
        'Check the device ID before granting trust. Revoking trust keeps the device in your saved list.',
      ),
      const SizedBox(height: 12),
      if (trusted.isEmpty) const Text('No trusted devices.'),
      for (final device in trusted.values) entry(device, false),
      if (others.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          'Other saved devices',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        for (final device in others) entry(device, true),
      ],
    ]);
  }
}
