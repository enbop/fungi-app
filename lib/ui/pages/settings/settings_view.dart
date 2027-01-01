import 'package:flutter/material.dart';
import 'package:fungi_app/ui/widgets/directory_overlays.dart';

typedef CopySetting =
    void Function(BuildContext context, String text, String message);

/// Platform actions live in the host. This view never reads a file or changes
/// the daemon, startup preferences or the system clipboard by itself.
class SettingsView extends StatelessWidget {
  const SettingsView({
    super.key,
    required this.themeMode,
    required this.onTheme,
    required this.version,
    required this.versionDetails,
    required this.configFilePath,
    required this.logDirPath,
    required this.sessionLabel,
    required this.sessionSummary,
    required this.onLogs,
    required this.onTrust,
    required this.onDocumentation,
    required this.onRelay,
    required this.onCopy,
    this.onStop,
    this.onDisconnect,
    this.desktopOptions = const [],
    this.onResetNotice,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onTheme;
  final String version, versionDetails, configFilePath, logDirPath;
  final String sessionLabel, sessionSummary;
  final VoidCallback onLogs, onTrust, onDocumentation, onRelay;
  final VoidCallback? onStop, onDisconnect, onResetNotice;
  final CopySetting onCopy;
  final List<Widget> desktopOptions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget heading(String title) => Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(color: colors.primary),
        ),
      ),
    );

    Widget tile(
      IconData icon,
      String title, {
      String? detail,
      VoidCallback? action,
    }) => ListTile(
      leading: Icon(icon, size: 22),
      title: Text(title),
      subtitle: detail == null ? null : Text(detail),
      trailing: action == null ? null : const Icon(Icons.chevron_right),
      onTap: action,
      enabled: action != null,
    );

    final sessionAction = onDisconnect ?? onStop;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            heading('Common'),
            tile(Icons.language, 'Language', detail: 'English'),
            tile(
              Icons.menu_book,
              'Documentation',
              detail: 'fungi.rs/docs',
              action: onDocumentation,
            ),
            tile(
              Icons.format_paint,
              'Theme',
              detail: _themeTitle(themeMode),
              action: () => _chooseTheme(context),
            ),
            tile(
              Icons.info_outline,
              'App version',
              detail: version,
              action: () => _showVersion(context),
            ),
            tile(
              Icons.folder_open,
              'Path locations',
              detail: 'Config and logs',
              action: () => _showPaths(context),
            ),
            ListTile(
              leading: const Icon(Icons.memory, size: 22),
              title: const Text('Daemon session'),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(sessionLabel),
                  Text(sessionSummary),
                  if (sessionAction != null)
                    TextButton(
                      onPressed: sessionAction,
                      child: Text(onDisconnect != null ? 'Disconnect' : 'Stop'),
                    ),
                ],
              ),
            ),
            tile(Icons.article, 'Open daemon log viewer', action: onLogs),
            const Divider(height: 1),
            heading('Network'),
            tile(Icons.shield_outlined, 'Trusted devices', action: onTrust),
            tile(Icons.hub, 'Relay Configuration', action: onRelay),
            if (desktopOptions.isNotEmpty) ...[
              const Divider(height: 1),
              heading('Desktop'),
              ...desktopOptions,
            ],
            if (onResetNotice != null) ...[
              const Divider(height: 1),
              heading('Debug'),
              tile(
                Icons.refresh,
                'Reset startup relay notice',
                detail: 'Show first-run prompt again',
                action: onResetNotice,
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _themeTitle(ThemeMode mode) => switch (mode) {
    ThemeMode.light => 'Light',
    ThemeMode.dark => 'Dark',
    ThemeMode.system => 'Follow System',
  };

  Future<void> _chooseTheme(BuildContext context) async {
    final selected = await showDirectoryPanel<ThemeMode>(
      context,
      DirectoryPanel('Select Theme', [
        Builder(
          builder: (sheet) => RadioGroup<ThemeMode>(
            groupValue: themeMode,
            onChanged: (mode) {
              if (mode != null) Navigator.of(sheet).pop(mode);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in [
                  ThemeMode.light,
                  ThemeMode.dark,
                  ThemeMode.system,
                ])
                  RadioListTile<ThemeMode>(
                    value: mode,
                    title: Text(_themeTitle(mode)),
                    contentPadding: EdgeInsets.zero,
                  ),
              ],
            ),
          ),
        ),
      ]),
    );
    if (context.mounted && selected != null) onTheme(selected);
  }

  void _showVersion(BuildContext context) => _showDetails(
    context,
    'App version',
    SelectableText(versionDetails),
    copy: (dialog) =>
        onCopy(dialog, versionDetails, 'Version details copied to clipboard'),
  );

  void _showPaths(BuildContext context) {
    Widget section(String title, String path, String empty) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SelectableText(
                  path.isNotEmpty ? path : empty,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              IconButton(
                tooltip: 'Copy',
                onPressed: path.isEmpty
                    ? null
                    : () => onCopy(context, path, 'Path copied to clipboard'),
                icon: const Icon(Icons.copy_all, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
    _showDetails(
      context,
      'Path locations',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          section(
            'Config file',
            configFilePath,
            'Config path is not available yet.',
          ),
          const SizedBox(height: 16),
          section(
            'Logs directory',
            logDirPath,
            'Log path is not available yet.',
          ),
        ],
      ),
    );
  }

  void _showDetails(
    BuildContext context,
    String title,
    Widget content, {
    ValueChanged<BuildContext>? copy,
  }) {
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        scrollable: true,
        insetPadding: const EdgeInsets.all(20),
        constraints: const BoxConstraints(maxWidth: 520),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
        contentPadding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
        actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        content: SizedBox(width: 460, child: content),
        actions: [
          if (copy != null)
            TextButton(
              onPressed: () => copy(dialog),
              child: const Text('Copy'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

/// Logs and relay configuration use a full screen on phones. A single
/// scrolling body keeps actions accessible on compact desktop windows.
class SettingsPanel extends StatelessWidget {
  const SettingsPanel({
    super.key,
    required this.title,
    required this.body,
    this.action,
    this.maxWidth = 760,
  });
  final String title;
  final Widget body;
  final Widget? action;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final content = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (action != null) action!,
              const CloseButton(),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: body),
      ],
    );
    if (size.width < 600 || size.height < 480) {
      return Dialog.fullscreen(child: content);
    }
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(20),
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        maxHeight: size.height * .88,
      ),
      child: content,
    );
  }
}
