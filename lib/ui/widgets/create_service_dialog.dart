import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/models/service_apply_result.dart';
import 'package:fungi_app/src/grpc/generated/fungi_daemon.pb.dart';
import 'package:get/get.dart';

import 'service_apply_form.dart';

String _deviceLabel(DeviceInfo peer) {
  if (peer.name.isNotEmpty) return peer.name;
  if (peer.hostname.isNotEmpty) return peer.hostname;
  return peer.peerId;
}

String _runtime(RecipeSummary recipe) => switch (recipe.runtime) {
  RecipeRuntimeKind.RECIPE_RUNTIME_KIND_WASMTIME => 'Wasmtime',
  RecipeRuntimeKind.RECIPE_RUNTIME_KIND_TCP => 'TCP',
  _ => 'Unknown',
};

List<String> _details(RecipeDetail detail) {
  final summary = detail.summary;
  return [
    if (summary.description.isNotEmpty) summary.description,
    if (detail.hasSummary()) 'Runtime: ${_runtime(summary)}',
    if (summary.releaseVersion.isNotEmpty) 'Release: ${summary.releaseVersion}',
    if (summary.stability.isNotEmpty) 'Stability: ${summary.stability}',
    if (detail.tags.isNotEmpty) 'Tags: ${detail.tags.join(', ')}',
    if (detail.homepage.isNotEmpty) 'Homepage: ${detail.homepage}',
  ];
}

Future<void> showCreateServiceDialog(
  BuildContext context, {
  DeviceInfo? initialPeer,
}) {
  final controller = Get.find<FungiController>();
  final peers = initialPeer == null
      ? controller.addressBook.toList()
      : [initialPeer];
  final session = controller.sessionKey;
  const changed = ServiceApplyResult.failed(
    'Daemon changed. Reopen Apply Service.',
  );
  return ServiceApplyForm(
    initialPeer: initialPeer?.peerId,
    targets: [
      for (final peer in peers)
        (id: peer.peerId, label: _deviceLabel(peer), available: true),
    ],
    pickFile: () async {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['md', 'markdown'],
        lockParentWindow: true,
      );
      return result?.files.single.path;
    },
    recipes: (refresh) async => [
      for (final r in await controller.listServiceRecipes(refresh: refresh))
        (id: r.id, label: '${r.name} (${_runtime(r)})'),
    ],
    details: (id, refresh) async => _details(
      await controller.getServiceRecipeDetail(recipeId: id, refresh: refresh),
    ),
    submit: (request, review) async {
      if (session != controller.sessionKey) return changed;
      final peer = request.peer;
      final start = request.start;
      try {
        if (request.recipe case final id?) {
          final resolved = await controller.resolveServiceRecipe(
            recipeId: id,
            serviceName: request.name.isEmpty ? null : request.name,
            peerId: peer,
          );
          if (session != controller.sessionKey) return changed;
          if (!await review(resolved.warnings)) return null;
          if (session != controller.sessionKey) return changed;
          return peer == null
              ? await controller.createLocalServiceFromResolvedRecipe(
                  resolved,
                  startAfterApply: start,
                )
              : await controller.createRemoteServiceFromResolvedRecipe(
                  peerId: peer,
                  resolved: resolved,
                  startAfterApply: start,
                );
        }
        return peer == null
            ? await controller.pullLocalServiceFromPath(
                request.path,
                startAfterApply: start,
              )
            : await controller.pullRemoteServiceFromPath(
                peerId: peer,
                manifestPath: request.path,
                startAfterApply: start,
              );
      } catch (error) {
        return ServiceApplyResult.failed(remoteDeviceErrorMessage(error));
      }
    },
  ).show(context);
}
