import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' show GetQueue;
import 'package:get_storage/get_storage.dart';

/// Initialize the default box once per suite and release it after all tests.
Future<Directory> setUpTestStorage(String prefix) async {
  final folder = await Directory.systemTemp.createTemp(prefix);
  final handles = <RandomAccessFile>[];
  final queue = _StorageQueue();
  addTearDown(() async {
    await queue.add<void>(() async {});
    for (final handle in handles) {
      await handle.close();
    }
    await folder.delete(recursive: true);
  });

  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder.path,
      );
  final storageFile = File(
    '${folder.path}${Platform.pathSeparator}GetStorage.gs',
  );
  await storageFile.writeAsString('{}');
  await IOOverrides.runZoned(
    () => GetStorage('GetStorage', folder.path).initStorage,
    createFile: (path) {
      if (path != storageFile.path) {
        throw StateError('Unexpected storage file: $path');
      }
      return _StorageFile(storageFile, handles.add);
    },
  );
  GetStorage().queue = queue;
  return folder;
}

// File I/O must finish even after a widget test's fake clock stops. Run the
// normal GetStorage queue in the suite's real async zone.
class _StorageQueue extends GetQueue {
  final _zone = Zone.current;

  @override
  Future<T> add<T>(Function job) => _zone.run(() => super.add<T>(job));
}

// GetStorage keeps its file open and exposes no dispose method. Track that
// handle so the fixture can close it before deleting its directory on Windows.
class _StorageFile implements File {
  _StorageFile(this.file, this.onOpen);

  final File file;
  final void Function(RandomAccessFile) onOpen;

  @override
  bool existsSync() => file.existsSync();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final handle = await file.open(mode: mode);
    onOpen(handle);
    return handle;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
