part of '../main_preview.dart';

enum _Mode { window, phone, full }

class PreviewLab extends StatelessWidget {
  const PreviewLab({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Fungi Preview',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff8b5a2b)),
      scaffoldBackgroundColor: const Color(0xffeae9e6),
      iconTheme: const IconThemeData(size: 20),
    ),
    home: const _Workbench(),
  );
}

class _Workbench extends StatefulWidget {
  const _Workbench();
  @override
  State<_Workbench> createState() => _WorkbenchState();
}

class _WorkbenchState extends State<_Workbench> {
  static const phones = [
    Size(320, 568),
    Size(360, 800),
    Size(390, 844),
    Size(430, 932),
  ];
  _Mode? mode;
  _Mode previous = _Mode.window;
  Size? window;
  Size phone = phones[2];
  bool landscape = false;
  bool unified = true;
  bool inlineDetails = false;
  Scenario scenario = Scenario.network;
  ThemeMode themeMode = ThemeMode.system;
  int generation = 0;
  final session = PreviewSession();
  _PlatformFrame platform = _PlatformFrame.mac;
  StatusLayout layout = StatusLayout.compact;
  bool hidden = false, closed = false, maximized = false;

  bool get dark =>
      themeMode == ThemeMode.dark ||
      themeMode == ThemeMode.system &&
          MediaQuery.platformBrightnessOf(context) == Brightness.dark;

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  Widget platforms() => PopupMenuButton<_PlatformFrame>(
    tooltip: 'Desktop platform',
    position: PopupMenuPosition.under,
    initialValue: platform,
    onSelected: (item) {
      platform = item;
      switchTo(_Mode.window);
    },
    itemBuilder: (_) => [
      for (final item in _PlatformFrame.values)
        CheckedPopupMenuItem(
          value: item,
          checked: platform == item && mode == _Mode.window,
          child: Text(item.label),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            mode == _Mode.phone ? 'Mobile' : platform.label,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const Icon(Icons.expand_more, size: 16),
        ],
      ),
    ),
  );

  Widget statusControls(double width) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (width >= 1190) ...[
          const Text(
            'Local status',
            style: TextStyle(color: Color(0xff665f59), fontSize: 13),
          ),
          const SizedBox(width: 12),
        ],
        DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xfff1efeb),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in StatusLayout.values)
                  Tooltip(
                    message: '${option.letter} · ${option.label}',
                    child: Semantics(
                      selected: layout == option,
                      button: true,
                      child: Material(
                        color: layout == option
                            ? const Color(0xff784a22)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                        child: InkWell(
                          key: ValueKey('design-${option.letter}'),
                          borderRadius: BorderRadius.circular(7),
                          onTap: () => setState(() {
                            layout = option;
                            hidden = false;
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 8,
                              horizontal: 12,
                            ),
                            child: Text(
                              width < 510
                                  ? option.letter
                                  : '${option.letter}  ${option.label}',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                                color: layout == option
                                    ? Colors.white
                                    : const Color(0xff655f58),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        ListenableBuilder(
          listenable: session,
          builder: (context, _) => PopupMenuButton<LocalState>(
            tooltip: 'Simulate local daemon',
            position: PopupMenuPosition.under,
            onSelected: session.set,
            itemBuilder: (_) => [
              for (final state in LocalState.values)
                CheckedPopupMenuItem(
                  value: state,
                  checked: session.state == state,
                  child: Text(
                    state == LocalState.external
                        ? 'External daemon'
                        : state.label,
                  ),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.circle,
                    size: 9,
                    color: session.offline
                        ? const Color(0xffb23936)
                        : const Color(0xff287452),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    session.state.label,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const Icon(Icons.expand_more, size: 16),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void switchTo(_Mode next) {
    setState(() {
      if (next == _Mode.full && mode != _Mode.full) previous = mode!;
      mode = next;
      hidden = false;
      session.setPlatform(next == _Mode.phone ? 'Mobile' : platform.label);
    });
  }

  Widget modeSwitch(bool compact) {
    return SegmentedButton<_Mode>(
      key: ValueKey(compact),
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        side: const BorderSide(color: Color(0xffd8d5ce)),
        selectedBackgroundColor: const Color(0xfff2e7d9),
        selectedForegroundColor: const Color(0xff774316),
      ),
      segments: [
        for (final (value, label, icon) in const [
          (_Mode.window, 'Window', Icons.desktop_windows_outlined),
          (_Mode.phone, 'Phone', Icons.phone_iphone),
          (_Mode.full, 'Full screen', Icons.fullscreen),
        ])
          ButtonSegment(
            value: value,
            icon: Icon(icon, size: 18),
            label: compact ? null : Text(label),
            tooltip: label,
          ),
      ],
      selected: {mode!},
      onSelectionChanged: (selection) => switchTo(selection.single),
    );
  }

  Widget navigation(double width) => PopupMenuButton<bool>(
    tooltip: 'Compare navigation',
    position: PopupMenuPosition.under,
    initialValue: unified,
    onSelected: (value) => setState(() => unified = value),
    itemBuilder: (_) => [
      CheckedPopupMenuItem(
        value: true,
        checked: unified,
        child: const Text('Unified'),
      ),
      CheckedPopupMenuItem(
        value: false,
        checked: !unified,
        child: const Text('Bottom tabs'),
      ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (width >= 540)
            Text(
              unified ? 'Unified' : 'Bottom tabs',
              style: Theme.of(context).textTheme.labelLarge,
            )
          else
            Icon(
              unified
                  ? Icons.view_sidebar_outlined
                  : Icons.view_agenda_outlined,
              size: 19,
            ),
          const Icon(Icons.expand_more, size: 16),
        ],
      ),
    ),
  );
  Widget scenarios(bool small) => DropdownButtonHideUnderline(
    child: DropdownButton<Scenario>(
      value: scenario,
      isExpanded: small,
      icon: const Icon(Icons.expand_more, size: 18),
      style: Theme.of(context).textTheme.labelLarge,
      items: [
        for (final item in Scenario.values)
          DropdownMenuItem(
            value: item,
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) => setState(() {
        scenario = value!;
        generation++;
      }),
    ),
  );
  Widget controls(double width) {
    final small = width < 680;
    final themeButton = IconButton(
      tooltip: dark ? 'Use light theme' : 'Use dark theme',
      icon: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
      onPressed: () =>
          setState(() => themeMode = dark ? ThemeMode.light : ThemeMode.dark),
    );
    final reset = IconButton(
      tooltip: 'Reset scenario',
      icon: const Icon(Icons.restart_alt),
      onPressed: () => setState(() {
        generation++;
        session.set(LocalState.online);
        hidden = false;
      }),
    );
    return Material(
      color: Colors.white,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: small ? 6 : 18, vertical: 4),
        child: Column(
          children: [
            Row(
              children: [
                if (width >= 1100) ...[
                  const Text(
                    'Preview',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  flex: width >= 1260 ? 5 : 4,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        modeSwitch(
                          width < 610 || (width >= 840 && width < 1260),
                        ),
                        if (width >= 510) ...[
                          const SizedBox(width: 8),
                          platforms(),
                        ],
                      ],
                    ),
                  ),
                ),
                if (width >= 840) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 6,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: statusControls(width),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                themeButton,
                reset,
              ],
            ),
            if (width < 840)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (width < 510) platforms(),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: statusControls(width),
                    ),
                  ),
                ],
              ),
            if (small)
              Row(
                children: [
                  navigation(width),
                  const SizedBox(width: 5),
                  Expanded(child: scenarios(true)),
                  const SizedBox(width: 4),
                  sizeControls(),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget sizeControls() {
    if (mode == _Mode.phone) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonHideUnderline(
            child: DropdownButton<Size>(
              value: phone,
              icon: const Icon(Icons.expand_more, size: 18),
              style: Theme.of(context).textTheme.labelLarge,
              items: [
                for (final preset in phones)
                  DropdownMenuItem(
                    value: preset,
                    child: Text(
                      dimensions(landscape ? preset.flipped : preset),
                    ),
                  ),
              ],
              onChanged: (size) => setState(() => phone = size!),
            ),
          ),
          IconButton(
            tooltip: 'Rotate phone',
            icon: const Icon(Icons.screen_rotation_outlined),
            onPressed: () => setState(() => landscape = !landscape),
          ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          maximized ? "Maximized" : dimensions(window!),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        IconButton(
          tooltip: 'Fit window',
          icon: const Icon(Icons.fit_screen_outlined),
          onPressed: () => setState(() {
            window = null;
            maximized = false;
            hidden = false;
          }),
        ),
      ],
    );
  }

  String dimensions(Size size) =>
      '${size.width.round()} × ${size.height.round()}';

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    mode ??= screen.width < 600 ? _Mode.full : _Mode.window;
    window ??= Size(
      (screen.width - 132).clamp(320, 1180).toDouble(),
      (screen.height - 202).clamp(320, 820).toDouble(),
    );
    final full = mode == _Mode.full;
    final width = screen.width;
    return CallbackShortcuts(
      bindings: {
        if (full)
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              switchTo(previous),
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          top: !full,
          bottom: !full,
          left: !full,
          right: !full,
          child: Column(
            children: [
              if (!full) controls(screen.width),
              Expanded(
                key: const ValueKey('stage'),
                child: ClipRect(child: stage(full)),
              ),
              if (!full && screen.width >= 680)
                SizedBox(
                  height: 48,
                  child: Material(
                    color: Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 4,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  navigation(width),
                                  const SizedBox(width: 16),
                                  scenarios(false),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (width >= 1000) ...[
                            const Text(
                              'Simulated controls & data',
                              style: TextStyle(
                                fontSize: 13,
                                color: Color(0xff6a635e),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            flex: 6,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (mode == _Mode.window &&
                                      DirectoryLayout.showsDetailsPane(
                                        window!,
                                      )) ...[
                                    DropdownButtonHideUnderline(
                                      child: DropdownButton<bool>(
                                        value: inlineDetails,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.labelLarge,
                                        items: const [
                                          DropdownMenuItem(
                                            value: false,
                                            child: Text('Side panel'),
                                          ),
                                          DropdownMenuItem(
                                            value: true,
                                            child: Text('Inline'),
                                          ),
                                        ],
                                        onChanged: (value) => setState(
                                          () => inlineDetails = value!,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 24),
                                  ],
                                  sizeControls(),
                                  if (mode == _Mode.window &&
                                      screen.width >= 1180 &&
                                      !maximized)
                                    const Text(
                                      'Drag the edges to resize',
                                      style: TextStyle(
                                        color: Color(0xff695f57),
                                        fontSize: 13,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget stage(bool full) => LayoutBuilder(
    builder: (context, constraints) {
      final space = constraints.biggest;
      final chrome = mode == _Mode.window ? platform.height : 0.0;
      final size = switch (mode!) {
        _Mode.full => space,
        _Mode.phone => landscape ? phone.flipped : phone,
        _Mode.window =>
          maximized
              ? Size(
                  math.max(320, space.width),
                  math.max(320, space.height - chrome),
                )
              : window!,
      };
      final outer = Size(size.width, size.height + chrome);
      final scale = full
          ? 1.0
          : math.min(
              1.0,
              math.min(
                math.max(
                      1.0,
                      space.width -
                          (maximized && mode == _Mode.window ? 0 : 48),
                    ) /
                    size.width,
                math.max(
                      1.0,
                      space.height -
                          (maximized && mode == _Mode.window ? 0 : 54),
                    ) /
                    outer.height,
              ),
            );
      final frame = Rect.fromCenter(
        center: space.center(Offset.zero),
        width: size.width * scale,
        height: outer.height * scale,
      );
      final radius = BorderRadius.circular(
        full
            ? 0
            : mode == _Mode.phone
            ? 22
            : maximized
            ? 0
            : platform == _PlatformFrame.windows
            ? 8
            : 12,
      );
      final media = MediaQuery.of(context);
      final keyboard = (media.viewInsets.bottom - frame.top) / scale;
      final viewport = full
          ? media
          : media.copyWith(
              size: size,
              padding: EdgeInsets.zero,
              viewPadding: EdgeInsets.zero,
              viewInsets: EdgeInsets.only(
                bottom: keyboard.clamp(0.0, size.height - 200),
              ),
            );
      return Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(painter: full ? null : _Wallpaper(dark)),
            ),
          ),
          Positioned.fromRect(
            rect: frame,
            child: Offstage(
              offstage: hidden,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  boxShadow: full
                      ? null
                      : const [
                          BoxShadow(
                            color: Color(0x540d1723),
                            blurRadius: 44,
                            offset: Offset(0, 16),
                          ),
                          BoxShadow(
                            color: Color(0x35000000),
                            blurRadius: 6,
                            offset: Offset(0, 3),
                          ),
                          BoxShadow(
                            color: Color(0x80ffffff),
                            spreadRadius: 0.7,
                          ),
                        ],
                ),
                child: ClipRRect(
                  borderRadius: radius,
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox.fromSize(
                      size: outer,
                      child: Column(
                        children: [
                          SizedBox(
                            height: chrome,
                            child: chrome == 0
                                ? null
                                : _Chrome(
                                    platform: platform,
                                    dark: dark,
                                    maximized: maximized,
                                    onHide: (close) => setState(() {
                                      hidden = true;
                                      closed = close;
                                    }),
                                    onZoom: () =>
                                        setState(() => maximized = !maximized),
                                  ),
                          ),
                          Expanded(
                            child: MediaQuery(
                              data: viewport,
                              child: FungiPreview(
                                key: ValueKey(generation),
                                scenario: scenario,
                                desktopFrame: mode == _Mode.window,
                                session: session,
                                layout: layout,
                                unified: unified,
                                inlineDetails: inlineDetails,
                                themeMode: themeMode,
                                exitFullScreen: full
                                    ? () => switchTo(previous)
                                    : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (hidden)
            Center(
              child: FilledButton.icon(
                onPressed: () => setState(() => hidden = false),
                icon: const Icon(Icons.desktop_windows_outlined),
                label: Text(closed ? 'Reopen preview' : 'Restore preview'),
              ),
            ),
          if (mode == _Mode.window && !hidden && !maximized)
            ...handles(frame, scale),
        ],
      );
    },
  );

  List<Widget> handles(Rect frame, double scale) {
    Widget grip(
      Rect area,
      MouseCursor cursor, {
      bool horizontal = false,
      bool vertical = false,
      required Widget child,
    }) {
      return Positioned.fromRect(
        rect: area,
        child: MouseRegion(
          cursor: cursor,
          child: GestureDetector(
            key: ValueKey('resize-$horizontal-$vertical'),
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (event) {
              // The frame stays centered, so each edge moves half the size delta.
              final delta = event.delta * (2 / scale);
              setState(
                () => window = Size(
                  (window!.width + (horizontal ? delta.dx : 0))
                      .clamp(320, 2560)
                      .roundToDouble(),
                  (window!.height + (vertical ? delta.dy : 0))
                      .clamp(320, 1600)
                      .roundToDouble(),
                ),
              );
            },
            child: Center(child: child),
          ),
        ),
      );
    }

    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: const Color(0x99ffffff),
        borderRadius: BorderRadius.circular(4),
      ),
    );
    return [
      grip(
        Rect.fromLTWH(
          frame.right,
          frame.top,
          20,
          math.max(1.0, frame.height - 12),
        ),
        SystemMouseCursors.resizeLeftRight,
        horizontal: true,
        child: bar(4, 40),
      ),
      grip(
        Rect.fromLTWH(
          frame.left,
          frame.bottom,
          math.max(1.0, frame.width - 12),
          22,
        ),
        SystemMouseCursors.resizeUpDown,
        vertical: true,
        child: bar(40, 4),
      ),
      grip(
        Rect.fromLTWH(frame.right - 10, frame.bottom - 10, 30, 30),
        SystemMouseCursors.resizeUpLeftDownRight,
        horizontal: true,
        vertical: true,
        child: Transform.rotate(
          angle: -math.pi / 4,
          child: const Icon(
            Icons.drag_handle,
            size: 18,
            color: Color(0xbbffffff),
          ),
        ),
      ),
    ];
  }
}
