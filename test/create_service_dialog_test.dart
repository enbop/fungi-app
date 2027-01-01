import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/models/service_apply_result.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pbgrpc.dart';
import 'package:fungi_app/ui/widgets/create_service_dialog.dart';
import 'package:get/get.dart';
import 'package:grpc/grpc.dart';

import 'service_apply_client_test.dart' show ApplyDaemon;
import 'test_storage.dart';

class DialogController extends FungiController {
  int listCount = 0;
  int resolveCount = 0;
  int applyCount = 0;
  String? resolvedPeer;
  List<String> warnings = const [];
  bool? requestedStart;
  String? requestedName;
  String? requestedPeer;
  Completer<ServiceApplyResult>? pendingApply;
  Completer<List<RecipeSummary>>? pendingList;
  Completer<RecipeDetail>? pendingDetails;
  List<RecipeSummary> recipes = [
    RecipeSummary(id: 'filebrowser', name: 'File Browser'),
  ];
  ServiceApplyResult result = const ServiceApplyResult(
    disposition: ServiceApplyDisposition.complete,
  );

  @override
  // Keep this UI test independent of daemon and desktop plugin startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<List<RecipeSummary>> listServiceRecipes({bool refresh = false}) async {
    listCount++;
    return pendingList == null ? recipes : await pendingList!.future;
  }

  @override
  Future<RecipeDetail> getServiceRecipeDetail({
    required String recipeId,
    bool refresh = false,
  }) async => pendingDetails == null
      ? RecipeDetail(
          summary: RecipeSummary(id: recipeId, name: 'File Browser'),
        )
      : await pendingDetails!.future;

  @override
  Future<ResolveRecipeResponse> resolveServiceRecipe({
    required String recipeId,
    String? serviceName,
    String? peerId,
    bool refresh = false,
  }) async {
    resolveCount++;
    requestedName = serviceName;
    resolvedPeer = peerId;
    return ResolveRecipeResponse(
      manifestYaml: 'resolved service',
      warnings: warnings,
    );
  }

  @override
  Future<ServiceApplyResult> createLocalServiceFromResolvedRecipe(
    ResolveRecipeResponse resolved, {
    bool startAfterApply = false,
  }) async {
    applyCount++;
    requestedStart = startAfterApply;
    return pendingApply == null ? result : await pendingApply!.future;
  }

  @override
  Future<ServiceApplyResult> createRemoteServiceFromResolvedRecipe({
    required String peerId,
    required ResolveRecipeResponse resolved,
    bool startAfterApply = false,
  }) async {
    requestedPeer = peerId;
    return createLocalServiceFromResolvedRecipe(
      resolved,
      startAfterApply: startAfterApply,
    );
  }
}

class BlockedRefreshDaemon extends ApplyDaemon {
  final refreshEntered = Completer<void>();
  final releaseRefresh = Completer<void>();
  DateTime? refreshDeadline;
  bool failApply = false;

  @override
  void checkApply(ServiceCall call) {
    if (failApply) throw GrpcError.internal('apply rejected');
    super.checkApply(call);
  }

  Future<void> waitForRefresh(ServiceCall call) async {
    if (!refreshEntered.isCompleted) {
      refreshDeadline = call.deadline;
      refreshEntered.complete();
    }
    await releaseRefresh.future;
    if (failApply) throw GrpcError.unavailable('list refresh failed');
  }

  @override
  Future<ListServicesResponse> listServices(
    ServiceCall call,
    Empty request,
  ) async {
    await waitForRefresh(call);
    return ListServicesResponse(servicesJson: '[${instance(phaseAfterApply)}]');
  }

  @override
  Future<ServiceAccessesResponse> listServiceAccesses(
    ServiceCall call,
    ListServiceAccessesRequest request,
  ) async {
    await waitForRefresh(call);
    return ServiceAccessesResponse(serviceAccessesJson: '[]');
  }
}

class RefreshTrackingController extends FungiController {
  final refreshFinished = Completer<void>();

