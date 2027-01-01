import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/ui/widgets/directory_overlays.dart';
import 'package:fungi_app/ui/widgets/service_directory.dart';
import 'package:fungi_app/ui/widgets/service_directory_model.dart';

const peer = '12D3KooWTestNodeKtebgA123456789TestNodeg12345678Wy9J';
const device = DirectoryDevice('Desk PC', 'hidden-host', peer);
const service = DirectoryService(
  device: device,
  name: 'Notebook',
  displayName: 'Jupyter',
  reference: 'Notebook@desk-pc',
  kind: 'Web',
  running: true,
  port: 8888,
);
const option = 'Include device IDs';

void main() {
  test('Only readable fields participate in ordinary directory search', () {
    for (final term in [
      'NOTEbook@desk-PC',
      'jupYTER  pc',
      'desk Note',
      '  notebook  ',
    ]) {
      expect(searchDirectory([service], term)[service], isEmpty);
    }
    for (final term in [
      'hidden-host',
      '8888',
      'Web',
      'Running',
      'g',
      peer,
      'Notebook@hidden-host',
    ]) {
      expect(searchDirectory([service], term), isEmpty);
    }
    const fallback = DirectoryService(
      device: DirectoryDevice(peer, '', peer),
      name: 'Notebook',
      reference: 'Notebook@$peer',
      kind: 'Web',
      running: true,
    );
    expect(searchDirectory([fallback], 'g'), isEmpty);
    expect(searchDirectory([fallback], 'Notebook'), contains(fallback));
  });

  test(
    'ID matches preserve case, merge overlaps, and retain every literal hit',
    () {
      List<DeviceIdPart>? query(String input) =>
          searchDirectory([service], input, includeDeviceIds: true)[service];
      expect(query('NOTEBOOK G'), isNull);
      expect(query('JUPYTER'), isEmpty);
      expect(query('     $peer\n')!.single, (text: peer, highlighted: true));
      expect(query(peer.toLowerCase()), isNull);
      expect(
        query('notebook g')!.where((p) => p.highlighted).map((p) => p.text),
        ['g', 'g'],
      );
      expect(
        query('NoteBook@Ktebg tebgA')!.where((p) => p.highlighted).single.text,
        'KtebgA',
      );
      expect(
        query('12D3KooW Wy9J')!.where((p) => p.highlighted).map((p) => p.text),
        ['12D3KooW', 'Wy9J'],
      );
    },
  );

  for (final width in [320, 1280]) {
    testWidgets(
      'ID search with duplicate aliases, full ID, reset and large text at $width',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width.toDouble(), 800);
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        const alias = 'A long device name shared by two devices';
        const first = DirectoryDevice(alias, 'node', peer, online: false);
        const second = DirectoryDevice(
          alias,
          'other',
          '12D3KooWSecondNode123456789SecondNode123456789123456',
        );
        final services = [
          for (final d in [first, second])
            DirectoryService(
              device: d,
              name: 'A very long service name',
              reference: 'Service@$alias',
              kind: 'Web',
              running: true,
            ),
        ];
        await t.pumpWidget(
          MaterialApp(
            home: ServiceDirectory(
              devices: const [first, second],
              services: services,
              onApply: (_) async => null,
            ),
          ),
        );
        await t.pumpAndSettle();
        final field = find.byType(TextField);
        final height = t.getSize(field).height;
        final options = find.byTooltip('Search options');
        final item = find.byType(DirectoryCheckboxItem);
        Future<void> search(String input) async {
          await t.enterText(field, input);
          await t.pumpAndSettle();
        }

        Future<void> openOptions({required bool checked}) async {
          expect(find.text('ID'), findsNothing);
          expect(item, findsNothing);
          await t.tap(options);
          await t.pumpAndSettle();
          expect(item, findsOneWidget);
          expect(find.text(option), findsOneWidget);
          expect(
            t.getSemantics(item),
            isSemantics(
              label: option,
              hasTapAction: true,
              hasCheckedState: true,
              isChecked: checked,
            ),
          );
          expect(t.getRect(item).left, greaterThanOrEqualTo(0));
          expect(t.getRect(item).right, lessThanOrEqualTo(width));
          expect(t.getCenter(item).dy, greaterThan(t.getCenter(field).dy));
        }

        Future<void> selectOption() async {
          final original = t.widget<TextField>(field).controller!.value;
          await t.tap(find.text(option));
          await t.pumpAndSettle();
          expect(item, findsNothing);
          expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(t.widget<TextField>(field).controller!.text, original.text);
          expect(
            t.widget<TextField>(field).controller!.selection,
            original.selection,
          );
        }

        expect(options, findsNothing);
        await t.tap(field);
        await t.pumpAndSettle();
        final initial = t.getRect(options);
        final emptyInputWidth = t.getSize(find.byType(EditableText)).width;
        expect(initial.right, closeTo(t.getRect(field).right, 1));
        expect(find.byTooltip('Clear search'), findsNothing);
        expect(t.getRect(field).contains(initial.center), isTrue);
        expect(find.byIcon(Icons.more_horiz), findsOneWidget);
        await openOptions(checked: false);
        await selectOption();
        await openOptions(checked: true);
        await selectOption();
        await search(' $peer\n');
        expect(t.getRect(options), initial);
        final clear = t.getRect(find.byTooltip('Clear search'));
        expect(clear.right, closeTo(initial.left, 1));
        expect(
          t.getSize(find.byType(EditableText)).width,
          closeTo(emptyInputWidth - clear.width, 1),
        );
        expect(t.getRect(field).contains(clear.center), isTrue);
        expect(find.text('No matching services'), findsOneWidget);
        t.widget<TextField>(field).controller!.selection = const TextSelection(
          baseOffset: 3,
          extentOffset: 8,
        );
        await t.pumpAndSettle();
        await openOptions(checked: false);
        await selectOption();
        expect(t.getSize(field).height, height);
        expect(t.getRect(options), initial);
        expect(t.getRect(find.byTooltip('Clear search')), clear);
        expect(find.byKey(ValueKey(services.last.id)), findsNothing);
        final row = find.byKey(ValueKey(services.first.id));
        expect(row, findsOneWidget);
        expect(
          t
              .widget<IconButton>(
                find.byKey(ValueKey('quick-${services.first.id}')),
              )
              .onPressed,
          isNull,
        );
        final id = find.text('ID $peer', findRichText: true);
        expect(id, findsNWidgets(width == 320 ? 1 : 2));
        final hit = find.descendant(of: row, matching: id);
        expect(t.getRect(row).contains(t.getCenter(hit)), isTrue);
        await t.tap(find.byTooltip('Clear search'));
        await t.pumpAndSettle();
        expect(find.byTooltip('Clear search'), findsNothing);
        expect(t.getRect(options), initial);
        expect(t.getSize(find.byType(EditableText)).width, emptyInputWidth);
        expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        await search('Ktebg');
        expect(row, findsNothing);
        await openOptions(checked: false);
        await selectOption();
        expect(row, findsOneWidget);
        await search(' ');
        await search('Ktebg');
        expect(row, findsNothing);
        await openOptions(checked: false);
        await t.tapAt(const Offset(4, 4));
        await t.pumpAndSettle();
        expect(item, findsNothing);
        expect(row, findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('Keyboard can opt into ID search without changing the query', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 850);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: ServiceDirectory(
          devices: const [device],
          services: const [service],
          onApply: (_) async => null,
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    await t.enterText(field, 'Ktebg');
    await t.pumpAndSettle();
    final options = find.byTooltip('Search options');
    final item = find.byType(DirectoryCheckboxItem);
    Future<void> key(LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }

    await key(LogicalKeyboardKey.tab);
    final clear = find.byTooltip('Clear search');
    expect(t.getSemantics(clear), isSemantics(isFocused: true));
    await key(LogicalKeyboardKey.tab);
    expect(t.getSemantics(options), isSemantics(isFocused: true));
    await key(LogicalKeyboardKey.space);
    expect(item, findsOneWidget);
    await key(LogicalKeyboardKey.escape);
    expect(item, findsNothing);
    expect(find.text('Notebook'), findsNothing);
    expect(t.getSemantics(options), isSemantics(isFocused: true));
    await key(LogicalKeyboardKey.enter);
    await key(LogicalKeyboardKey.tab);
    expect(t.getSemantics(item), isSemantics(isFocused: true));
    await key(LogicalKeyboardKey.enter);
    expect(item, findsNothing);
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(t.widget<TextField>(field).controller!.text, 'Ktebg');
    expect(find.text('Notebook'), findsNWidgets(2));
    await t.tap(find.text('All services'));
    await t.pumpAndSettle();
    expect(options, findsNothing);
    await t.enterText(field, 'Ktebg');
    await t.pumpAndSettle();
    expect(find.text('Notebook'), findsNothing);
    await t.tap(options);
    await t.pumpAndSettle();
    expect(t.getSemantics(item), isSemantics(isChecked: false));
    await key(LogicalKeyboardKey.escape);
    await key(LogicalKeyboardKey.tab);
    expect(t.getSemantics(clear), isSemantics(isFocused: true));
    await key(LogicalKeyboardKey.enter);
    expect(clear, findsNothing);
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await key(LogicalKeyboardKey.tab);
    expect(t.getSemantics(options), isSemantics(isFocused: true));
  });
}
