import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:get_storage/get_storage.dart';

import 'queue_directory_stub.dart'
    if (dart.library.io) 'queue_directory_io.dart';
import 'queue_store.dart';
import 'queued_task.dart';

/// تنفيذ [QueueStore] الافتراضي: يخزّن الطابور كاملًا كسلسلة JSON
/// بمفتاح واحد داخل حاوية `get_storage` مخصّصة للحزمة.
///
/// هذا التخزين غير مشفّر على معظم المنصات؛ للتطبيقات ذات الحمولات
/// الحساسة، حقّن مخزنًا مخصصًا يحقق [QueueStore] (مثل تغليف
/// flutter_secure_storage أو قاعدة بيانات مشفّرة).
class GetStorageQueueStore implements QueueStore {
  GetStorageQueueStore(GetStorage box) : _box = box;

  /// ينشئ المخزن بعد تهيئة حاوية get_storage المخصّصة للحزمة.
  ///
  /// الحاوية المعزولة تُبقي بيانات الطابور بمنأى عن الحاوية
  /// الافتراضية للتطبيق (تنجو من `erase()` عند تسجيل الخروج مثلًا).
  static Future<GetStorageQueueStore> create() async {
    WidgetsFlutterBinding.ensureInitialized();
    final directory = await resolveQueueDirectory(_container);
    final box = GetStorage(_container, directory);
    await box.initStorage;
    return GetStorageQueueStore(box);
  }

  /// اسم حاوية التخزين المعزولة عن حاويات التطبيق المستضيف.
  static const String _container = 'connectivity_kit';

  /// مفتاح التخزين؛ اللاحقة v1 تمهّد لترقية الصيغة مستقبلًا.
  static const String _key = 'connectivity_kit.task_queue.v1';

  /// نسخة من آخر بيانات تعذّر تحليلها، للتشخيص قبل أن يستبدلها الحفظ التالي.
  static const String _corruptKey = '$_key.corrupt';

  final GetStorage _box;

  @override
  Future<List<QueuedTask>> load() async {
    final raw = _box.read<dynamic>(_key);
    if (raw == null) return [];
    if (raw is! String || raw.isEmpty) return [];

    final List<dynamic> records;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      records = decoded['tasks'] as List<dynamic>? ?? const <dynamic>[];
    } on Object catch (e) {
      debugPrint('TaskQueueStore: تعذّر تحليل الطابور المحفوظ — يُهمل: $e');
      _box.writeInMemory(_corruptKey, raw);
      return [];
    }

    // كل سجل يُحلَّل وحده: سجل تالف لا يُسقط بقية المهام.
    final tasks = <QueuedTask>[];
    for (final record in records) {
      final task = _parseRecord(record);
      if (task != null) tasks.add(task);
    }
    if (tasks.length < records.length) {
      debugPrint(
        'TaskQueueStore: أُهمل ${records.length - tasks.length} سجل تالف',
      );
      _box.writeInMemory(_corruptKey, raw);
    }
    return tasks;
  }

  QueuedTask? _parseRecord(Object? record) {
    if (record is! Map<String, dynamic>) return null;
    try {
      final task = QueuedTask.fromJson(record);
      return task.id.isEmpty || task.type.isEmpty ? null : task;
    } on Object {
      return null;
    }
  }

  /// يكتمل بعد الكتابة الفعلية على القرص ويرمي إن فشلت.
  ///
  /// `GetStorage.write` تعود قبل الكتابة وتترك خطأها بلا معالج. لذلك ننتظر
  /// دورنا في طابور كتابتها، ونلتقط خطأها من منطقة (Zone) تخصّنا.
  @override
  Future<void> save(List<QueuedTask> tasks) {
    final encoded = jsonEncode(<String, dynamic>{
      'version': 1,
      'tasks': tasks.map((task) => task.toJson()).toList(),
    });
    final written = Completer<void>();
    runZonedGuarded(
      () async {
        await _box.write(_key, encoded);
        await _box.queue.add<void>(() async {});
        if (!written.isCompleted) written.complete();
      },
      (error, stackTrace) {
        if (!written.isCompleted) written.completeError(error, stackTrace);
      },
    );
    return written.future;
  }
}