  @override
  Future<void> refreshLocalServicesData() async {
    await super.refreshLocalServicesData();
    refreshFinished.complete();
  }

  @override
  Future<void> refreshPeerDeviceServicesData({
    String? peerId,
    bool cached = false,
  }) async {
    await super.refreshPeerDeviceServicesData(peerId: peerId, cached: cached);
    if (!cached) refreshFinished.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => setUpTestStorage('fungi-dialog-test-'));
  late DialogController controller;
  setUp(() {
    Get.testMode = true;
    controller = DialogController();
    Get.put<FungiController>(controller);
  });
  tearDown(() => Get.reset());

  for (final remote in [false, true]) {
    for (final failed in [false, true]) {
      test(
        '${remote ? 'remote' : 'local'} ${failed ? 'failed' : 'partial'} apply returns while refresh is pending',
        () async {
          final daemon = BlockedRefreshDaemon()
            ..partialApply = !failed
            ..failApply = failed;
          final server = Server.create(services: [daemon]);
          await server.serve(address: '127.0.0.1', port: 0);
          final channel = ClientChannel(
            '127.0.0.1',
            port: server.port!,
            options: const ChannelOptions(
              credentials: ChannelCredentials.insecure(),
            ),
          );
          final applyController = RefreshTrackingController()
            ..fungiClient = FungiDaemonClient(channel)
            ..addressBook.add(DeviceInfo(peerId: 'peer-7'));
          final resolved = ResolveRecipeResponse(manifestYaml: 'manifest');
          final resultFuture = remote
              ? applyController.createRemoteServiceFromResolvedRecipe(
                  peerId: 'peer-7',
                  resolved: resolved,
                )
              : applyController.createLocalServiceFromResolvedRecipe(resolved);
          try {
            await daemon.refreshEntered.future.timeout(
              const Duration(seconds: 5),
            );
            final result = await resultFuture.timeout(
              const Duration(seconds: 2),
            );
            expect(
              result.disposition,
              failed
                  ? ServiceApplyDisposition.failed
                  : ServiceApplyDisposition.partial,
            );
            expect(
              result.message,
              contains(failed ? 'apply rejected' : 'Address already in use'),
            );
            expect(daemon.refreshDeadline, isNotNull);
            expect(applyController.refreshFinished.isCompleted, isFalse);
          } finally {
            daemon.releaseRefresh.complete();
            try {
              await resultFuture;
              await applyController.refreshFinished.future.timeout(
                const Duration(seconds: 5),
              );
              if (!remote) {
                expect(applyController.localServicesLoading.value, isFalse);
                if (failed) {
                  expect(
                    applyController.localServicesError.value,
                    contains('list refresh failed'),
                  );
                } else {
                  expect(applyController.localServices.single.name, 'files');
                }
              } else if (!failed) {
                expect(
                  applyController.peerRemoteServices['peer-7'],
                  hasLength(1),
                );
              }
            } finally {
              await channel.shutdown();
              await server.shutdown();
            }
          }
        },
      );
    }
  }

  final title = find.text('Add service');
  final target = find.byKey(const ValueKey('apply-target'));
  final start = find.byKey(const ValueKey('apply-start'));
  final submit = find.byKey(const ValueKey('apply-submit'));
  final instance = find.byKey(const ValueKey('apply-name'));
  final desk = DeviceInfo(peerId: 'peer-7', name: 'Desk');

  Future<void> tap(WidgetTester t, Finder control) async {
    await t.ensureVisible(control);
    await t.pumpAndSettle();
    await t.tap(control);
    await t.pumpAndSettle();
  }

