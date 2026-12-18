import 'dart:async';
import 'dart:io';

import 'package:connectivity_kit/connectivity_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' show GetQueue;
import 'package:get_storage/get_storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FailingPathProvider extends PathProviderPlatform {
  _FailingPathProvider(this.path);

  String? path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// يحاكي `GetStorage.write`: تعود قبل الكتابة وتترك خطأها بلا معالج.
class _FailingBox extends Fake implements GetStorage {
  @override
  GetQueue queue = GetQueue();

  @override
  Future<void> write(String key, dynamic value) async {
    scheduleMicrotask(
      () => queue.add<void>(
        () async => throw const FileSystemException('القرص ممتلئ'),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('تعذّر إنشاء ملف التخزين يظهر في create', () async {
    // ملف مكان المجلد: لا يمكن إنشاء الطابور داخله.
    final blocker = File(
      '${(await Directory.systemTemp.createTemp()).path}/file',
    )..writeAsStringSync('');
    PathProviderPlatform.instance = _FailingPathProvider(blocker.path);
    await expectLater(GetStorageQueueStore.create(), throwsA(anything));
  });

  test('فشل الكتابة على القرص يصل إلى من استدعى save', () async {
    final store = GetStorageQueueStore(_FailingBox());
    await expectLater(store.save([]), throwsA(isA<FileSystemException>()));
  });
}
