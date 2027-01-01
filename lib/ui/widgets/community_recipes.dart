import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

class CommunityRecipesHeading extends StatelessWidget {
  const CommunityRecipesHeading({super.key, this.enabled = true, this.action});
  static const title = 'Community recipes';
  final bool enabled;
  final Widget? action;

  void _showInfo(BuildContext context) {
    if (ModalRoute.isCurrentOf(context) == false) return;
    showDialog<void>(context: context, builder: (_) => const _RecipeInfo());
  }

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(title, style: Theme.of(context).textTheme.labelLarge),
          ),
          IconButton(
            tooltip: 'About community recipes',
            onPressed: enabled ? () => _showInfo(context) : null,
            icon: const Icon(Icons.info_outline, size: 19),
          ),
        ],
      ),
      ?action,
    ],
  );
}

class _RecipeInfo extends StatefulWidget {
  const _RecipeInfo();

  @override
  State<_RecipeInfo> createState() => _RecipeInfoState();
}

class _RecipeInfoState extends State<_RecipeInfo> {
  static final _repository = Uri.https(
    'github.com',
    '/enbop/fungi-service-recipes',
  );
  bool _opening = false, _failed = false;

  Future<void> _openRepository() async {
    if (_opening || ModalRoute.isCurrentOf(context) == false) return;
    setState(() => _opening = true);
    var opened = false;
    try {
      // Stay in the user gesture on web. Never use URLs from recipe metadata.
      opened = await launchUrl(
        _repository,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
    } on Exception {
      // Keep the address available when no external handler is installed.
    } finally {
      if (mounted) {
        setState(() {
          _opening = false;
          _failed = !opened;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(20),
    constraints: const BoxConstraints(maxWidth: 420),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    titlePadding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
    contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
    title: Text(
      CommunityRecipesHeading.title,
      style: Theme.of(context).textTheme.titleLarge,
    ),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Ready-to-use service templates shared by the Fungi community. '
          'Explore their source code, contribute your own recipes, and review permissions before use.',
        ),
        if (_failed) ...[
          const SizedBox(height: 10),
          Semantics(
            liveRegion: true,
            child: const Text('Could not open GitHub. Copy this address.'),
          ),
          SelectableText(_repository.toString()),
        ],
        const SizedBox(height: 12),
        OverflowBar(
          alignment: MainAxisAlignment.end,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: 8,
          overflowSpacing: 4,
          children: [
            TextButton(
              autofocus: true,
              onPressed: () {
                if (ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context);
                }
              },
              child: const Text('Close'),
            ),
            TextButton(
              isSemanticButton: false,
              onPressed: _opening ? null : _openRepository,
              child: Semantics(
                link: true,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.open_in_new, size: 18),
                    SizedBox(width: 8),
                    Flexible(child: Text('View on GitHub')),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
