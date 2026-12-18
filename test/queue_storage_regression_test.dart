import 'dart:convert';
import 'dart:io';

import 'package:connectivity_kit/connectivity_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => '$root/documents';

  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

QueuedTask _task(String id) => QueuedTask(
      id: id,
      type: 'x',
      payload: const {},
      maxAttempts: 3,
      createdAt: DateTime(2026),
    );

const _key = 'connectivity_kit.task_queue.v1';

String _encode(List<Object?> tasks) =>
    jsonEncode({'version': 1, 'tasks': tasks});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late GetStorageQueueStore store;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('connectivity_kit_storage');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    // طابور إصدار سابق في المستندات المشتركة.
    await Directory('${root.path}/documents').create();
    await File('${root.path}/documents/connectivity_kit.gs').writeAsString(
      jsonEncode({
        _key: _encode([_task('legacy').toJson()]),
      }),
    );
    store = await GetStorageQueueStore.create();
  });

  test('سطح المكتب: الحفظ في مجلد التطبيق مع نسخ الطابور السابق', () async {
    expect((await store.load()).single.id, 'legacy');
    await store.save([_task('new')]);
    expect(
      File('${root.path}/support/connectivity_kit.gs').readAsStringSync(),
      contains('new'),
    );
    expect(
      File('${root.path}/documents/connectivity_kit.gs').readAsStringSync(),
      contains('legacy'),
      reason: 'الأصل قد يخص تطبيقًا آخر',
    );
  }, testOn: 'mac-os || linux || windows');

  test('save يكتمل بعد الكتابة على القرص', () async {
    for (var i = 0; i < 5; i++) {
      await store.save([_task('durable-$i')]);
      expect(
        File('${root.path}/support/connectivity_kit.gs').readAsStringSync(),
        contains('durable-$i'),
      );
    }
  });

  test('سجل تالف لا يُسقط بقية المهام وتُحفظ نسخة منه', () async {
    final box = GetStorage('connectivity_kit');
    final raw = _encode([
      _task('a').toJson(),
      {..._task('b').toJson(), 'id': 5},
      'ليس سجلًا',
      _task('c').toJson(),
    ]);
    await box.write(_key, raw);
    expect((await store.load()).map((t) => t.id), ['a', 'c']);
    expect(box.read<String>('$_key.corrupt'), raw);
  });
}
