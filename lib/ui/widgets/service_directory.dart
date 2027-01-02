import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'directory_layout.dart';
import 'directory_overlays.dart';
import 'service_directory_model.dart';
import 'service_icon.dart';
import 'workspace_clipboard.dart';

class ServiceDirectory extends StatefulWidget {
  const ServiceDirectory({
    super.key,
    required this.devices,
    required this.services,
    required this.onApply,
    this.leading,
    this.compactStatus,
    this.initialDevice,
    this.initialFavorites = const {},
    this.onFavoriteChanged,
    this.actions = const [],
    this.inlineDetails = false,
    this.notices = const [],
    this.empty,
    this.devicePageBuilder,
    this.onAddDevice,
    this.onInspectDevice,
    this.onRefresh,
    this.onRetryDevice,
    this.localStatus,
    this.warning,
  });

  final List<DirectoryDevice> devices;
  final List<DirectoryService> services;
  final Future<DirectoryService?> Function(DirectoryDevice?) onApply;
  final DirectoryDevice? initialDevice;
  final Set<String> initialFavorites;
  final void Function(String id, bool active)? onFavoriteChanged;
  final Widget? localStatus, warning;
  final Widget? leading, compactStatus;
  final List<Widget> actions, notices;
  final bool inlineDetails;
  final Widget? empty;
  final Future<DirectoryDevice?> Function()? onAddDevice;
  final ValueChanged<DirectoryDevice>? onInspectDevice;
  final RefreshCallback? onRefresh;
  final ValueChanged<DirectoryDevice>? onRetryDevice;
  // Hosts with their own navigation can embed just the Services tab.
  final Widget Function(ValueChanged<DirectoryDevice>)? devicePageBuilder;

  @override
  State<ServiceDirectory> createState() => _ServiceDirectoryState();
}

