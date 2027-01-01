import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/ui/widgets/help_tooltip.dart';
import 'package:get/get.dart';
import 'package:fungi_app/ui/widgets/directory_overlays.dart';
import 'settings_view.dart';

Future<void> showRelaySettingsDialog(BuildContext context) {
  return showDialog(
    context: context,
    builder: (_) => const _RelaySettingsDialog(),
  );
}

class _RelaySettingsDialog extends StatefulWidget {
  const _RelaySettingsDialog();

  @override
  State<_RelaySettingsDialog> createState() => _RelaySettingsDialogState();
}

class _RelaySettingsDialogState extends State<_RelaySettingsDialog> {
  final controller = Get.find<FungiController>();
  final address = TextEditingController();
  bool editing = false;
  bool saving = false;
  bool confirming = false;

  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (saving || confirming) return;
    if (address.text.trim().isNotEmpty) {
      confirming = true;
      final discard = await showDiscardChanges(context);
      confirming = false;
      if (!mounted || !discard) return;
    }
    address.clear();
    setState(() => editing = false);
  }

  Future<void> _save() async {
    final value = address.text.trim();
    if (value.isEmpty || saving || confirming) return;
    setState(() => saving = true);
    try {
      await controller.addCustomRelayAddress(value);
      if (!mounted) return;
      if (controller.relayConfig.value.customRelayAddresses.contains(value)) {
        address.clear();
        setState(() => editing = false);
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: !editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && editing) _cancel();
      },
      child: SettingsPanel(
        title: editing ? 'Add Custom Relay' : 'Relay Configuration',
        maxWidth: editing ? 560 : 920,
        body: editing
            ? ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  TextField(
                    autofocus: true,
                    enabled: !saving,
                    controller: address,
                    decoration: const InputDecoration(
                      labelText: 'Relay multiaddr',
                      hintText: 'Enter a relay address',
                    ),
                    maxLines: 3,
                  ),
                  const SizedBox(height: 16),
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: saving ? null : _cancel,
                        child: const Text('Cancel'),
                      ),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: address,
                        builder: (_, text, _) => FilledButton(
                          onPressed: saving || text.text.trim().isEmpty
                              ? null
                              : _save,
                          child: const Text('Add'),
                        ),
                      ),
                    ],
                  ),
                ],
              )
            : Obx(() {
                final relayConfig = controller.relayConfig.value;

                return ListView(
                  key: const PageStorageKey('relay-settings'),
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text('Saved immediately. Restart to apply.'),
                    if (controller.relayConfigError.value.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          controller.relayConfigError.value,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (controller.relayConfigNotice.value.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _InfoBanner(
                          message: controller.relayConfigNotice.value,
                        ),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      'Relay Behavior',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    _CompactRelaySwitchTile(
                      value: relayConfig.relayEnabled,
                      title: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: Text('Enable relays')),
                          SizedBox(width: 6),
                          HelpTooltip(
                            title: 'Enable relays',
                            message:
                                'Turn this off if you want fungi to avoid relay-assisted connectivity entirely.',
                          ),
                        ],
                      ),
                      onChanged: controller.setRelayEnabled,
                    ),
                    _CompactRelaySwitchTile(
                      value: relayConfig.useCommunityRelays,
                      title: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: Text('Use community relays')),
                          SizedBox(width: 6),
                          HelpTooltip(
                            title: 'Community relays',
                            message:
                                'Use the shared relay pool maintained for general connectivity. Turn this off if you want to rely only on your own relay addresses.',
                          ),
                        ],
                      ),
                      onChanged: controller.setUseCommunityRelays,
                    ),
                    const SizedBox(height: 16),
                    _AddressSection(
                      title: 'Custom Relays',
                      helpMessage:
                          'These relay addresses are stored in config and merged into the final relay set when relays are enabled.',
                      emptyMessage: 'No custom relays configured yet.',
                      addresses: relayConfig.customRelayAddresses,
                      trailing: FilledButton.icon(
                        onPressed: () => setState(() => editing = true),
                        icon: const Icon(Icons.add),
                        label: const Text('Add Relay'),
                      ),
                      removeLabel: 'Remove',
                      onRemove: controller.removeCustomRelayAddress,
                    ),
                    const SizedBox(height: 20),
                    _EffectiveRelaySection(
                      addresses: relayConfig.effectiveRelayAddresses,
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        FilledButton.icon(
                          onPressed:
                              controller.daemonConnectionState.value.isConnected
                              ? controller.restartDaemon
                              : null,
                          icon: const Icon(Icons.restart_alt),
                          label: const Text('Restart Daemon'),
                        ),
                        OutlinedButton.icon(
                          onPressed: controller.refreshRelayConfig,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Refresh'),
                        ),
                      ],
                    ),
                  ],
                );
              }),
      ),
    );
  }
}

class _CompactRelaySwitchTile extends StatelessWidget {
  const _CompactRelaySwitchTile({
    required this.value,
    required this.title,
    required this.onChanged,
  });

  final bool value;
  final Widget title;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: title,
      trailing: Transform.scale(
        scale: 0.82,
        alignment: Alignment.centerRight,
        child: Switch(value: value, onChanged: onChanged),
      ),
      onTap: () => onChanged(!value),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(message),
    );
  }
}

class _AddressSection extends StatelessWidget {
  const _AddressSection({
    required this.title,
    required this.helpMessage,
    required this.emptyMessage,
    required this.addresses,
    required this.trailing,
    required this.removeLabel,
    required this.onRemove,
  });

  final String title;
  final String helpMessage;
  final String emptyMessage;
  final List<String> addresses;
  final Widget trailing;
  final String removeLabel;
  final Future<void> Function(String address) onRemove;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final stacked = constraints.maxWidth < 520;
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(width: 6),
                      HelpTooltip(title: title, message: helpMessage),
                    ],
                  ),
                  const SizedBox(height: 12),
                  trailing,
                ],
              );
            }

            return Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(width: 6),
                      HelpTooltip(title: title, message: helpMessage),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                trailing,
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        if (addresses.isEmpty)
          Text(emptyMessage, style: Theme.of(context).textTheme.bodyMedium)
        else
          ...addresses.map(
            (address) => Card(
              child: ListTile(
                title: SelectableText(address),
                trailing: TextButton(
                  onPressed: () => onRemove(address),
                  child: Text(removeLabel),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _EffectiveRelaySection extends StatelessWidget {
  const _EffectiveRelaySection({required this.addresses});

  final List<dynamic> addresses;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                'Effective Relays',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(width: 6),
            const HelpTooltip(
              title: 'Effective relays',
              message:
                  'This is the final relay list the daemon will use after restart, including community and custom relay addresses.',
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (addresses.isEmpty)
          Text(
            'No effective relays configured.',
            style: Theme.of(context).textTheme.bodyMedium,
          )
        else
          ...addresses.map(
            (entry) => Card(
              child: ListTile(
                title: SelectableText(entry.address),
                subtitle: Text(entry.source),
              ),
            ),
          ),
      ],
    );
  }
}