  Future<void> openDialog(
    WidgetTester t,
    Size viewport, {
    DeviceInfo? initialPeer,
  }) async {
    t.view.physicalSize = viewport;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showCreateServiceDialog(context, initialPeer: initialPeer),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    if (controller.pendingList != null || controller.pendingDetails != null) {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    } else {
      await t.pumpAndSettle();
    }
    expect(title, findsOneWidget);
    expect(find.text('Community recipes'), findsOneWidget);
    expect(find.text('Choose service file'), findsNothing);
    expect(
      t.getCenter(find.text('Recipe')).dx,
      lessThan(t.getCenter(find.text('Service file')).dx),
    );
    expect(controller.listCount, 1);
    final surface = find
        .descendant(of: find.byType(Dialog), matching: find.byType(Material))
        .first;
    if (viewport.width < 600) {
      expect(t.getSize(surface), viewport);
    } else {
      expect(t.getSize(surface).width, inInclusiveRange(560, 640));
      expect(t.getCenter(surface), viewport.center(Offset.zero));
    }
  }

  for (final size in [const Size(320, 640), const Size(1200, 1000)]) {
    group('Apply at ${size.width}', () {
      testWidgets('busy state blocks double taps, close and Back', (t) async {
        final pending = controller.pendingApply =
            Completer<ServiceApplyResult>();
        await openDialog(t, size);
        await tap(t, start);
        expect(find.text('Apply & Start'), findsOneWidget);
        await t.ensureVisible(submit);
        await t.pumpAndSettle();
        // Even the second tap before the next build cannot start a new request.
        await t.tap(submit);
        await t.tap(submit);
        await t.pump();
        await t.pump();
        expect(controller.resolveCount, 1);
        expect(controller.applyCount, 1);
        expect(controller.requestedStart, isTrue);
        expect(t.widget<FilledButton>(submit).onPressed, isNull);
        await t.tap(find.byTooltip('Close'));
        await t.pump();
        await t.binding.handlePopRoute();
        await t.pump(const Duration(milliseconds: 500));
        expect(title, findsOneWidget);
        expect(find.text('Discard changes?'), findsNothing);
        pending.complete(controller.result);
        await t.pumpAndSettle();
        expect(title, findsNothing);
        expect(find.text('Open'), findsOneWidget);
        expect(controller.applyCount, 1);
      });

      testWidgets(
        'partial apply retains verified state, draft and startup choice',
        (t) async {
          controller.result = const ServiceApplyResult(
            disposition: ServiceApplyDisposition.partial,
            errorMessage: 'startup failed: module unavailable',
            outcome: ServiceApplyOutcome(
              manifestChange: 'created',
              workloadAction: 'none',
              finalPhase: 'stopped',
            ),
          );
          controller.addressBook.add(desk);
          await openDialog(t, size);
          await t.enterText(instance, 'my-files');
          await tap(t, start);
          await tap(t, submit);
          expect(title, findsOneWidget);
          expect(
            find.textContaining('definition applied, but'),
            findsOneWidget,
          );
          expect(
            find.textContaining('startup failed: module unavailable'),
            findsOneWidget,
          );
          expect(find.textContaining('Final state: stopped.'), findsOneWidget);
          expect(t.widget<TextField>(instance).controller!.text, 'my-files');
          expect(t.widget<CheckboxListTile>(start).value, isTrue);
          expect(t.widget<FilledButton>(submit).onPressed, isNotNull);
          await tap(t, find.text('Refresh'));
          expect(
            find.textContaining('definition applied, but'),
            findsOneWidget,
          );
          expect(t.widget<TextField>(instance).controller!.text, 'my-files');
          await tap(t, target);
          await tap(t, find.text('Desk').last);
          expect(find.textContaining('my-files · This device'), findsOneWidget);
          expect(find.text('Apply & Start'), findsOneWidget);
          expect(controller.applyCount, 1);
        },
      );

      testWidgets(
        'ordinary apply forwards the entered instance name and target',
        (t) async {
          controller.addressBook.add(desk);
          await openDialog(t, size);
          await tap(t, target);
          await tap(t, find.text('Desk').last);
          expect(t.widget<TextField>(instance).readOnly, isFalse);
          await t.enterText(instance, 'my-files');
          await tap(t, find.text('Service file'));
          await tap(t, find.text('Recipe'));
          expect(find.text('Apply to Device'), findsOneWidget);
          await tap(t, submit);
          expect(controller.requestedName, 'my-files');
          expect(controller.resolvedPeer, 'peer-7');
          expect(controller.requestedPeer, 'peer-7');
          expect(controller.requestedStart, isFalse);
          expect(controller.applyCount, 1);
          expect(title, findsNothing);
        },
      );

      for (final changed in [false, true]) {
        testWidgets(
          'directory target with optional Start, session change = $changed',
          (t) async {
            controller.addressBook.addAll([
              DeviceInfo(peerId: 'other', name: 'Other'),
              desk,
            ]);
            await openDialog(t, size, initialPeer: desk);
            expect(find.text('Desk'), findsOneWidget);
            await tap(t, start);
            if (changed) controller.peerId.value = 'different';
            await tap(t, submit);
            if (changed) {
              expect(controller.resolveCount, 0);
              expect(controller.applyCount, 0);
              expect(
                find.text('Daemon changed. Reopen Apply Service.'),
                findsOneWidget,
              );
            } else {
              expect(controller.resolvedPeer, 'peer-7');
              expect(controller.requestedPeer, 'peer-7');
              expect(controller.requestedStart, isTrue);
              expect(controller.applyCount, 1);
            }
          },
        );
      }

      testWidgets(
        'warnings can be cancelled and the session is checked again on Continue',
        (t) async {
          controller.warnings = ['Review the selected target'];
          await openDialog(t, size);
          await t.enterText(instance, 'my-files');
          expect(find.text('Apply Here'), findsOneWidget);
          await tap(t, submit);
          expect(
            find.textContaining(controller.warnings.single),
            findsOneWidget,
          );
          await tap(t, find.text('Cancel').last);
          expect(controller.applyCount, 0);
          expect(t.widget<TextField>(instance).controller!.text, 'my-files');
          await tap(t, submit);
          controller.peerId.value = 'another-session';
          await tap(t, find.text('Continue'));
          expect(controller.resolveCount, 2);
          expect(controller.applyCount, 0);
          expect(
            find.text('Daemon changed. Reopen Apply Service.'),
            findsOneWidget,
          );
        },
      );

      testWidgets('discard confirmation preserves a cancelled draft', (
        t,
      ) async {
        await openDialog(t, size);
        await t.enterText(instance, 'keep-this');
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tap(t, find.text('Cancel').last);
        expect(t.widget<TextField>(instance).controller!.text, 'keep-this');
        await tap(t, find.byTooltip('Close'));
        await tap(t, find.text('Discard'));
        expect(title, findsNothing);
        expect(controller.resolveCount, 0);
        expect(controller.applyCount, 0);
      });
    });
  }

