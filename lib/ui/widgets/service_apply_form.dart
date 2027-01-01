import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fungi_app/app/models/service_apply_result.dart';

import 'community_recipes.dart';
import 'directory_overlays.dart';

typedef ServiceTarget = ({String id, String label, bool available});
typedef CatalogRecipe = ({String id, String label});
typedef ServiceApplyRequest = ({
  String? peer,
  String? recipe,
  String name,
  String path,
  bool start,
});

/// The host owns file selection, catalog access and the apply transaction.
/// The form owns one draft for the entire route, including window resizes.
class ServiceApplyForm extends StatefulWidget {
  const ServiceApplyForm({
    super.key,
    required this.targets,
    this.initialPeer,
    required this.pickFile,
    required this.recipes,
    required this.details,
    required this.submit,
  });

  final List<ServiceTarget> targets;
  final String? initialPeer;
  final Future<String?> Function() pickFile;
  final Future<List<CatalogRecipe>> Function(bool refresh) recipes;
  final Future<List<String>> Function(String id, bool refresh) details;
  final Future<ServiceApplyResult?> Function(
    ServiceApplyRequest request,
    Future<bool> Function(List<String> warnings) review,
  )
  submit;

  Future<void> show(BuildContext context) => showDialog<void>(
    context: context,
    useSafeArea: false,
    barrierDismissible: false,
    builder: (_) => this,
  );

  @override
  State<ServiceApplyForm> createState() => _ServiceApplyFormState();
}

