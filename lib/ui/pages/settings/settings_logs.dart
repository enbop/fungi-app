import 'package:flutter/material.dart';

import 'settings_view.dart';

class SettingsLogs extends StatelessWidget {
  const SettingsLogs({
    super.key,
    required this.logsDirPath,
    required this.currentFile,
    required this.content,
    this.error = '',
    this.scrollController,
    this.onRefresh,
  });

  final String logsDirPath, currentFile, content, error;
  final ScrollController? scrollController;
  final VoidCallback? onRefresh;
  TextStyle _lineStyleFor(BuildContext context, String line) {
    final baseStyle = Theme.of(context).textTheme.bodySmall;
    final lower = line.toLowerCase();

    if (lower.contains('panic') ||
        lower.contains(' error ') ||
        lower.startsWith('error')) {
      return (baseStyle ?? const TextStyle()).copyWith(
        color: Theme.of(context).colorScheme.error,
      );
    }

    if (lower.contains(' warn ') || lower.startsWith('warn')) {
      return (baseStyle ?? const TextStyle()).copyWith(
        color: Colors.orange.shade700,
      );
    }

    if (lower.contains(' info ') || lower.startsWith('info')) {
      return (baseStyle ?? const TextStyle()).copyWith(
        color: Theme.of(context).colorScheme.primary,
      );
    }

    if (lower.contains(' debug ') || lower.startsWith('debug')) {
      return (baseStyle ?? const TextStyle()).copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }

    return baseStyle ?? const TextStyle();
  }

  TextSpan _buildLogSpan(BuildContext context, String content) {
    final lines = content.split('\n');
    final spans = <TextSpan>[];

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      spans.add(TextSpan(text: line, style: _lineStyleFor(context, line)));
      if (index < lines.length - 1) {
        spans.add(const TextSpan(text: '\n'));
      }
    }

    return TextSpan(children: spans);
  }

  @override
  Widget build(BuildContext context) {
    return SettingsPanel(
      title: 'Daemon Logs',
      action: IconButton(
        tooltip: 'Refresh',
        onPressed: onRefresh,
        icon: const Icon(Icons.refresh),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        controller: scrollController,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Log dir: $logsDirPath'),
            const SizedBox(height: 8),
            Text('Current file: ${currentFile.isEmpty ? '-' : currentFile}'),
            if (error.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const Divider(height: 24),
            SelectableText.rich(_buildLogSpan(context, content)),
          ],
        ),
      ),
    );
  }
}
