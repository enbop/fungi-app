import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/main_preview.dart';
import 'package:fungi_app/preview/sample_network.dart';

void main() {
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets(
    'compare navigation without losing a service connection or search',
    (tester) async {
      window(tester, const Size(1440, 980));
      await tester.pumpWidget(const PreviewLab());
      expect(find.byType(NavigationBar), findsNothing);
      await tester.enterText(find.byType(TextField), 'postgres');
      await tester.pumpAndSettle();
      await tap(tester, find.text('PostgreSQL').last);
      await tap(tester, find.text('Connect & Copy'));
      await tap(tester, find.byTooltip('Compare navigation'));
      await tap(
        tester,
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Bottom tabs'),
      );
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('127.0.0.1:15432'), findsOneWidget);
      await tap(tester, find.byTooltip('Compare navigation'));
      await tap(
        tester,
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Unified'),
      );
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('127.0.0.1:15432'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'postgres',
      );
      await tap(tester, find.byTooltip('Compare navigation'));
      await tap(
        tester,
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Bottom tabs'),
      );
      await tap(tester, find.byIcon(Icons.devices_outlined));
      expect(find.byType(ExpansionTile), findsWidgets);
      await tap(tester, find.byTooltip('Compare navigation'));
      await tap(
        tester,
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Unified'),
      );
      expect(find.byType(TextField), findsOneWidget);
    },
  );

  testWidgets('removing a trusted device also revokes its trust', (
    tester,
  ) async {
    window(tester, const Size(390, 844));
    await tester.pumpWidget(const FungiPreview(scenario: Scenario.empty));
    expect(find.byType(NavigationBar), findsNothing);
    await tap(tester, find.text('This device'));
    await tap(tester, find.text('Add device').last);
    await tap(tester, find.text('Discover via mDNS'));
    await tap(tester, find.text('Office mini'));
    await tap(tester, find.text('Save device'));
    expect(find.text('Files'), findsOneWidget);
    await tap(tester, find.byTooltip('Device details'));
    expect(find.textContaining('Not trusted'), findsOneWidget);
    await tap(tester, find.text('Rename'));
    await tester.enterText(find.byType(TextFormField), 'Office');
    await tap(tester, find.text('Save name'));
    expect(find.text('Office'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    await tap(tester, find.byTooltip('Device details'));
    await tap(tester, find.text('Trust device'));
    await tap(tester, find.text('Trust'));
    await tap(tester, find.byTooltip('Device details'));
    expect(find.textContaining('· Trusted'), findsOneWidget);
    await tap(tester, find.text('Remove device'));
    await tap(tester, find.text('Cancel'));
    expect(find.text('Office'), findsOneWidget);
    await tap(tester, find.byTooltip('Device details'));
    expect(find.textContaining('· Trusted'), findsOneWidget);
    await tap(tester, find.text('Remove device'));
    expect(find.textContaining('revokes its trust'), findsOneWidget);
    await tap(tester, find.text('Remove'));
    expect(find.text('Files'), findsNothing);
    await tap(tester, find.byTooltip('Settings'));
    await tap(tester, find.text('Trusted devices'));
    expect(find.text('Office'), findsNothing);
    expect(find.text('No trusted devices.'), findsOneWidget);
  });

  testWidgets('revoking trust keeps the saved device', (tester) async {
    window(tester, const Size(390, 844));
    await tester.pumpWidget(const FungiPreview());
    await tap(tester, find.byTooltip('Settings'));
    await tap(tester, find.text('Trusted devices'));
    await tap(tester, find.text('Revoke'));
    await tap(tester, find.text('Revoke trust'));
    expect(find.text('No trusted devices.'), findsOneWidget);
    expect(find.widgetWithText(ListTile, home.peer), findsOneWidget);
  });

  testWidgets(
    'desktop add validates duplicate IDs, supports manual entry and offline details',
    (tester) async {
      window(tester, const Size(1180, 730));
      await tester.pumpWidget(const FungiPreview());
      await tap(tester, find.byTooltip('Add device'));
      await tester.enterText(find.byType(TextFormField).first, 'demo-home');
      await tester.enterText(find.byType(TextFormField).last, 'Desk');
      await tap(tester, find.text('Save device'));
      expect(find.text('Device already saved'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, 'desk-id');
      await tap(tester, find.text('Save device'));
      // A newly added device has no cached services to show.
      expect(find.text('Offline'), findsWidgets);
      expect(find.text('No service list available.'), findsOneWidget);
      expect(find.textContaining('Last known'), findsNothing);
      await tap(tester, find.byTooltip('Device details'));
      await tap(tester, find.text('Connection details'));
      expect(find.text('None'), findsOneWidget);
      await tap(tester, find.text('Refresh'));
      expect(find.textContaining('Still offline'), findsOneWidget);
    },
  );

  testWidgets('lab navigation fits compact screens and desktop breakpoints', (
    tester,
  ) async {
    window(tester, const Size(1280, 800));
    await tester.pumpWidget(const PreviewLab());
    await tap(tester, find.byTooltip('Compare navigation'));
    await tap(
      tester,
      find.widgetWithText(CheckedPopupMenuItem<bool>, 'Bottom tabs'),
    );
    for (final w in [320, 375, 540, 560, 680, 920, 980, 1100, 1200]) {
      tester.view.physicalSize = Size(w.toDouble(), 760);
      await tester.pumpAndSettle();
    }
  });
}
