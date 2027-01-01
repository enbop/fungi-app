import 'package:flutter/material.dart';
import 'package:fungi_app/app/controllers/log_viewer_controller.dart';
import 'package:get/get.dart';

import 'settings_logs.dart';

class LogViewerDialog extends StatelessWidget {
  final String logsDirPath;
  final String controllerTag;

  const LogViewerDialog({
    super.key,
    required this.logsDirPath,
    required this.controllerTag,
  });

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<LogViewerController>(tag: controllerTag);
    return Obx(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted ||
            controller.isClosed ||
            !controller.scrollController.hasClients) {
          return;
        }
        controller.scrollController.jumpTo(
          controller.scrollController.position.maxScrollExtent,
        );
      });
      return SettingsLogs(
        logsDirPath: logsDirPath,
        currentFile: controller.currentLogFilePath.value,
        content: controller.content.value,
        error: controller.error.value,
        scrollController: controller.scrollController,
        onRefresh: controller.refreshLog,
      );
    });
  }
}
