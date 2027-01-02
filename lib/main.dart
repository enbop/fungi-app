import 'package:flutter/material.dart';
import 'package:fungi_app/app/build_info.dart';
import 'package:fungi_app/app/controllers/fungi_controller.dart';
import 'package:fungi_app/app/desktop_window.dart';
import 'package:fungi_app/app/launch_at_login_manager.dart';
import 'package:fungi_app/app/routes/app_pages.dart';
import 'package:fungi_app/app/tray_manager.dart';
import 'package:fungi_app/ui/pages/theme/app_theme.dart';
import 'package:fungi_app/ui/utils/mobile_info.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:logging/logging.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'dart:io';

void main(List<String> args) async {
  Logger.root.level = Level.FINE;
  Logger.root.onRecord.listen((record) {
    debugPrint('${record.level.name}: ${record.time}: ${record.message}');
  });

  WidgetsFlutterBinding.ensureInitialized();

  await GetStorage.init();

  await initMobile();

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    final hideToTrayOnLaunchAtLogin =
        GetStorage().read(LaunchAtLoginManager.hideToTrayStorageKey) as bool? ??
        true;
    final launchToTrayOnStartup =
        await LaunchAtLoginManager.shouldLaunchToTrayOnStartup(
          args,
          hideToTrayOnLaunchAtLogin,
        );
    if (launchToTrayOnStartup) {
      GetStorage().write(FungiController.daemonDisabledStorageKey, false);
    }

    Get.put(AppTrayManager());

    WindowOptions windowOptions = WindowOptions(
      skipTaskbar: launchToTrayOnStartup && Platform.isWindows,
    );
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      await positionDesktopWindow();
      await windowManager.setPreventClose(true);

      if (launchToTrayOnStartup) {
        await AppTrayManager.instance.hideWindow();
        return;
      }

      await windowManager.show();
    });
  }

  Get.put(FungiController());
  runApp(const FungiApp());
}

class FungiApp extends GetView<FungiController> {
  const FungiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => GetMaterialApp(
        title: AppBuildInfo.appName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: controller.currentTheme.value.themeMode,
        initialRoute: AppPages.initial,
        getPages: AppPages.routes,
        navigatorObservers: [FlutterSmartDialog.observer],
        builder: FlutterSmartDialog.init(),
      ),
    );
  }
}
