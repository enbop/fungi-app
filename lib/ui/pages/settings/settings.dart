import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fungi_app/app/build_info.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/controllers/log_viewer_controller.dart';
import 'package:fungi_app/ui/pages/home/directory_devices.dart';
import 'package:fungi_app/ui/widgets/workspace_clipboard.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'log_viewer_dialog.dart';
import 'relay_settings_dialog.dart';
import 'settings_view.dart';

class Settings extends GetView<FungiController> {
  const Settings({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => SettingsView(
        themeMode: controller.currentTheme.value.themeMode,
        onTheme: (mode) => controller.changeTheme(
          ThemeOption.values.firstWhere((value) => value.themeMode == mode),
        ),
        version: controller.appBuildVersion.value,
        versionDetails: controller.versionDetails,
        configFilePath: controller.configFilePath.value,
        logDirPath: controller.logDirPath.value,
        sessionLabel: controller.daemonLifecycleLabel,
        sessionSummary: controller.daemonSessionSummary,
        onDisconnect: controller.canDisconnectDaemonSession
            ? controller.disconnectDaemonSession
            : null,
        onStop: controller.canStopDaemon ? controller.stopDaemon : null,
        onCopy: (source, text, message) => WorkspaceClipboard.begin().write(
          source,
          text,
          message,
          feedback: (result) => SmartDialog.showToast(result),
        ),
        onDocumentation: controller.openDocumentation,
        onLogs: () => _showLogs(context),
        onTrust: () => DirectoryDevices(controller).showTrustList(context),
        onRelay: () async {
          await controller.openRelaySettingsDialog();
          if (context.mounted) await showRelaySettingsDialog(context);
        },
        desktopOptions: _supportsDesktopLaunchAtLogin
            ? _desktopOptions()
            : const [],
        onResetNotice: kDebugMode
            ? controller.resetStartupPrivacyNoticeForDebug
            : null,
      ),
    );
  }

  Future<void> _showLogs(BuildContext context) async {
    final tag = UniqueKey().toString();
    final path = controller.logDirPath.value;
    Get.put(LogViewerController(logsDirPath: path), tag: tag);
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => LogViewerDialog(logsDirPath: path, controllerTag: tag),
      );
    } finally {
      if (Get.isRegistered<LogViewerController>(tag: tag)) {
        Get.delete<LogViewerController>(tag: tag, force: true);
      }
    }
  }

  List<Widget> _desktopOptions() {
    final enabled =
        controller.launchAtLoginSupported.value &&
        !controller.launchAtLoginLoading.value;
    return [
      SwitchListTile(
        secondary: const Icon(Icons.power_settings_new, size: 22),
        title: const Text('Launch at login'),
        subtitle: Text(_launchAtLoginDescription),
        value: controller.launchAtLoginEnabled.value,
        onChanged: enabled ? controller.setLaunchAtLoginEnabled : null,
      ),
      if (controller.launchAtLoginEnabled.value)
        SwitchListTile(
          secondary: const Icon(Icons.visibility_off, size: 22),
          title: const Text('Hide app after launch at login'),
          subtitle: const Text(
            'Start in the tray after login instead of keeping the main window open.',
          ),
          value: controller.launchAtLoginHideToTray.value,
          onChanged: enabled ? controller.setLaunchAtLoginHideToTray : null,
        ),
    ];
  }

  bool get _supportsDesktopLaunchAtLogin =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows;

  String get _launchAtLoginDescription {
    if (controller.launchAtLoginLoading.value) {
      return 'Checking startup preference...';
    }

    if (!controller.launchAtLoginSupported.value) {
      return 'This platform does not currently support launch at login.';
    }

    if (controller.launchAtLoginRequiresApproval.value) {
      return 'Enabled, but macOS still needs approval in System Settings > General > Login Items.';
    }

    return 'Start ${AppBuildInfo.appName} automatically when you sign in.';
  }
}