  testWidgets('completion under another route closes only the service form', (
    t,
  ) async {
    final pending = controller.pendingApply = Completer<ServiceApplyResult>();
    await openDialog(t, const Size(390, 844));
    await t.tap(submit);
    await t.pump();
    await t.pump();
    expect(controller.applyCount, 1);
    final notice = showDialog<void>(
      context: t.element(title),
      builder: (_) => const AlertDialog(title: Text('Notice')),
    );
    await t.pumpAndSettle();
    pending.complete(controller.result);
    await t.pumpAndSettle();
    expect(find.text('Notice'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await notice;
    expect(title, findsNothing);
    expect(find.text('Open'), findsOneWidget);
    expect(controller.applyCount, 1);
  });

  testWidgets('catalog opens once and file mode survives a resize', (t) async {
    await openDialog(t, const Size(390, 844));
    expect(t.widget<TextField>(instance).controller!.text, 'filebrowser');
    await t.enterText(instance, 'custom-instance');
    await tap(t, find.text('Service file'));
    t.view.physicalSize = const Size(1200, 1000);
    await t.pumpAndSettle();
    expect(find.text('Choose service file'), findsOneWidget);
    expect(find.text('Community recipes'), findsNothing);
    await tap(t, find.text('Recipe'));
    expect(t.widget<TextField>(instance).controller!.text, 'custom-instance');
    expect(controller.listCount, 1);
    expect(controller.applyCount, 0);
  });

  testWidgets('empty community catalog keeps the file option available', (
    t,
  ) async {
    controller.recipes = [];
    await openDialog(t, const Size(390, 844));
    expect(find.text('No recipes are currently available.'), findsOneWidget);
    await tap(t, find.text('Service file'));
    expect(find.text('Choose service file'), findsOneWidget);
    expect(controller.applyCount, 0);
  });

  testWidgets('failed initial catalog read can switch to file and recover', (
    t,
  ) async {
    final list = controller.pendingList = Completer<List<RecipeSummary>>();
    await openDialog(t, const Size(390, 844));
    list.completeError(StateError('catalog unavailable'));
    controller.pendingList = null;
    await t.pumpAndSettle();
    expect(find.textContaining('catalog unavailable'), findsOneWidget);
    await tap(t, find.text('Service file'));
    expect(find.text('Choose service file'), findsOneWidget);
    expect(find.textContaining('catalog unavailable'), findsNothing);
    await tap(t, find.text('Recipe'));
    expect(t.widget<TextField>(instance).controller!.text, 'filebrowser');
    expect(controller.listCount, 2);
    expect(controller.applyCount, 0);
  });

  for (final details in [false, true]) {
    testWidgets(
      'late catalog response cannot replace a file error (details=$details)',
      (t) async {
        if (details) {
          controller.pendingDetails = Completer<RecipeDetail>();
        } else {
          controller.pendingList = Completer<List<RecipeSummary>>();
        }
        await openDialog(t, const Size(390, 844));
        expect(t.widget<FilledButton>(submit).onPressed, isNull);
        await t.tap(find.text('Service file'));
        await t.pumpAndSettle();
        await tap(t, submit);
        expect(find.text('Select a service file first'), findsOneWidget);
        controller.pendingDetails?.completeError(StateError('late details'));
        controller.pendingList?.complete(controller.recipes);
        controller.pendingList = null;
        controller.pendingDetails = null;
        await t.pumpAndSettle();
        expect(find.text('Select a service file first'), findsOneWidget);
        expect(find.textContaining('late details'), findsNothing);
        await tap(t, find.text('Recipe'));
        expect(find.text('Recipe details'), findsOneWidget);
      },
    );
  }

  testWidgets('removing a recipe during refresh requires a new selection', (
    t,
  ) async {
    await openDialog(t, const Size(390, 844));
    await t.enterText(instance, 'keep-my-name');
    controller.recipes = [RecipeSummary(id: 'other', name: 'Other')];
    await tap(t, find.text('Refresh'));
    expect(find.textContaining('Recipe no longer available'), findsOneWidget);
    await tap(t, submit);
    expect(controller.resolveCount, 0);
    expect(find.text('Choose a recipe first'), findsOneWidget);
    expect(t.widget<TextField>(instance).controller!.text, 'keep-my-name');
    await tap(t, find.byType(DropdownButtonFormField<String>).last);
    await tap(t, find.textContaining('Other (').last);
    await tap(t, submit);
    expect(controller.applyCount, 1);
    expect(controller.requestedName, 'keep-my-name');
  });

  testWidgets(
    'narrow peer selector distinguishes long duplicate aliases and Esc closes',
    (t) async {
      const label = 'a long name repeated across two devices in the same group';
      // Synthetic base58-shaped IDs with distinct suffixes, no live peers.
      const first = '12D3KooWFungiDemoFungiDemoFungiDemoFungiDemo12345678';
      const second = '12D3KooWFungiDemoFungiDemoFungiDemoFungiDemoabcdefgh';
      controller.addressBook.addAll([
        DeviceInfo(peerId: first, name: label),
        DeviceInfo(peerId: second, name: label),
      ]);
      await openDialog(t, const Size(320, 568));
      await tap(t, target);
      expect(find.text('ID …12345678').last.hitTestable(), findsOneWidget);
      final id = find.text('ID …abcdefgh').last;
      expect(t.getSemantics(id).label, contains('Peer ID $second'));
      await tap(t, id);
      expect(t.state<FormFieldState<String>>(target).value, second);
      expect(find.text('ID …abcdefgh').hitTestable(), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await tap(t, find.text('Discard'));
      expect(title, findsNothing);
      expect(controller.applyCount, 0);
    },
  );

  for (final size in [const Size(390, 844), const Size(1200, 1000)]) {
    testWidgets(
      'target blank area applies to the correct duplicate at ${size.width}',
      (t) async {
        const chosen = '12D3KooWFungiDemoFungiDemoFungiDemoFungiDemoABCDEFGH';
        controller.addressBook.addAll([
          DeviceInfo(
            peerId: '12D3KooWFungiDemoFungiDemoFungiDemoFungiDemoabcdefgh',
            name: 'Desk',
          ),
          DeviceInfo(peerId: chosen, name: 'Desk'),
        ]);
        await openDialog(t, size);
        await tap(t, target);
        final id = find.text('ID …ABCDEFGH').last;
        final box = t.getRect(id);
        expect(t.getSemantics(id).label, 'Desk, Peer ID $chosen');
        await t.tapAt(Offset(box.left - 6, box.center.dy));
        await t.pumpAndSettle();
        expect(t.state<FormFieldState<String>>(target).value, chosen);
        await tap(t, submit);
        expect(controller.requestedPeer, chosen);
        expect(controller.applyCount, 1);
      },
    );
  }

  testWidgets(
    'keyboard at 320 retains focus when the footer starts scrolling',
    (t) async {
      await openDialog(t, const Size(320, 568));
      await tap(t, instance);
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isTrue);
      t.testTextInput.enterText('still-here');
      await t.pumpAndSettle();
      expect(t.getRect(instance).bottom, lessThanOrEqualTo(268));
      await tap(t, submit);
      expect(controller.requestedName, 'still-here');
      expect(controller.applyCount, 1);
    },
  );

  testWidgets(
    'keyboard editing and resize retain the selected device and instance',
    (t) async {
      controller.addressBook.addAll([
        DeviceInfo(peerId: 'other', name: 'Other'),
        desk,
      ]);
      await openDialog(t, const Size(390, 844), initialPeer: desk);
      await tap(t, start);
      await tap(t, instance);
      expect(t.testTextInput.isVisible, isTrue);
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      t.testTextInput.enterText('rotated-files');
      await t.pumpAndSettle();
      expect(t.getBottomLeft(submit).dy, lessThanOrEqualTo(544));
      expect(submit.hitTestable(), findsOneWidget);
      t.view.resetViewInsets();
      for (final size in [
        const Size(844, 390),
        const Size(600, 720),
        const Size(390, 844),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('Desk'), findsOneWidget);
        expect(t.widget<TextField>(instance).controller!.text, 'rotated-files');
        expect(t.widget<CheckboxListTile>(start).value, isTrue);
        expect(submit.hitTestable(), findsOneWidget);
      }
      await tap(t, submit);
      expect(controller.resolvedPeer, 'peer-7');
      expect(controller.requestedPeer, 'peer-7');
      expect(controller.requestedName, 'rotated-files');
      expect(controller.requestedStart, isTrue);
      expect(controller.applyCount, 1);
    },
  );

  testWidgets(
    'narrow screen with double text can validate an empty file and cancel',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await openDialog(t, const Size(320, 640));
      await tap(t, find.text('Service file'));
      await tap(t, submit);
      expect(find.text('Select a service file first'), findsOneWidget);
      await tap(t, find.byTooltip('Close'));
      expect(title, findsNothing);
      expect(controller.resolveCount, 0);
      expect(controller.applyCount, 0);
    },
  );

  testWidgets('double text and keyboard leave recipe actions reachable', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    controller.warnings = ['Confirm this recipe'];
    await openDialog(t, const Size(320, 640));
    await tap(t, instance);
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.pumpAndSettle();
    t.testTextInput.enterText('large-text');
    await t.pumpAndSettle();
    await tap(t, submit);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(controller.applyCount, 0);
    await tap(t, find.text('Continue'));
    expect(title, findsNothing);
    expect(controller.requestedName, 'large-text');
    expect(controller.applyCount, 1);
  });
}
