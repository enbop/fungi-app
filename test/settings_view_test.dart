import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/models/daemon_models.dart';
import 'package:fungi_app/ui/pages/settings/settings.dart';
import 'package:fungi_app/ui/pages/settings/settings_logs.dart';
import 'package:fungi_app/ui/pages/settings/settings_view.dart';
import 'package:get/get.dart';

import 'test_storage.dart';

class _SettingsController extends FungiController {
  @override
  // No native daemon, preferences, real relays or platform interactions.
  // ignore: must_call_super
  void onInit() {}

  @override
  void changeTheme(ThemeOption option) => currentTheme.value = option;

  @override
  Future<void> openRelaySettingsDialog() async {}

  final sessionActions = <String>[];
  @override
  Future<void> disconnectDaemonSession() async =>
      sessionActions.add('disconnect');
  @override
  Future<void> stopDaemon() async => sessionActions.add('stop');
  @override
  Future<void> setLaunchAtLoginEnabled(bool enabled) async {
    launchAtLoginEnabled.value = enabled;
  }

  @override
  Future<void> setLaunchAtLoginHideToTray(bool enabled) async {
    launchAtLoginHideToTray.value = enabled;
  }

  final saved = <String>[];
  final gate = Completer<void>();
  @override
  Future<void> addCustomRelayAddress(String address) async {
    saved.add(address);
    await gate.future;
    relayConfig.value = RelayConfigView(
      relayEnabled: true,
      useCommunityRelays: true,
      customRelayAddresses: [address],
      effectiveRelayAddresses: const [],
    );
  }
}

void main() {
  setUpAll(() => setUpTestStorage('fungi-settings-'));

  Future<_SettingsController> open(
    WidgetTester t,
    double width, {
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 640);
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final c = _SettingsController();
    Get.put<FungiController>(c);
    addTearDown(Get.reset);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Settings())));
    await t.pumpAndSettle();
    return c;
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await t.ensureVisible(f.last);
    await t.pumpAndSettle();
    await t.tap(f.last);
    await t.pumpAndSettle();
  }

  for (final width in [320.0, 390.0, 600.0, 1280.0]) {
    testWidgets('settings theme, details and logs at $width', (t) async {
      final c = await open(t, width, scale: width == 320 ? 2 : 1);
      expect(find.byType(SettingsView), findsOneWidget);
      await tap(t, find.text('Theme'));
      expect(find.byType(width < 600 ? BottomSheet : Dialog), findsOneWidget);
      await tap(t, find.text('Dark'));
      expect(c.currentTheme.value, ThemeOption.dark);
      await tap(t, find.text('App version'));
      expect(find.text('Copy'), findsOneWidget);
      await tap(t, find.text('Close'));
      await tap(t, find.text('Path locations'));
      expect(find.text('Logs directory'), findsOneWidget);
      await tap(t, find.text('Close'));
      expect(c.logDirPath.value, isEmpty);
      await tap(t, find.text('Open daemon log viewer'));
      expect(find.byType(SettingsLogs), findsOneWidget);
      expect(
        t.getSize(find.byType(SettingsLogs)).width,
        lessThanOrEqualTo(width),
      );
      expect(find.text('Log path is not available yet.'), findsOneWidget);
      await tap(t, find.byType(CloseButton));
      expect(find.byType(SettingsLogs), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('session actions follow ownership and disabled state', (t) async {
    final c = await open(t, 390);
    c.isDaemonEnabled.value = true;
    c.daemonManagedExternally.value = true;
    await t.pumpAndSettle();
    expect(find.text('Stop'), findsNothing);
    await tap(t, find.text('Disconnect'));
    c.daemonManagedExternally.value = false;
    await t.pumpAndSettle();
    expect(find.text('Disconnect'), findsNothing);
    await tap(t, find.text('Stop'));
    c.isDaemonEnabled.value = false;
    await t.pumpAndSettle();
    expect(find.text('Stop'), findsNothing);
    expect(c.sessionActions, ['disconnect', 'stop']);
  });

  testWidgets('desktop startup preferences respect support and loading', (
    t,
  ) async {
    final c = await open(t, 600);
    final launch = find.widgetWithText(SwitchListTile, 'Launch at login');
    await tap(t, launch);
    expect(c.launchAtLoginEnabled.value, isFalse);
    c.launchAtLoginSupported.value = true;
    c.launchAtLoginLoading.value = true;
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(launch).onChanged, isNull);
    c.launchAtLoginLoading.value = false;
    await t.pumpAndSettle();
    await tap(t, launch);
    expect(c.launchAtLoginEnabled.value, isTrue);
    await tap(t, find.text('Hide app after launch at login'));
    expect(c.launchAtLoginHideToTray.value, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'relay edit stays in one panel through resize, discard and pending save',
    (t) async {
      final c = await open(t, 320, scale: 2);
      await tap(t, find.text('Relay Configuration'));
      await tap(t, find.text('Add Relay'));
      expect(find.byType(SettingsPanel), findsOneWidget);
      final input = find.byType(TextField);
      await t.enterText(input, 'demo-address');
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(1200, 760);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).controller!.text, 'demo-address');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tap(t, find.text('Cancel'));
      expect(t.widget<TextField>(input).controller!.text, 'demo-address');
      await tap(t, find.text('Add'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(c.saved, ['demo-address']);
      expect(input, findsOneWidget);
      c.gate.complete();
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(input, findsNothing);
      expect(find.text('Relay Configuration'), findsWidgets);
      await tap(t, find.byType(CloseButton));
      expect(t.takeException(), isNull);
    },
  );
}
