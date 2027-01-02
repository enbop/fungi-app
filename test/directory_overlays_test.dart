import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/ui/pages/settings/settings_logs.dart';
import 'package:fungi_app/ui/pages/theme/app_theme.dart';
import 'package:fungi_app/ui/widgets/directory_device_controls.dart';
import 'package:fungi_app/ui/widgets/directory_overlays.dart';
import 'package:fungi_app/ui/widgets/service_apply_form.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';

void main() {
  Future<void> open(
    WidgetTester t,
    Size size,
    void Function(BuildContext) onOpen, {
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => onOpen(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
  }

  testWidgets('desktop panels align titles and separate content', (t) async {
    final panels = <String, void Function(BuildContext)>{
      'Trusted devices': (context) => showDevicePanel<void>(
        context,
        DeviceTrustList(
          devices: const [],
          trusted: const {},
          onChange: (_, _) async => false,
        ),
      ),
      'Daemon Logs': (context) => showDialog<void>(
        context: context,
        builder: (_) =>
            const SettingsLogs(logsDirPath: '', currentFile: '', content: ''),
      ),
      'Add service': (context) => ServiceApplyForm(
        targets: const [],
        pickFile: () async => null,
        recipes: (_) async => [],
        details: (_, _) async => [],
        submit: (_, _) async => null,
      ).show(context),
    };

    for (final entry in panels.entries) {
      await open(t, const Size(960, 720), entry.value);
      final dialog = t.widget<Dialog>(find.byType(Dialog));
      final shape = dialog.shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(16));
      final title = find.text(entry.key);
      expect(t.getSemantics(title).flagsCollection.isHeader, isTrue);
      final divider = find.descendant(
        of: find.byType(PanelHeader),
        matching: find.byType(Divider),
      );
      final rule = t.getRect(divider);
      expect(rule.width, dialog.constraints!.maxWidth);
      expect(t.getTopLeft(title).dx - rule.left, 16);
      expect(t.getBottomRight(title).dy, lessThan(rule.top));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    }
  });

  testWidgets('large log controls stay usable above a keyboard', (t) async {
    var refreshed = 0;
    await open(
      t,
      const Size(320, 568),
      (context) => showDialog<void>(
        context: context,
        builder: (_) => SettingsLogs(
          logsDirPath: '',
          currentFile: '',
          content: 'Ready',
          onRefresh: () => refreshed++,
        ),
      ),
      scale: 2,
    );
    t.view.viewInsets = const FakeViewPadding(bottom: 420);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Refresh'));
    expect(refreshed, 1);
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
    expect(find.byType(SettingsLogs), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final width in [320, 390, 600, 1280]) {
    testWidgets(
      'device editor preserves input across keyboard and resize at $width',
      (t) async {
        DeviceInput? saved;
        final small = width == 320;
        await open(t, Size(width.toDouble(), small ? 568 : 800), (
          context,
        ) async {
          saved = await showDevicePanel<DeviceInput>(
            context,
            const DeviceEditor(devices: []),
          );
        }, scale: small ? 2 : 1);
        final panel = width < 600
            ? find.byType(BottomSheet)
            : find.byType(Dialog);
        expect(panel, findsOneWidget);
        if (width >= 600) {
          expect(t.getSize(find.byType(DirectoryPanel)).width, 424);
        }
        final fields = find.byType(TextFormField);
        await t.enterText(fields.first, 'sample-id');
        t.view.viewInsets = const FakeViewPadding(bottom: 240);
        await t.pumpAndSettle();
        await t.ensureVisible(fields.last);
        await t.pumpAndSettle();
        await t.enterText(fields.last, 'Studio');
        final save = find.text('Save device');
        await t.pumpAndSettle();
        expect(
          t.getBottomLeft(save).dy,
          lessThanOrEqualTo(t.view.physicalSize.height - 240),
        );
        t.view.physicalSize = const Size(740, 360);
        await t.pumpAndSettle();
        t.view.resetViewInsets();
        t.view.physicalSize = Size(width.toDouble(), 800);
        await t.pumpAndSettle();
        expect(find.text('sample-id'), findsOneWidget);
        expect(find.text('Studio'), findsOneWidget);
        await t.tap(save);
        await t.pumpAndSettle();
        expect(saved, (peer: 'sample-id', name: 'Studio'));
        expect(find.byType(DeviceEditor), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('back or close can keep or discard an edited name', (t) async {
    DeviceInput? result;
    await open(t, const Size(390, 844), (context) async {
      result = await showDevicePanel<DeviceInput>(
        context,
        const DeviceEditor(
          devices: [],
          device: DirectoryDevice('Home', 'home', 'demo-home'),
        ),
      );
    });
    await t.enterText(find.byType(TextFormField), 'Other name');
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.text('Other name'), findsOneWidget);
    await t.tap(find.byTooltip('Close'));
    await t.pumpAndSettle();
    await t.tap(find.text('Discard'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    // The editor is already the current route during the reverse animation.
    await t.tap(find.text('Save name'));
    await t.pumpAndSettle();
    expect(find.byType(DeviceEditor), findsNothing);
    expect(result, isNull);
  });

  testWidgets('device confirmation scrolls long IDs and defaults to Cancel', (
    t,
  ) async {
    bool? result;
    final peer = 'sample-id-' * 12;
    await open(t, const Size(320, 568), (context) async {
      result = await confirmDeviceAction(
        context,
        DirectoryDevice('Office', 'host', peer),
        'Remove',
        'This also revokes trust.',
      );
    }, scale: 2);
    expect(find.text(peer), findsOneWidget);
    expect(t.getSize(find.byType(AlertDialog)).width, lessThanOrEqualTo(320));
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    expect(result, isNull);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(result, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('short keyboard viewport can scroll to both safe choices', (
    t,
  ) async {
    bool? choice;
    await open(t, const Size(320, 568), (context) async {
      choice = await confirmDeviceAction(
        context,
        DirectoryDevice('Long device name ' * 4, 'host', 'example-' * 10),
        'Revoke trust for',
        'This keeps the device in your saved list.',
        confirmLabel: 'Revoke trust',
      );
    }, scale: 2);
    for (final shape in [const Size(320, 568), const Size(740, 360)]) {
      t.view.physicalSize = shape;
      t.view.viewInsets = FakeViewPadding(bottom: shape.height - 150);
      await t.pumpAndSettle();
      for (final label in ['Revoke trust', 'Cancel']) {
        final target = find.text(label);
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
      }
    }
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(choice, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('a double tap cannot approve during the opening animation', (
    t,
  ) async {
    var approvals = 0;
    await open(t, const Size(390, 844), (context) async {
      if (await confirmDeviceAction(
        context,
        const DirectoryDevice('Home', 'host', 'demo-home'),
        'Remove',
        'This also revokes trust.',
      )) {
        approvals++;
      }
    });
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    await t.tap(find.text('Open'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    await t.tap(find.text('Remove'));
    await t.pumpAndSettle();
    expect(approvals, 0);
    final confirmPosition = t.getCenter(find.text('Remove'));
    await t.tapAt(confirmPosition);
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    await t.tapAt(confirmPosition);
    await t.pumpAndSettle();
    expect(approvals, 1);
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets(
    'anchored menu restores keyboard focus and only invokes one action',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      int count = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(materialTapTargetSize: MaterialTapTargetSize.padded),
          home: Scaffold(
            body: Builder(
              builder: (context) => Align(
                alignment: Alignment.topRight,
                child: directoryMenu<VoidCallback>(
                  context: context,
                  tooltip: 'Add',
                  icon: const Icon(Icons.add),
                  onSelected: (action) => action(),
                  itemBuilder: (ctx) => [
                    directoryAction(
                      ctx,
                      Icons.devices_outlined,
                      'Add device',
                      () => count++,
                    ),
                    directoryAction(
                      ctx,
                      Icons.layers_outlined,
                      'Add service',
                      () => count += 10,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> key(LogicalKeyboardKey key) async {
        await t.sendKeyEvent(key);
        await t.pumpAndSettle();
      }

      await key(LogicalKeyboardKey.tab);
      await key(LogicalKeyboardKey.enter);
      expect(find.bySemanticsLabel('Add device'), findsOneWidget);
      expect(find.bySemanticsLabel('Add service'), findsOneWidget);
      expect(
        t
            .getSize(
              find.widgetWithText(PopupMenuItem<VoidCallback>, 'Add device'),
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      await key(LogicalKeyboardKey.escape);
      expect(find.text('Add device'), findsNothing);
      expect(count, 0);
      await key(LogicalKeyboardKey.enter);
      // Flutter Web maps ArrowDown to scroll, using Tab for focus traversal.
      await key(kIsWeb ? LogicalKeyboardKey.tab : LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.enter);
      expect(count, 1);
    },
  );
}
