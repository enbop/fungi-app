import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:fungi_app/ui/widgets/community_recipes.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';
import 'sample_network.dart';

class ApplyPreview extends StatefulWidget {
  const ApplyPreview({
    super.key,
    required this.devices,
    required this.services,
    required this.initial,
  });
  final List<DirectoryDevice> devices;
  final List<SampleService> services;
  final DirectoryDevice initial;
  @override
  State<ApplyPreview> createState() => _ApplyPreviewState();
}

class _ApplyPreviewState extends State<ApplyPreview> {
  late DirectoryDevice target = widget.initial.online ? widget.initial : local;
  final instance = TextEditingController(text: 'redis');
  String recipe = 'Redis', file = '', error = '';
  bool useFile = false, review = false;
  String get name => useFile
      ? file.replaceFirst(RegExp(r'\.fungi\.md$', caseSensitive: false), '')
      : instance.text.trim();
  @override
  void dispose() {
    instance.dispose();
    super.dispose();
  }

  void next() {
    if (review) {
      Navigator.pop(
        context,
        SampleService(
          target,
          name,
          useFile
              ? 'Unknown'
              : recipe == 'Redis'
              ? 'TCP'
              : 'Web',
          useFile
              ? null
              : recipe == 'Redis'
              ? 6379
              : 3000,
          running: false,
        ),
      );
      return;
    }
    setState(() {
      error = '';
      if (useFile && !file.toLowerCase().endsWith('.fungi.md')) {
        error = 'Choose a .fungi.md service file.';
      } else if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,59}$').hasMatch(name)) {
        error =
            'Use a service name of 1–60 letters, numbers, dots, dashes or underscores.';
      } else if (widget.services.any(
        (s) => s.device == target && s.name.toLowerCase() == name.toLowerCase(),
      )) {
        error = 'A service with this name already exists on this device.';
      } else {
        review = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(review ? 'Review service' : 'Apply service')),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (review) ...[
              ListTile(
                title: const Text('Target device'),
                subtitle: Text(target.name),
              ),
              ListTile(
                title: const Text('Source'),
                subtitle: Text(useFile ? file : recipe),
              ),
              ListTile(
                title: const Text('Instance name'),
                subtitle: Text(name),
              ),
            ] else ...[
              DropdownButtonFormField<DirectoryDevice>(
                initialValue: target,
                decoration: const InputDecoration(labelText: 'Target device'),
                items: [
                  for (final d in widget.devices)
                    DropdownMenuItem(
                      value: d,
                      enabled: d.online,
                      child: Text(d.name + (d.online ? '' : ' · Offline')),
                    ),
                ],
                onChanged: (d) => setState(() {
                  target = d!;
                  error = '';
                }),
              ),
              const SizedBox(height: 24),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Recipe')),
                  ButtonSegment(value: true, label: Text('Service file')),
                ],
                selected: {useFile},
                onSelectionChanged: (v) => setState(() {
                  useFile = v.first;
                  error = '';
                }),
              ),
              const SizedBox(height: 16),
              if (useFile)
                OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: Text(file.isEmpty ? 'Choose .fungi.md file' : file),
                  onPressed: () async {
                    final result = await FilePicker.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: ['md'],
                      withData: false,
                    );
                    if (mounted && result != null) {
                      setState(() {
                        file = result.files.single.name;
                        error = '';
                      });
                    }
                  },
                )
              else ...[
                const CommunityRecipesHeading(),
                DropdownButtonFormField<String>(
                  initialValue: recipe,
                  decoration: const InputDecoration(
                    hintText: 'Choose a recipe',
                  ),
                  items: [
                    for (final r in ['Redis', 'Grafana'])
                      DropdownMenuItem(value: r, child: Text(r)),
                  ],
                  onChanged: (v) => setState(() {
                    recipe = v!;
                    instance.text = recipe.toLowerCase();
                    error = '';
                  }),
                ),
                TextField(
                  controller: instance,
                  decoration: const InputDecoration(labelText: 'Instance name'),
                  onChanged: (_) => setState(() {
                    error = '';
                  }),
                ),
              ],
              if (error.isNotEmpty)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
            const SizedBox(height: 24),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => review
                      ? setState(() => review = false)
                      : Navigator.pop(context),
                  child: Text(review ? 'Edit' : 'Cancel'),
                ),
                FilledButton(
                  onPressed: next,
                  child: Text(review ? 'Apply to device' : 'Review'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