class _ServiceDirectoryState extends State<ServiceDirectory>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  List<DirectoryDevice> get devices => widget.devices;
  List<DirectoryService> get services => widget.services;
  late final Set<String> starred = {...widget.initialFavorites};
  late DirectoryDevice? scope = widget.initialDevice;
  late final expanded = <DirectoryDevice>{?widget.initialDevice};
  DirectoryService? selected;
  final collapsedMatches = <DirectoryDevice>{};
  bool favorites = false, devicesPage = false, descending = false;
  bool favoritesExpanded = true;
  bool confirming = false;
  final quickBusy = <String>{};
  String filter = 'All';
  bool includeDeviceIds = false;
  bool searchOptionsOpen = false;
  final searchGroup = FocusNode();
  final search = TextEditingController();
  final searchFocus = FocusNode();
  final listScroll = ScrollController();
  final treeTarget = GlobalKey();
  String? treeSelection;

  // Only disambiguate labels when two devices share the same alias.
  late Set<String> duplicateNames = findDuplicateNames();

  Set<String> findDuplicateNames() {
    final seen = <String>{};
    return {
      for (final d in devices)
        if (!seen.add(d.name)) d.name,
    };
  }

  String deviceLabel(DirectoryDevice device) {
    if (device.isLocal || !duplicateNames.contains(device.name)) {
      return device.name;
    }
    final peer = device.peer;
    final suffix = peer.length > 8 ? peer.substring(peer.length - 8) : peer;
    return '${device.name} · $suffix';
  }

  bool get searching => search.text.trim().isNotEmpty;
  DirectoryDevice? get retryScope =>
      searching || favorites ? null : scope ?? devices.singleOrNull;

  @override
  void didUpdateWidget(ServiceDirectory oldWidget) {
    super.didUpdateWidget(oldWidget);
    duplicateNames = findDuplicateNames();
    if (widget.devicePageBuilder == null) devicesPage = false;
    // Always rebind to the latest snapshot, including its action callbacks.
    if (scope != null) scope = devices.where((d) => d == scope).firstOrNull;
    if (selected != null) {
      selected = services.where((s) => s.id == selected!.id).firstOrNull;
    }
    expanded.retainAll(devices);
    collapsedMatches.retainAll(devices);
  }

  @override
  void dispose() {
    listScroll.dispose();
    search.dispose();
    searchFocus.dispose();
    searchGroup.dispose();
    super.dispose();
  }

  void chooseDevice(
    DirectoryDevice? device, {
    bool starred = false,
    bool expand = true,
  }) {
    searchGroup.unfocus();
    if (listScroll.hasClients) listScroll.jumpTo(0);
    setState(() {
      devicesPage = false;
      scope = device;
      favorites = starred;
      selected = null;
      if (device != null) {
        if (expand) {
          expanded.add(device);
        } else {
          expanded.remove(device);
        }
      }
      search.clear();
      includeDeviceIds = false;
      collapsedMatches.clear();
      filter = 'All';
    });
  }

  Future<void> addDevice() async {
    if (widget.onAddDevice == null || widget.warning != null) return;
    searchFocus.unfocus();
    final device = await widget.onAddDevice!();
    if (mounted && device != null) chooseDevice(device);
  }

  Widget inspectButton(DirectoryDevice device) => IconButton(
    tooltip: 'Device details',
    icon: const Icon(Icons.info_outline, size: 20),
    onPressed: () {
      searchFocus.unfocus();
      widget.onInspectDevice!(device);
    },
  );

  Future<void> apply() async {
    final service = await widget.onApply(scope);
    if (!mounted || service == null) return;
    chooseDevice(service.device);
    setState(() => selected = service);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final padding = MediaQuery.paddingOf(context);
        return AbsorbPointer(
          absorbing: confirming,
          child: buildDirectory(context, padding.deflateSize(size)),
        );
      },
    );
  }

  Widget buildDirectory(BuildContext context, Size size) {
    final wide = DirectoryLayout.showsSidebar(size);
    final roomy = DirectoryLayout.showsDetailsPane(size);
    const mobileBarHeight = 68.0;
    final showDetail = selected != null && !devicesPage;
    final matches = searching
        ? searchDirectory(
            services,
            search.text,
            includeDeviceIds: includeDeviceIds,
          )
        : null;
    void focusSearch() {
      setState(() {
        devicesPage = false;
        selected = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    }

    final sidePanel = roomy && !widget.inlineDetails;
    final colors = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): focusSearch,
      },
      child: PopScope(
        canPop:
            sidePanel || !showDetail || !TickerMode.valuesOf(context).enabled,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && TickerMode.valuesOf(context).enabled) {
            setState(() => selected = null);
          }
        },
        child: Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                if (wide) ...[
                  SizedBox(
                    width: DirectoryLayout.sidebar,
                    child: tree(matches),
                  ),
                  const VerticalDivider(width: DirectoryLayout.divider),
                ],
                Expanded(
                  key: const ValueKey("workspace"),
                  child: Column(
                    children: [
                      viewHeader(wide, roomy),
                      if (!wide && widget.compactStatus != null && devicesPage)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 16),
                            child: widget.compactStatus,
                          ),
                        ),
                      Expanded(
                        child: Row(
                          children: [
                            if (devicesPage)
                              Expanded(
                                child: widget.devicePageBuilder!(chooseDevice),
                              )
                            else ...[
                              Expanded(
                                key: const ValueKey('service-list'),
                                child: directoryList(
                                  wide,
                                  matches,
                                  sidePanel: sidePanel,
                                ),
                              ),
                              if (sidePanel && showDetail) ...[
                                const VerticalDivider(
                                  width: DirectoryLayout.divider,
                                ),
                                SizedBox(
                                  width: DirectoryLayout.detail,
                                  child: detail(selected!),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.warning != null) widget.warning!,
              if (widget.devicePageBuilder != null)
                NavigationBar(
                  height: wide ? null : mobileBarHeight,
                  backgroundColor: colors.surface,
                  indicatorColor: colors.primaryContainer.withValues(
                    alpha: 0.55,
                  ),
                  selectedIndex: devicesPage ? 1 : 0,
                  onDestinationSelected: (index) => setState(() {
                    devicesPage = index == 1;
                    selected = null;
                  }),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.account_tree_outlined),
                      label: 'Services',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.devices_outlined),
                      label: 'Devices',
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget tree(DirectoryMatches? matches) {
    final groups = <DirectoryDevice, List<DirectoryService>>{};
    for (final service in matches?.keys ?? services) {
      (groups[service.device] ??= []).add(service);
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        ListTile(
          title: const Text('All services'),
          leading: const Icon(Icons.list),
          selected: scope == null && !favorites && !searching,
          onTap: () => chooseDevice(null),
        ),
        ListTile(
          title: const Text('Favorites'),
          leading: const Icon(Icons.star_outline),
          selected: favorites && !searching,
          onTap: () => chooseDevice(null, starred: true),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            widget.onAddDevice == null ? 20 : 4,
            4,
            widget.onAddDevice == null ? 4 : 0,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'Devices',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: secondaryTextColor,
                    ),
                  ),
                ),
              ),
              if (widget.onAddDevice != null)
                IconButton(
                  tooltip: 'Add device',
                  icon: const Icon(Icons.add, size: 20),
                  onPressed: addDevice,
                ),
            ],
          ),
        ),
        for (final d in devices) ...branch(d, groups[d] ?? [], matches),
      ],
    );
  }

  List<Widget> branch(
    DirectoryDevice d,
    List<DirectoryService> children,
    DirectoryMatches? matches,
  ) {
    if (searching && children.isEmpty) return [];
    final open = searching
        ? !collapsedMatches.contains(d)
        : expanded.contains(d);
    if (open) children.sort((a, b) => a.order.compareTo(b.order));
    void toggle() => setState(() {
      final group = searching ? collapsedMatches : expanded;
      if (!group.remove(d)) group.add(d);
    });
    final active = d == scope && !searching && !favorites && !devicesPage;
    return [
      Semantics(
        key: ValueKey('branch-${d.id}'),
        expanded: open,
        child: ListTile(
          contentPadding: const EdgeInsets.only(left: 4, right: 16),
          horizontalTitleGap: 4,
          leading: IconButton(
            tooltip: '${open ? 'Collapse' : 'Expand'} ${deviceLabel(d)}',
            icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
            onPressed: toggle,
          ),
          title: Text(deviceLabel(d)),
          subtitle: withIdMatch(
            deviceNote(d),
            d.peer,
            matches?[children.firstOrNull],
          ),
          trailing: Text(
            '${children.length}',
            style: TextStyle(color: secondaryTextColor),
          ),
          selected: active,
          // A disclosure arrow never navigates. Toggling the current branch
          // also preserves the service, filter, scroll position and focus.
          onTap: active ? toggle : () => chooseDevice(d, expand: !open),
        ),
      ),
      if (open)
        for (final s in children)
          Padding(
            padding: const EdgeInsets.only(left: 56),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
              ),
              child: ListTile(
                dense: true,
                contentPadding: const EdgeInsets.only(left: 16, right: 8),
                title: Text(s.name),
                selected: s == selected,
                onTap: () {
                  if (selected?.id == s.id) {
                    setState(() => selected = null);
                    return;
                  }
                  if (!searching && scope != d) chooseDevice(d);
                  searchFocus.unfocus();
                  setState(() {
                    selected = s;
                    treeSelection = s.id;
                    devicesPage = false;
                    filter = 'All';
                  });
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final target = treeTarget.currentContext;
                    if (mounted && selected?.id == s.id && target != null) {
                      Scrollable.ensureVisible(target);
                    }
                  });
                },
              ),
            ),
          ),
    ];
  }

  Widget? deviceNote(DirectoryDevice? device) {
    final note = device?.serviceNote;
    if (note != null) return Text(note);
    return device?.isLocal == true ? widget.localStatus : null;
  }

  Future<void> switchScope() async {
    searchFocus.unfocus();
    final choice =
        await showDirectoryPanel<
          ({DirectoryDevice? device, bool starred, bool add})
        >(
          context,
          Builder(
            builder: (sheet) {
              Widget option(
                String label,
                IconData icon, {
                DirectoryDevice? device,
                bool starred = false,
              }) {
                final active =
                    !searching && scope == device && favorites == starred;
                return ListTile(
                  leading: Icon(icon),
                  title: Text(label),
                  selected: active,
                  subtitle: deviceNote(device),
                  trailing: active ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(sheet, (
                    device: device,
                    starred: starred,
                    add: false,
                  )),
                );
              }

              return SafeArea(
                top: false,
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    option('All services', Icons.list_alt_outlined),
                    option('Favorites', Icons.star_outline, starred: true),
                    if (widget.onAddDevice != null)
                      ListTile(
                        leading: const Icon(Icons.add),
                        title: const Text('Add device'),
                        onTap: () => Navigator.pop(sheet, (
                          device: null,
                          starred: false,
                          add: true,
                        )),
                      ),
                    const Divider(),
                    for (final device in devices)
                      option(
                        deviceLabel(device),
                        device.isLocal
                            ? Icons.phone_android
                            : Icons.dns_outlined,
                        device: device,
                      ),
                  ],
                ),
              );
            },
          ),
          showDragHandle: true,
        );
    if (mounted && choice != null) {
      if (choice.add) {
        await addDevice();
      } else {
        final current = devices.where((d) => d == choice.device).firstOrNull;
        if (choice.device == null || current != null) {
          chooseDevice(current, starred: choice.starred);
        }
      }
    }
  }

  void updateQuery(String value) {
    if (listScroll.hasClients) listScroll.jumpTo(0);
    setState(() {
      selected = null;
      collapsedMatches.clear();
      if (value.trim().isEmpty) includeDeviceIds = false;
      filter = 'All';
    });
  }

  Widget searchOptions(double size) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      key: const ValueKey('search-options'),
      dimension: size,
      child: directoryMenu<bool>(
        context: context,
        tooltip: 'Search options',
        icon: Icon(
          Icons.more_horiz,
          size: 21,
          color: includeDeviceIds ? colors.primary : secondaryTextColor,
        ),
        // Keep the anchor mounted when the menu takes focus from an empty field.
        onOpened: () => setState(() => searchOptionsOpen = true),
        onCanceled: () => setState(() => searchOptionsOpen = false),
        onSelected: (enabled) {
          if (listScroll.hasClients) listScroll.jumpTo(0);
          setState(() {
            searchOptionsOpen = false;
            includeDeviceIds = enabled;
            selected = null;
            collapsedMatches.clear();
          });
          searchFocus.requestFocus();
        },
        itemBuilder: (_) => [
          DirectoryCheckboxItem(
            context: context,
            checked: includeDeviceIds,
            label: 'Include device IDs',
          ),
        ],
      ),
    );
  }

  Widget? withIdMatch(Widget? label, String peer, List<DeviceIdPart>? parts) {
    if (parts == null || parts.isEmpty) return label;
    final theme = Theme.of(context);
    final highlight = TextStyle(
      color: theme.colorScheme.onPrimary,
      backgroundColor: theme.colorScheme.primary,
      fontWeight: FontWeight.bold,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?label,
        Text.rich(
          TextSpan(
            text: 'ID ',
            children: [
              for (final part in parts)
                TextSpan(
                  text: part.text,
                  style: part.highlighted ? highlight : null,
                ),
            ],
          ),
          semanticsLabel:
              'Device ID $peer. Matched ${parts.where((p) => p.highlighted).map((p) => p.text).join(', ')}',
          textDirection: TextDirection.ltr,
          style: theme.textTheme.bodySmall?.copyWith(color: secondaryTextColor),
        ),
      ],
    );
  }

  // Keep secondary text readable on both the surface and the tinted search field.
  Color get secondaryTextColor {
    final colors = Theme.of(context).colorScheme;
    return Color.lerp(colors.onSurfaceVariant, colors.onSurface, .2)!;
  }

  double get toolbarTarget => switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => 48,
    _ => 40,
  };

  Widget searchField(bool wide, {bool compact = false}) {
    final colors = Theme.of(context).colorScheme;
    final fill = colors.onSurface.withValues(alpha: 0.055);
    final radius = BorderRadius.circular(wide ? 8 : 12);
    // Narrow desktop windows already use compact Material spacing.
    final insetFill = !wide && Theme.of(context).visualDensity.vertical >= 0;
    final buttonSize = wide ? toolbarTarget : (insetFill ? 48.0 : 44.0);
    final showOptions =
        searchGroup.hasFocus ||
        searching ||
        includeDeviceIds ||
        searchOptionsOpen;
    final narrow =
        !wide &&
        MediaQuery.sizeOf(context).width <
            380 * MediaQuery.textScalerOf(context).scale(16) / 16;
    final field = Focus(
      focusNode: searchGroup,
      canRequestFocus: false,
      onFocusChange: (_) {
        if (mounted) setState(() {});
      },
      child: TextField(
        controller: search,
        focusNode: searchFocus,
        // Desktop and web would otherwise select the entire query when
        // returning from the options menu, replacing it on the next key.
        selectAllOnFocus: false,
        onChanged: updateQuery,
        textInputAction: TextInputAction.search,
        style: wide
            ? Theme.of(context).textTheme.bodyMedium
            : Theme.of(context).textTheme.bodyLarge,
        decoration: InputDecoration(
          filled: !insetFill,
          fillColor: fill,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: radius,
          ),
          focusedBorder: wide
              ? OutlineInputBorder(
                  borderSide: BorderSide(color: colors.primary),
                  borderRadius: BorderRadius.circular(8),
                )
              : null,
          isDense: true,
          contentPadding: EdgeInsets.symmetric(vertical: wide ? 10 : 14),
          prefixIconConstraints: wide
              ? BoxConstraints.tightFor(width: 40, height: buttonSize)
              : narrow
              ? BoxConstraints.tightFor(width: 30, height: buttonSize)
              : null,
          suffixIconConstraints: const BoxConstraints(),
          prefixIcon: Icon(Icons.search, size: wide ? 19 : 21),
          hintStyle: wide ? TextStyle(color: secondaryTextColor) : null,
          hintText: compact || (narrow && showOptions)
              ? 'Search'
              : wide
              ? 'Search services or devices'
              : 'Search all devices',
          suffixIcon: !showOptions && search.text.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (search.text.isNotEmpty)
                      SizedBox.square(
                        dimension: buttonSize,
                        child: IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            search.clear();
                            updateQuery('');
                            searchFocus.requestFocus();
                          },
                        ),
                      ),
                    if (showOptions) searchOptions(buttonSize),
                  ],
                ),
        ),
      ),
    );
    if (!insetFill) return field;
    // Inset only the paint. The full text field still handles taps and selection.
    return Stack(
      children: [
        Positioned.fill(
          top: 2,
          bottom: 2,
          child: DecoratedBox(
            key: const ValueKey('search-fill'),
            decoration: BoxDecoration(color: fill, borderRadius: radius),
          ),
        ),
        field,
      ],
    );
  }

  void changeListOrder(String value) {
    setState(() {
      if (value == 'sort') {
        descending = !descending;
      } else {
        filter = value;
        selected = null;
      }
    });
    if (listScroll.hasClients) listScroll.jumpTo(0);
  }

  static const statuses = ['All', 'Running', 'Stopped', 'Unknown'];

  List<PopupMenuEntry<String>> statusOptions() => [
    for (final label in statuses)
      CheckedPopupMenuItem(
        value: label,
        checked: filter == label,
        child: Text(label),
      ),
  ];

  Widget desktopToolbar() {
    final colors = Theme.of(context).colorScheme;
    final filtering = filter != 'All';
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Reserve space for the longest state so changing filters never moves Sort.
        // When the details panel is open, drop redundant icons before
        // sacrificing labels. Keep room for typing, ID and Clear at all times.
        final factor = scale < 1 ? 1.0 : scale;
        final labelsOnly =
            constraints.maxWidth <
            2 * DirectoryLayout.filterWidth * factor + 218;
        final width =
            (labelsOnly
                ? DirectoryLayout.labelWidth
                : DirectoryLayout.filterWidth) *
            factor;
        final iconsOnly = constraints.maxWidth < 2 * width + 196;
        final size = iconsOnly
            ? Size.square(toolbarTarget)
            : Size(width, toolbarTarget + (scale > 1 ? 20 * (scale - 1) : 0));

        Widget action({
          required String tooltip,
          required IconData icon,
          required String label,
          required VoidCallback onPressed,
          bool active = false,
        }) {
          final foreground = active ? colors.primary : colors.onSurface;
          return Tooltip(
            message: tooltip,
            child: SizedBox.fromSize(
              size: size,
              child: OutlinedButton(
                onPressed: onPressed,
                style: OutlinedButton.styleFrom(
                  minimumSize: Size.zero,
                  visualDensity: VisualDensity.standard,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: EdgeInsets.symmetric(horizontal: labelsOnly ? 2 : 6),
                  foregroundColor: foreground,
                  backgroundColor: active
                      ? colors.primaryContainer.withValues(alpha: .35)
                      : null,
                  side: BorderSide(
                    color: active ? colors.primary : colors.outlineVariant,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (iconsOnly || !labelsOnly)
                      Icon(icon, size: 17, color: foreground),
                    if (!iconsOnly) ...[
                      if (!labelsOnly) const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }

        return Row(
          children: [
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: DirectoryLayout.searchLimit,
                ),
                child: searchField(
                  true,
                  compact: constraints.maxWidth < 510 * scale,
                ),
              ),
            ),
            const SizedBox(width: DirectoryLayout.filterGap),
            MenuAnchor(
              builder: (context, menu, child) => action(
                tooltip:
                    'Filter by status · ${filtering ? filter : 'All statuses'}',
                icon: iconsOnly && filtering
                    ? Icons.filter_alt
                    : Icons.filter_list,
                label: filter,
                active: filtering,
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              ),
              menuChildren: [
                for (final label in statuses)
                  MenuItemButton(
                    leadingIcon: SizedBox.square(
                      dimension: 18,
                      child: filter == label
                          ? const Icon(Icons.check, size: 18)
                          : null,
                    ),
                    onPressed: () => changeListOrder(label),
                    child: Semantics(
                      selected: filter == label,
                      child: Text(label),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: DirectoryLayout.sortGap),
            action(
              tooltip: descending
                  ? 'Sort names ascending'
                  : 'Sort names descending',
              icon: descending ? Icons.arrow_downward : Icons.arrow_upward,
              label: descending ? 'Z–A' : 'A–Z',
              onPressed: () => changeListOrder('sort'),
            ),
          ],
        );
      },
    );
  }

  Widget mobileFilters() => directoryMenu<String>(
    context: context,
    tooltip: 'Filter and sort',
    icon: Icon(
      Icons.filter_list,
      color: filter == 'All' ? null : Theme.of(context).colorScheme.primary,
    ),
    onSelected: changeListOrder,
    itemBuilder: (_) => [
      ...statusOptions(),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: 'sort',
        child: Text(descending ? 'Sort A–Z' : 'Sort Z–A'),
      ),
    ],
  );

  String get viewTitle {
    if (devicesPage) return 'Devices';
    if (searching) return 'Search results';
    if (favorites) return 'Favorites';
    return scope == null ? 'All services' : deviceLabel(scope!);
  }

  Widget viewHeader(bool wide, bool roomy) {
    final theme = Theme.of(context);
    final picker = !wide && !devicesPage;
    final device = searching || devicesPage ? null : scope;
    final label = Text(
      viewTitle,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: wide
          ? theme.textTheme.headlineSmall
          : theme.textTheme.titleLarge?.copyWith(
              fontSize: MediaQuery.sizeOf(context).width < 380 ? 18 : 21,
              fontWeight: FontWeight.w600,
            ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        wide ? 16 : 12,
        wide ? 10 : 4,
        wide ? 0 : 4,
        0,
      ),
      child: Row(
        children: [
          if (widget.leading != null) ...[
            widget.leading!,
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: picker
                  ? Semantics(
                      button: true,
                      hint: 'Choose device or favorites',
                      child: InkWell(
                        onTap: switchScope,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Row(
                            children: [
                              Flexible(child: label),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.keyboard_arrow_down,
                                color: theme.colorScheme.primary,
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : Row(
                      children: [
                        Flexible(child: label),
                        if (device != null &&
                            widget.onInspectDevice != null) ...[
                          const SizedBox(width: 4),
                          inspectButton(device),
                        ],
                      ],
                    ),
            ),
          ),
          if (wide && widget.compactStatus != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth:
                      !roomy || MediaQuery.textScalerOf(context).scale(14) > 18
                      ? 150
                      : 254,
                ),
                child: widget.compactStatus,
              ),
            ),
          ...widget.actions,
          if (widget.onAddDevice != null || widget.warning != null)
            directoryMenu<VoidCallback>(
              context: context,
              tooltip: 'Add device or service',
              icon: const Icon(Icons.add),
              enabled: widget.warning == null,
              onSelected: (action) {
                if (widget.warning == null) action();
              },
              itemBuilder: (_) => [
                directoryAction(
                  context,
                  Icons.devices_outlined,
                  'Add device',
                  addDevice,
                ),
                directoryAction(
                  context,
                  Icons.layers_outlined,
                  'Add service',
                  apply,
                ),
              ],
            )
          else
            IconButton(
              tooltip: 'Apply service',
              icon: const Icon(Icons.add),
              onPressed: apply,
            ),
        ],
      ),
    );
  }

  bool hasSnapshot(DirectoryDevice device) =>
      services.any((s) => s.device == device);

  static const _cachedDetails = 'These details may be out of date.';

  Widget deviceRetry(DirectoryDevice device, {bool detail = false}) {
    final retry = widget.onRetryDevice;
    return Row(
      children: [
        Expanded(
          child: Text(
            detail && device.servicesStale
                ? _cachedDetails
                : device.refreshIssue!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        TextButton(
          onPressed: retry == null ? null : () => retry(device),
          child: Text(device.isLocal ? 'Retry local' : 'Retry remote'),
        ),
      ],
    );
  }

  Widget mobileCaption(int count) {
    final theme = Theme.of(context);
    final device = searching ? null : scope;
    final status =
        widget.compactStatus ??
        (device?.isLocal == true ? widget.localStatus : null);
    final caption = [
      // A failed snapshot already has its own inline retry.
      if (device != null && (!device.online || !device.servicesStale))
        device.isLocal
            ? 'Local'
            : device.online
            ? 'Online'
            : device.offlineLabel,
      '$count ${count == 1 ? 'service' : 'services'}',
      if (filter != 'All') filter,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              caption,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (device != null &&
              widget.onInspectDevice != null &&
              !(device.isLocal && status != null))
            inspectButton(device),
          if (status != null)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .44,
              ),
              child: status,
            ),
        ],
      ),
    );
  }

  Widget directoryList(
    bool wide,
    DirectoryMatches? matches, {
    required bool sidePanel,
  }) {
    final items =
        services
            .where(
              (s) =>
                  (matches != null
                      ? matches.containsKey(s)
                      : (favorites
                            ? starred.contains(s.id)
                            : scope == null || s.device == scope)) &&
                  (filter == 'All' || s.status == filter),
            )
            .toList()
          ..sort(
            (a, b) => descending
                ? b.order.compareTo(a.order)
                : a.order.compareTo(b.order),
          );
    final colors = Theme.of(context).colorScheme;
    // Partition the sorted results once. Searches and scoped views stay flat.
    final showGroups = !searching && !favorites && scope == null;
    final pinned = <DirectoryService>[];
    final remaining = <DirectoryService>[];
    for (final item in items) {
      if (showGroups && starred.contains(item.id)) {
        pinned.add(item);
      } else {
        remaining.add(item);
      }
    }
    final current = retryScope;
    final unknown =
        current != null &&
        (!current.online || current.servicesStale) &&
        !hasSnapshot(current);
    final entries = <Widget>[
      ...widget.notices,
      if (current?.refreshIssue != null) deviceRetry(current!),
      if (unknown)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Text('No service list available.'),
        )
      else if (services.isEmpty &&
          widget.empty != null &&
          !searching &&
          !favorites &&
          current?.refreshIssue == null)
        widget.empty!
      else if (items.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
            searching ? 'No matching services' : 'No services in this view',
          ),
        ),
      if (services.isEmpty &&
          devices.length == 1 &&
          !searching &&
          !favorites &&
          widget.onAddDevice != null)
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: addDevice,
            icon: const Icon(Icons.add),
            label: const Text('Add device'),
          ),
        ),
      if (pinned.isNotEmpty) ...[
        groupHeader('Favorites', pinned.length, collapsible: true),
        if (favoritesExpanded)
          for (final s in pinned)
            serviceRow(s, wide: wide, sidePanel: sidePanel),
        if (remaining.isNotEmpty)
          groupHeader('Other services', remaining.length),
      ],
      for (final s in remaining)
        serviceRow(s, wide: wide, sidePanel: sidePanel, idMatch: matches?[s]),
    ];
    // A selection in the tree may be far outside the list's lazy viewport.
    // Lay out just that row independently so it can be revealed immediately.
    final target =
        wide && !sidePanel && selected != null && selected!.id == treeSelection
        ? entries.indexWhere(
            (entry) => entry.key == ValueKey('row-$treeSelection'),
          )
        : -1;
    final refresh = widget.onRefresh;
    final list = CustomScrollView(
      controller: listScroll,
      physics: refresh == null ? null : const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      key: const PageStorageKey('directory'),
      slivers: [
        if (wide) ...[
          if (!searching && scope?.online == false)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(scope!.offlineLabel),
              ),
            ),
          PinnedHeaderSliver(
            child: ColoredBox(
              key: toolbarKey,
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DirectoryLayout.gutter,
                      vertical: 12,
                    ),
                    child: desktopToolbar(),
                  ),
                  Divider(height: 1, color: colors.outlineVariant),
                ],
              ),
            ),
          ),
        ] else ...[
          PinnedHeaderSliver(
            child: ColoredBox(
              key: toolbarKey,
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Column(
                children: [
                  mobileCaption(items.length),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 10, 6),
                    child: Row(
                      children: [
                        Expanded(child: searchField(false)),
                        mobileFilters(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        SliverPadding(
          padding: wide
              ? const EdgeInsets.fromLTRB(16, 4, 16, 16)
              : const EdgeInsets.symmetric(horizontal: 18),
          sliver: target < 0
              ? SliverList.list(children: entries)
              : SliverMainAxisGroup(
                  slivers: [
                    SliverList.list(children: entries.sublist(0, target)),
                    SliverToBoxAdapter(
                      child: KeyedSubtree(
                        key: treeTarget,
                        child: entries[target],
                      ),
                    ),
                    SliverList.list(children: entries.sublist(target + 1)),
                  ],
                ),
        ),
      ],
    );
    return refresh == null
        ? list
        : RefreshIndicator.adaptive(onRefresh: refresh, child: list);
  }

  Widget groupHeader(String label, int count, {bool collapsible = false}) {
    final theme = Theme.of(context);
    final color = collapsible ? theme.colorScheme.primary : secondaryTextColor;
    final header = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          if (collapsible) ...[
            Icon(Icons.star_rounded, size: 18, color: color),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(color: color),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: theme.textTheme.labelMedium?.copyWith(
              color: secondaryTextColor,
            ),
          ),
          if (collapsible)
            Icon(
              favoritesExpanded ? Icons.expand_more : Icons.chevron_right,
              size: 18,
              color: color,
            ),
        ],
      ),
    );
    if (!collapsible) return Semantics(header: true, child: header);
    return Semantics(
      header: true,
      button: true,
      expanded: favoritesExpanded,
      child: InkWell(
        key: const ValueKey('pinned-services'),
        onTap: () => setState(() {
          favoritesExpanded = !favoritesExpanded;
          if (starred.contains(selected?.id)) selected = null;
        }),
        child: header,
      ),
    );
  }

  Widget serviceRow(
    DirectoryService s, {
    required bool wide,
    required bool sidePanel,
    List<DeviceIdPart>? idMatch,
  }) {
    final isSelected = selected == s;
    final expanded = isSelected && !sidePanel;
    final colors = Theme.of(context).colorScheme;
    return Builder(
      key: ValueKey('row-${s.id}'),
      // Keep ListTile's ink on its own hit area. The inline controls below
      // have separate targets and share the directory's plain background.
      builder: (rowContext) {
        final animate = !MediaQuery.disableAnimationsOf(rowContext);
        void reveal() {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && selected?.id == s.id) revealRow(rowContext);
          });
        }

        final content = Column(
          children: [
            Semantics(
              expanded: isSelected,
              child: ListTile(
                key: ValueKey(s.id),
                contentPadding: EdgeInsets.zero,
                minLeadingWidth: 10,
                horizontalTitleGap: 10,
                leading: statusLabel(s, compact: true),
                title: Text(
                  s.name,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: withIdMatch(
                  Text(
                    searching || favorites || scope == null
                        ? [
                            deviceLabel(s.device),
                            ?s.device.serviceNote,
                          ].join(' · ')
                        : s.kind,
                    style: !isSelected
                        ? TextStyle(color: secondaryTextColor)
                        : null,
                  ),
                  s.device.peer,
                  idMatch,
                ),
                trailing: quickAction(s),
                selected: isSelected,
                onTap: () {
                  searchFocus.unfocus();
                  setState(() {
                    treeSelection = null;
                    selected = isSelected ? null : s;
                  });
                  if (!animate && !isSelected && !sidePanel) reveal();
                },
              ),
            ),
            if (expanded) detail(s, compact: true),
            if (!wide || expanded)
              Divider(
                height: 1,
                color: colors.outlineVariant.withValues(alpha: .6),
              ),
          ],
        );
        return Material(
          type: MaterialType.transparency,
          child: animate
              ? AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  alignment: Alignment.topCenter,
                  onEnd: expanded ? reveal : null,
                  child: content,
                )
              : content,
        );
      },
    );
  }

  // Only move the list if a newly opened row is cut off. Keep its title
  // below the pinned search field even on short landscape screens.
  void revealRow(BuildContext rowContext) {
    if (!rowContext.mounted || !listScroll.hasClients) return;
    final row = rowContext.findRenderObject() as RenderBox;
    final viewport =
        listScroll.position.context.notificationContext?.findRenderObject()
            as RenderBox?;
    if (viewport == null || !row.hasSize) return;
    final top = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final delta = (top + row.size.height - viewport.size.height).clamp(
      0.0,
      double.infinity,
    );
    final maxMove = top - (toolbarKey.currentContext?.size?.height ?? 0);
    final move = delta < maxMove ? delta : maxMove;
    if (move.abs() < 1) return;
    final position = listScroll.position;
    final target = (position.pixels + move).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      listScroll.jumpTo(target);
    } else {
      listScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    }
  }

  final toolbarKey = GlobalKey();

  Widget statusLabel(DirectoryService s, {bool compact = false}) {
    final colors = Theme.of(context).colorScheme;
    final color = s.status == 'Running'
        ? (colors.brightness == Brightness.light
              ? const Color(0xff246c49)
              : const Color(0xff8ed4ab))
        : secondaryTextColor;
    final dot = Icon(
      switch (s.status) {
        'Running' => Icons.circle,
        'Stopped' => Icons.circle_outlined,
        _ => Icons.remove,
      },
      size: s.status == 'Unknown' ? 13 : 10,
      color: color,
    );
    if (compact) {
      return Tooltip(
        message: s.device.online
            ? s.label
            : '${s.device.offlineLabel} · Unknown',
        child: Center(widthFactor: 1, child: dot),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot,
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            s.device.online ? s.label : s.device.offlineLabel,
            style: Theme.of(
              context,
            ).textTheme.labelLarge?.copyWith(color: color),
          ),
        ),
      ],
    );
  }

  Widget quickAction(DirectoryService s) {
    final action = s.quickAction;
    final busy = s.busy || quickBusy.contains(s.id);
    final colors = Theme.of(context).colorScheme;
    final enabled = !busy && action != null;
    final message = busy
        ? (s.busy ? s.label : 'Working')
        : action?.label ??
              (s.device.online
                  ? 'No action available'
                  : s.device.connectionNote ?? 'Device offline');
    final tooltip = '$message · ${s.name} · ${deviceLabel(s.device)}';
    final button = IconButton(
      key: ValueKey('quick-${s.id}'),
      tooltip: tooltip,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(40),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.padded,
        shape: const CircleBorder(),
        foregroundColor: colors.primary,
        backgroundColor: colors.primaryContainer.withValues(alpha: .32),
        disabledBackgroundColor: colors.surfaceContainerHighest,
      ),
      icon: busy
          ? const Icon(Icons.hourglass_top, size: 19)
          : Icon(
              action?.icon ??
                  (s.device.online ? Icons.block : Icons.cloud_off_outlined),
              size: 19,
            ),
      onPressed: enabled ? () => runQuickAction(s, action) : null,
    );
    // A second tap on the pending shortcut must not select the underlying row.
    if (!enabled) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () {},
        child: button,
      );
    }
    return Semantics(
      value: action == ServiceQuickAction.copy
          ? s.addresses.single.value
          : null,
      child: button,
    );
  }

  Future<void> runQuickAction(
    DirectoryService s,
    ServiceQuickAction action, {
    DirectoryAddress? address,
  }) async {
    if (quickBusy.contains(s.id) || s.busy || s.status == 'Unknown') return;
    searchFocus.unfocus();
    final intent = WorkspaceClipboard.begin();
    final selection = selected?.id;
    final device = scope;
    final query = (search.text, includeDeviceIds);
    setState(() => quickBusy.add(s.id));
    try {
      switch (action) {
        case ServiceQuickAction.open:
          await s.onOpen!();
        case ServiceQuickAction.start:
          await s.onStart!();
        case ServiceQuickAction.addresses:
          setState(() => selected = s);
        case ServiceQuickAction.copy:
        case ServiceQuickAction.connect:
          final connecting = action == ServiceQuickAction.connect;
          if (connecting) {
            await s.onConnect!();
          } else if (s.onConfirmAddress != null) {
            if (!await s.onConfirmAddress!()) return;
          }
          if (!mounted || !intent.current) return;
          if (connecting || s.onConfirmAddress != null) {
            // Read the endpoint published by this Attach, never the row that
            // initiated the request. Later intents win even when they fail.
            await WidgetsBinding.instance.endOfFrame;
          }
          if (!mounted ||
              !intent.current ||
              selection != selected?.id ||
              device != scope ||
              query != (search.text, includeDeviceIds)) {
            return;
          }
          final latest = services.where((item) => item.id == s.id).firstOrNull;
          if (latest == null ||
              latest.busy ||
              latest.status == 'Unknown' ||
              latest.device.peer != s.device.peer) {
            return;
          }
          if (address != null) {
            final matches = latest.addresses.where(
              (item) => item.label == address.label,
            );
            if (matches.length == 1) {
              await copyAddress(matches.single.value, intent);
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Address changed. Choose an endpoint again.'),
                ),
              );
            }
          } else if (latest.quickAction == ServiceQuickAction.copy ||
              (!connecting && latest.addresses.length == 1)) {
            await copyAddress(
              latest.addresses.single.value,
              intent,
              connected: connecting,
            );
          } else if (latest.quickAction == ServiceQuickAction.addresses) {
            setState(() => selected = latest);
          }
      }
    } finally {
      if (mounted) setState(() => quickBusy.remove(s.id));
    }
  }

  Widget favoriteButton(DirectoryService service) {
    final active = starred.contains(service.id);
    return IconButton(
      tooltip: active ? 'Remove from favorites' : 'Add to favorites',
      icon: Icon(active ? Icons.star : Icons.star_border),
      onPressed: () {
        setState(() {
          if (!starred.remove(service.id)) {
            starred.add(service.id);
            favoritesExpanded = true;
          } else if (favorites && !searching) {
            selected = null;
          }
        });
        widget.onFavoriteChanged?.call(
          service.id,
          starred.contains(service.id),
        );
      },
    );
  }

  Future<void> copyAddress(
    String value,
    WorkspaceClipboard intent, {
    bool connected = false,
  }) => intent.write(
    context,
    value,
    connected ? 'Connected · Copied $value' : 'Copied $value',
  );

  Future<void> manage(
    DirectoryService service,
    _ManagementAction action,
  ) async {
    if (confirming ||
        quickBusy.contains(service.id) ||
        service.busy ||
        !action.availableFor(service)) {
      return;
    }
    // Shield the directory until the confirmation's reverse animation ends.
    setState(() => confirming = true);
    final confirmed = await showDirectoryConfirmation(
      context,
      title: '${action.label} ${service.name}?',
      action: action.label,
      note: action.note,
      destructive: action != _ManagementAction.disconnect,
      identity: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Device: ${deviceLabel(service.device)}'),
          if (service.device.peer.isNotEmpty)
            SelectableText(
              service.device.peer,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => confirming = false);
    if (!confirmed || selected?.id != service.id) return;
    final latest = services.where((item) => item.id == service.id).firstOrNull;
    if (latest == null ||
        latest.busy ||
        !action.availableFor(latest) ||
        latest.device.peer != service.device.peer ||
        latest.running != service.running ||
        quickBusy.contains(service.id)) {
      return;
    }
    final callback = switch (action) {
      _ManagementAction.remove => latest.onRemove,
      _ManagementAction.stop => latest.onStop,
      _ManagementAction.disconnect => latest.onDisconnect,
    };
    if (callback == null) return;
    setState(() => quickBusy.add(service.id));
    try {
      await callback();
    } finally {
      if (mounted) setState(() => quickBusy.remove(service.id));
    }
  }

  Widget detail(DirectoryService s, {bool compact = false}) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final secondary = text.bodyMedium?.copyWith(color: secondaryTextColor);
    final offline = !s.device.online;
    final busy = s.busy || quickBusy.contains(s.id);
    final disabled = offline || busy || s.status == 'Unknown';
    final state = s.state.trim();
    final metadata = [
      s.kind,
      if (s.port != null) 'Port ${s.port}',
      if (s.runtime?.isNotEmpty == true) s.runtime!,
    ];
    final management = [
      if (s.onDisconnect != null) _ManagementAction.disconnect,
      if (s.onStop != null) _ManagementAction.stop,
      if (s.onRemove != null) _ManagementAction.remove,
    ];

    // Keep the button visible but disabled during pending operations. All
    // copies, including the secondary Web action, use the same intent guard.
    final single = s.addresses.singleOrNull;
    final canCopy =
        single != null || (s.addresses.isEmpty && s.onConfirmAddress != null);
    final primary = switch (s) {
      _ when s.starting || (!s.running && s.onStart != null) =>
        ServiceQuickAction.start,
      _ when s.running && s.onOpen != null => ServiceQuickAction.open,
      _ when s.running && !canCopy && s.onConnect != null =>
        ServiceQuickAction.connect,
      _ when canCopy => ServiceQuickAction.copy,
      _ => null,
    };

    Widget action(ServiceQuickAction type, {bool secondary = false}) {
      final label = Text(switch (type) {
        ServiceQuickAction.open => 'Open',
        ServiceQuickAction.connect => 'Connect & Copy',
        ServiceQuickAction.start => s.starting ? 'Starting' : 'Start',
        ServiceQuickAction.copy => 'Copy address',
        ServiceQuickAction.addresses => type.label,
      });
      final icon = Icon(type.icon, size: 17);
      final onPressed = disabled
          ? null
          : () => runQuickAction(
              s,
              type,
              address: type == ServiceQuickAction.copy ? single : null,
            );
      const style = ButtonStyle(
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.padded,
        minimumSize: WidgetStatePropertyAll(Size(64, 38)),
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
      );
      return Tooltip(
        message: type.label,
        child: secondary
            ? OutlinedButton.icon(
                style: style,
                onPressed: onPressed,
                icon: icon,
                label: label,
              )
            : FilledButton.icon(
                style: style,
                onPressed: onPressed,
                icon: s.starting
                    ? const Icon(Icons.hourglass_top, size: 17)
                    : icon,
                label: label,
              ),
      );
    }

    Widget address(DirectoryAddress endpoint) {
      return Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (endpoint.label.isNotEmpty)
                  Text(endpoint.label, style: secondary),
                const SizedBox(height: 3),
                Semantics(
                  value: endpoint.value,
                  // Only verified copies may enter the clipboard for a
                  // remote listener. Native text selection bypasses Attach.
                  child: s.device.isLocal
                      ? SelectableText(endpoint.value, style: text.bodyLarge)
                      : Text(endpoint.value, style: text.bodyLarge),
                ),
              ],
            ),
          ),
          if (single == null)
            IconButton(
              tooltip: 'Copy address · ${endpoint.label}',
              icon: const Icon(Icons.content_copy_rounded, size: 18),
              onPressed: disabled
                  ? null
                  : () => runQuickAction(
                      s,
                      ServiceQuickAction.copy,
                      address: endpoint,
                    ),
            ),
        ],
      );
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: statusLabel(s)),
            favoriteButton(s),
            IconButton(
              tooltip: compact ? 'Collapse details' : 'Back to services',
              icon: Icon(compact ? Icons.expand_less : Icons.close),
              onPressed: () => setState(() => selected = null),
            ),
          ],
        ),
        if (!compact) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              if (s.iconUrl?.isNotEmpty == true) ...[
                ServiceIcon(
                  iconUrl: s.iconUrl,
                  fallbackLabel: s.name,
                  size: 32,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(s.name, style: text.titleLarge),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        if (s.displayName?.isNotEmpty == true && s.displayName != s.name)
          Text(s.displayName!, style: text.bodyMedium),
        if (s.reference != s.name)
          SelectableText(s.reference, style: secondary),
        const SizedBox(height: 12),
        // The inline list tile normally already names the device.
        if (!compact || (!searching && !favorites && scope != null)) ...[
          Row(
            children: [
              Icon(
                s.device.isLocal ? Icons.devices_outlined : Icons.dns_outlined,
                size: 17,
                color: secondaryTextColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(deviceLabel(s.device), style: text.bodyMedium),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        Row(
          children: [
            Icon(Icons.lan_outlined, size: 17, color: secondaryTextColor),
            const SizedBox(width: 8),
            Expanded(child: Text(metadata.join(' · '), style: text.bodyMedium)),
          ],
        ),
        if (retryScope != s.device && s.device.refreshIssue != null)
          deviceRetry(s.device, detail: true),
        if (offline || (s.device.servicesStale && retryScope == s.device)) ...[
          const SizedBox(height: 12),
          Text(_cachedDetails, style: secondary),
        ] else if (!s.device.servicesStale) ...[
          if (!s.running &&
              state.isNotEmpty &&
              state.toLowerCase() != s.label.toLowerCase()) ...[
            const SizedBox(height: 8),
            SelectableText(state),
          ],
          if (s.hint != null) ...[
            const SizedBox(height: 10),
            Text(s.hint!, style: secondary),
          ],
          for (final endpoint in s.addresses) ...[
            const SizedBox(height: 14),
            address(endpoint),
          ],
        ],
        if (primary != null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              action(primary),
              if (primary != ServiceQuickAction.copy && canCopy)
                action(ServiceQuickAction.copy, secondary: true),
            ],
          ),
        ],
        if (management.isNotEmpty) ...[
          SizedBox(height: compact ? 12 : 16),
          Wrap(
            spacing: 4,
            children: [
              for (final item in management)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: item == _ManagementAction.remove
                        ? colors.error
                        : secondaryTextColor,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(48, 40),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    visualDensity: VisualDensity.standard,
                  ),
                  onPressed: busy || !item.availableFor(s)
                      ? null
                      : () => manage(s, item),
                  child: Text(item.label),
                ),
            ],
          ),
        ],
      ],
    );
    final key = ValueKey('details-${s.id}');
    if (!compact) {
      return ListView(
        key: key,
        padding: const EdgeInsets.all(16),
        children: [content],
      );
    }
    return Padding(
      key: key,
      padding: const EdgeInsets.only(left: 32, right: 4, bottom: 16),
      child: content,
    );
  }
}

enum _ManagementAction {
  disconnect('Disconnect', 'Close the local connection to this service.'),
  stop('Stop', 'This service will stop for everyone using it.'),
  remove(
    'Remove',
    'This removes the service from the device. This cannot be undone here.',
  );

  const _ManagementAction(this.label, this.note);
  final String label, note;

  // Disconnect closes the local listener even if the peer is unreachable.
  bool availableFor(DirectoryService service) => this == disconnect
      ? service.onDisconnect != null
      : service.device.online && !service.device.servicesStale;
}

extension on ServiceQuickAction {
  IconData get icon => switch (this) {
    ServiceQuickAction.open => Icons.open_in_new_rounded,
    ServiceQuickAction.connect => Icons.link_rounded,
    ServiceQuickAction.copy => Icons.content_copy_rounded,
    ServiceQuickAction.start => Icons.play_arrow_rounded,
    ServiceQuickAction.addresses => Icons.list_alt_rounded,
  };
}