class _ServiceApplyFormState extends State<ServiceApplyForm> {
  final _name = TextEditingController();
  final _errorKey = GlobalKey();
  late String _peer = widget.initialPeer ?? '';
  String _path = '';
  bool _recipe = true, _start = false, _busy = false, _closing = false;
  bool _dirty = false, _loading = false, _reading = false;
  int _request = 0;
  List<CatalogRecipe>? _recipes;
  List<String> _details = const [];
  String? _id, _error, _partial;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing || _busy || !ModalRoute.of(context)!.isCurrent) return;
    _closing = true;
    if (_dirty && !await showDiscardChanges(context)) {
      _closing = false;
      return;
    }
    if (mounted && ModalRoute.of(context)!.isCurrent) Navigator.pop(context);
  }

  void _report(String message, {bool partial = false}) {
    setState(() {
      if (partial) {
        _partial = '$_identity\n$message';
        _dirty = false;
      } else {
        _error = message;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _errorKey.currentContext;
      if (target != null) Scrollable.ensureVisible(target);
    });
  }

  String _peerHint(String peer) =>
      peer.length > 12 ? '…${peer.substring(peer.length - 8)}' : peer;

  String get _identity {
    final device = _peer.isEmpty
        ? 'This device'
        : '${widget.targets.firstWhere((t) => t.id == _peer).label} · ${_peerHint(_peer)}';
    final name = _recipe
        ? (_name.text.trim().isEmpty ? _id : _name.text.trim())
        : _path.split(RegExp(r'[/\\]')).last;
    return '$name · $device';
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final path = await widget.pickFile();
      if (mounted && path != null) {
        setState(() {
          _path = path;
          _dirty = true;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) _report('Could not select a service file: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading || _busy) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _reading = false;
      _error = null;
    });
    try {
      final recipes = await widget.recipes(refresh);
      if (!mounted || request != _request) return;
      setState(() {
        _recipes = recipes;
        _loading = false;
        _details = const [];
      });
      if (_id != null && !recipes.any((item) => item.id == _id)) {
        if (_name.text.trim() == _id) _name.clear();
        await _select(null);
        if (mounted) {
          _report('Recipe no longer available. Choose another recipe.');
        }
        return;
      }
      await _select(
        _id ?? (refresh ? null : recipes.firstOrNull?.id),
        refresh: refresh,
      );
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _loading = false);
      _report('Failed to load recipes: $error');
    }
  }

  Future<void> _select(String? id, {bool refresh = false}) async {
    final request = ++_request;
    if (id != null && (_name.text.trim().isEmpty || _name.text.trim() == _id)) {
      _name.text = id;
    }
    setState(() {
      _id = id;
      _details = const [];
      _reading = id != null;
      _error = null;
    });
    if (id == null) return;
    try {
      final details = await widget.details(id, refresh);
      if (!mounted || request != _request) return;
      setState(() {
        _details = details;
        _reading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _reading = false);
      _report('Failed to load recipe details: $error');
    }
  }

  Future<bool> _review(List<String> warnings) async {
    if (!mounted || !ModalRoute.of(context)!.isCurrent) return false;
    if (warnings.isEmpty) return true;
    final proceed = await showDirectoryConfirmation(
      context,
      title: 'Review Warnings',
      identity: Text(_identity),
      action: 'Continue',
      note: warnings.map((warning) => '• $warning').join('\n\n'),
    );
    return mounted && proceed && ModalRoute.of(context)!.isCurrent;
  }

  Future<void> _submit() async {
    if (_busy || _closing || !ModalRoute.of(context)!.isCurrent) return;
    if (_recipe && (_id == null || _id!.isEmpty)) {
      return _report('Choose a recipe first');
    }
    if (!_recipe && _path.trim().isEmpty) {
      return _report('Select a service file first');
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final result = await widget.submit((
        peer: _peer.isEmpty ? null : _peer,
        recipe: _recipe ? _id : null,
        name: _name.text.trim(),
        path: _path.trim(),
        start: _start,
      ), _review);
      if (!mounted || result == null) return;
      if (result.isComplete) {
        _closing = true;
        final route = ModalRoute.of(context)!;
        if (route.isCurrent) {
          Navigator.pop(context);
        } else if (route.isActive) {
          // A later route (e.g. a connection notice) belongs to its caller.
          Navigator.of(context).removeRoute(route);
        }
      } else {
        _report(
          result.message,
          partial: result.disposition == ServiceApplyDisposition.partial,
        );
      }
    } catch (error) {
      if (mounted) _report(error.toString());
    } finally {
      if (mounted && !_closing) setState(() => _busy = false);
    }
  }

  Widget _field(String label, Widget field, {Widget? heading}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      heading ?? Text(label, style: Theme.of(context).textTheme.labelLarge),
      const SizedBox(height: 6),
      Semantics(label: label, child: field),
    ],
  );

  static const _decoration = InputDecoration(
    isDense: true,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(10)),
    ),
    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 13),
  );

  Widget _targetLabel(ServiceTarget target) {
    final theme = Theme.of(context);
    final name = Text(
      target.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: target.available ? null : TextStyle(color: theme.disabledColor),
    );
    final description = [
      target.label,
      if (!target.available) 'Offline',
      if (target.id.isNotEmpty) 'Peer ID ${target.id}',
    ].join(', ');
    // Keep a single selection action on the framework's menu item. Its
    // full-width content, including the space around the ID, is one hit area.
    return Semantics(
      label: description,
      excludeSemantics: true,
      enabled: target.available && !_busy,
      child: Container(
        color: Colors.transparent,
        width: double.infinity,
        child: target.id.isEmpty
            ? name
            : LayoutBuilder(
                builder: (context, box) {
                  final secondary = theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  );
                  final label = target.available
                      ? name
                      : Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            name,
                            Text('Offline', style: secondary),
                          ],
                        );
                  final id = Text(
                    'ID ${_peerHint(target.id)}',
                    textAlign: TextAlign.end,
                    textDirection: TextDirection.ltr,
                    style: secondary,
                  );
                  if (box.maxWidth <
                      MediaQuery.textScalerOf(context).scale(14) * 16) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [label, id],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: label),
                      const SizedBox(width: 12),
                      id,
                    ],
                  );
                },
              ),
      ),
    );
  }

  Widget _target() {
    final targets = [
      (id: '', label: 'This device', available: true),
      ...widget.targets,
    ];
    return _field(
      'Target device',
      DropdownButtonFormField<String>(
        key: const ValueKey('apply-target'),
        decoration: _decoration,
        initialValue: _peer,
        isExpanded: true,
        isDense: false,
        itemHeight: null,
        // Let only the selected row determine the closed field's height.
        selectedItemBuilder: (_) => [
          for (final target in targets)
            if (target.id == _peer)
              _targetLabel(target)
            else
              const SizedBox.shrink(),
        ],
        items: [
          for (final target in targets)
            DropdownMenuItem(
              value: target.id,
              enabled: target.available,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: _targetLabel(target),
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (value) => setState(() {
                _peer = value!;
                _error = null;
                _dirty = true;
              }),
      ),
    );
  }

  Widget _source() => _field(
    'Source',
    SegmentedButton<bool>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      segments: const [
        ButtonSegment(value: true, label: Text('Recipe')),
        ButtonSegment(value: false, label: Text('Service file')),
      ],
      selected: {_recipe},
      onSelectionChanged: _busy
          ? null
          : (selected) {
              if (_recipe == selected.single) return;
              setState(() {
                // Late catalog results must not overwrite a file apply error.
                _recipe = selected.single;
                _request++;
                _loading = _reading = false;
                _error = null;
              });
              if (!_recipe) return;
              if (_recipes == null) {
                _load();
              } else if (_id != null && _details.isEmpty) {
                _select(_id);
              }
            },
    ),
  );

  Widget _catalog() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _field(
        CommunityRecipesHeading.title,
        _recipes?.isEmpty ?? true
            ? Text(
                _loading
                    ? 'Loading recipes…'
                    : 'No recipes are currently available.',
              )
            : DropdownButtonFormField<String>(
                key: ValueKey(('apply-recipe', _id)),
                isExpanded: true,
                itemHeight: null,
                initialValue: _id,
                hint: const Text('Choose a recipe'),
                decoration: _decoration,
                items: [
                  for (final item in _recipes!)
                    DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        item.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy || _loading
                    ? null
                    : (value) {
                        _dirty = true;
                        _select(value);
                      },
              ),
        heading: CommunityRecipesHeading(
          enabled: !_busy,
          action: TextButton(
            onPressed: _busy || _loading ? null : () => _load(refresh: true),
            child: const Text('Refresh'),
          ),
        ),
      ),
      const SizedBox(height: 14),
      _field(
        'Instance name',
        TextField(
          key: const ValueKey('apply-name'),
          controller: _name,
          enabled: !_busy,
          textInputAction: TextInputAction.done,
          decoration: _decoration.copyWith(
            hintText: 'Defaults to the recipe ID',
          ),
          onChanged: (_) => _dirty = true,
        ),
      ),
      if (_reading || _loading) const LinearProgressIndicator(),
      if (_details.isNotEmpty)
        ExpansionTile(
          key: PageStorageKey(_id),
          tilePadding: EdgeInsets.zero,
          title: const Text('Recipe details'),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final line in _details) Text(line)],
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = size.width < 600 || size.height < 480;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unavailable =
        _peer.isNotEmpty &&
        !widget.targets.any((t) => t.id == _peer && t.available);
    final body = Column(
      key: const ValueKey('apply-body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final pair =
                box.maxWidth >= 500 &&
                MediaQuery.textScalerOf(context).scale(14) <= 17;
            return Flex(
              direction: pair ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: pair
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pair) Expanded(child: _target()) else _target(),
                if (pair)
                  const SizedBox(width: 16)
                else
                  const SizedBox(height: 16),
                if (pair) Expanded(child: _source()) else _source(),
              ],
            );
          },
        ),
        if (unavailable) const Text('Device offline. Choose another target.'),
        const SizedBox(height: 12),
        if (_recipe)
          _catalog()
        else
          Material(
            color: colors.onSurface.withValues(alpha: .055),
            borderRadius: BorderRadius.circular(12),
            child: ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: const Icon(Icons.upload_file),
              title: Text(
                _path.isEmpty ? 'Choose service file' : _path,
                style: TextStyle(color: colors.primary),
              ),
              subtitle: const Text('Select a .fungi.md file'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : _pick,
            ),
          ),
        const SizedBox(height: 8),
        CheckboxListTile(
          key: const ValueKey('apply-start'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Start after applying'),
          subtitle: const Text(
            'Confirm the service is running before finishing.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
          value: _start,
          onChanged: _busy
              ? null
              : (value) => setState(() {
                  _start = value ?? false;
                  _dirty = true;
                }),
        ),
        if (_error != null || _partial != null)
          Semantics(
            key: _errorKey,
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final message in [_partial, _error].nonNulls)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(message, style: TextStyle(color: colors.error)),
                  ),
              ],
            ),
          ),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: Dialog(
            insetPadding: phone ? EdgeInsets.zero : const EdgeInsets.all(20),
            constraints: phone
                ? const BoxConstraints.expand()
                : BoxConstraints(maxWidth: 560, maxHeight: size.height * .88),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(phone ? 0 : 20),
            ),
            backgroundColor: colors.surface,
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, box) {
                  final compact =
                      box.maxHeight < 300 ||
                      MediaQuery.textScalerOf(context).scale(14) > 21;
                  final header = Row(
                    children: [
                      if (phone)
                        IconButton(
                          tooltip: 'Close',
                          onPressed: _busy ? null : _close,
                          icon: const Icon(Icons.arrow_back),
                        ),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Add service',
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                      ),
                      if (!phone)
                        IconButton(
                          tooltip: 'Close',
                          onPressed: _busy ? null : _close,
                          icon: const Icon(Icons.close),
                        ),
                    ],
                  );
                  final submit = FilledButton(
                    key: const ValueKey('apply-submit'),
                    style: FilledButton.styleFrom(
                      minimumSize: Size(0, phone ? 48 : 40),
                    ),
                    onPressed:
                        _busy ||
                            unavailable ||
                            (_recipe && (_loading || _reading))
                        ? null
                        : _submit,
                    child: Text(
                      _busy
                          ? 'Working…'
                          : _start
                          ? 'Apply & Start'
                          : _peer.isEmpty
                          ? 'Apply Here'
                          : 'Apply to Device',
                    ),
                  );
                  final footer = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(height: 22),
                      if (phone)
                        submit
                      else
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: _busy ? null : _close,
                              child: const Text('Cancel'),
                            ),
                            submit,
                          ],
                        ),
                    ],
                  );
                  final scroll = SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (compact) header,
                        body,
                        if (compact) footer,
                      ],
                    ),
                  );
                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                      phone ? 16 : 20,
                      phone ? 4 : 12,
                      phone ? 16 : 20,
                      phone ? 14 : 16,
                    ),
                    child: Align(
                      alignment: phone ? Alignment.topCenter : Alignment.center,
                      heightFactor: 1,
                      // Keep the same scrollable and editor when the keyboard
                      // moves the header and actions into the scrollable area.
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!compact) header,
                          Flexible(
                            key: const ValueKey('apply-scroll'),
                            child: scroll,
                          ),
                          if (!compact) footer,
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
