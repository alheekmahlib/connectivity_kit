import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../connection_service.dart';
import '../connectivity_status.dart';
import 'get_storage_queue_store.dart';
import 'memory_queue_store.dart';
import 'network_error_stub.dart' if (dart.library.io) 'network_error_io.dart';
import 'queued_task.dart';
import 'queue_store.dart';
import 'task_handler.dart';

/// إعدادات [TaskQueueService].
class TaskQueueOptions {
  const TaskQueueOptions({
    /// الحد الأقصى لمحاولات تنفيذ المهمة قبل اعتبارها فاشلة نهائيًا.
    this.maxAttempts = 3,

    /// تأخير أول إعادة محاولة بعد الفشل.
    this.initialRetryDelay = const Duration(seconds: 5),

    /// معامل التضاعف بين محاولات إعادة المحاولة المتتالية.
    this.retryDelayFactor = 2,

    /// سقف تأخير إعادة المحاولة مهما تضاعف.
    this.maxRetryDelay = const Duration(seconds: 60),

    /// مهلة تنفيذ المهمة الواحدة؛ تجاوزها يُحسب فشلًا للمحاولة — ضروري
    /// لأن الطابور تسلسلي ومهمة معلّقة إلى الأبد تحجب من بعدها.
    ///
    /// Dart لا يلغي عملًا جاريًا: المعالج المتأخر يكمل في الخلفية. لا تُعاد
    /// المهمة حتى ينتهي أو يمر ضعفا المهلة، ونجاحه المتأخر يُحسب نجاحًا.
    this.taskTimeout = const Duration(seconds: 30),

    /// مصنّف اختياري لأخطاء الشبكة الخاصة بالتطبيق (مثل
    /// `DioExceptionType.connectionError`)؛ ما يعيد له true لا يُحسب من رصيد
    /// المحاولات.
    this.isNetworkError,
  });

  final int maxAttempts;
  final Duration initialRetryDelay;
  final int retryDelayFactor;
  final Duration maxRetryDelay;
  final Duration taskTimeout;
  final bool Function(Object error)? isNetworkError;
}

/// حدث يُبثّ من [TaskQueueService.events] عن دورة حياة الطابور.
sealed class QueueEvent {
  const QueueEvent();
}

/// حدث يخصّ مهمة بعينها.
sealed class QueueTaskEvent extends QueueEvent {
  const QueueTaskEvent(this.task);

  /// المهمة التي يتعلق بها الحدث.
  final QueuedTask task;
}

/// أُضيفت مهمة إلى الطابور (جديدة أو حلّت محلّ سابقة بنفس groupId).
class QueueTaskEnqueued extends QueueTaskEvent {
  const QueueTaskEnqueued(super.task);
}

/// نجح تنفيذ المهمة وأُزيلت من الطابور.
class QueueTaskSucceeded extends QueueTaskEvent {
  const QueueTaskSucceeded(super.task);
}

/// فشلت محاولة وبقي للمهمة رصيد؛ أُعيدت جدولتها بتأخير تصاعدي.
class QueueTaskRetrying extends QueueTaskEvent {
  const QueueTaskRetrying(super.task,
      {required this.attempt,
      required this.error,
      this.isNetworkFailure = false});

  /// رقم المحاولة الفاشلة (يبدأ من 1).
  final int attempt;

  /// الخطأ الذي أفشل المحاولة.
  final Object error;

  /// هل الفشل سببه غياب الشبكة؟ محاولة كهذه لا تُحسب من رصيد المهمة.
  final bool isNetworkFailure;
}

/// نفدت محاولات المهمة وحُدِّدت فاشلة نهائيًا (تبقى محفوظة).
class QueueTaskFailedPermanently extends QueueTaskEvent {
  const QueueTaskFailedPermanently(super.task, {required this.error});

  /// خطأ المحاولة الأخيرة.
  final Object error;
}

/// توقفت حلقة التنفيذ (فرغ الطابور أو انقطع الاتصال)؛ مناسب لتحديث
/// مؤشرات الواجهة مثل isDraining.
class QueueDrained extends QueueEvent {
  const QueueDrained();
}

/// تنفيذ تجاوز مهلته وما زال يعمل في الخلفية.
class _LateRun {
  _LateRun(this.retryAllowedAt);

  /// بعد هذا الوقت تُعاد المهمة ولو لم ينتهِ التنفيذ القديم.
  final DateTime retryAllowedAt;
}

/// خدمة طابور الأعمال دون اتصال: المهام التي تحتاج إنترنت تُضاف إلى
/// طابور محفوظ على القرص وتُنفَّذ تسلسليًا بترتيب إضافتها عند توفر
/// الاتصال، مع إعادة محاولة محدودة وتأخير تصاعدي — دون تدخل المستخدم.
///
/// الفشل بسبب غياب الشبكة لا يُحسب من رصيد المحاولات: تنتظر المهمة عودة
/// الاتصال مهما طال الانقطاع. يُعرف ذلك من [ConnectionService] (وهو أدق مع
/// فحص الوصول) ومن [TaskOfflineException] و[TaskQueueOptions.isNetworkError].
///
/// يجب تسجيل المعالجات (registerHandler) ثم استدعاء [init] مع await قبل
/// أي استخدام آخر، و[dispose] عند عدم الحاجة. استدعاء [dispose] قبل
/// [init] آمن.
class TaskQueueService {
  TaskQueueService({
    TaskQueueOptions options = const TaskQueueOptions(),
    ConnectionService? connectionService,
    QueueStore? store,
  })  : _options = options,
        _connectionService = connectionService ?? _findRegisteredService(),
        _store = store;

  static ConnectionService _findRegisteredService() {
    if (Get.isRegistered<ConnectionService>()) {
      return Get.find<ConnectionService>();
    }
    throw StateError(
      'ConnectionService غير مسجّل في GetX.\n'
      'سجّله أولاً: Get.put(service, permanent: true)\n'
      'أو مرّره مباشرة: TaskQueueService(connectionService: service)',
    );
  }

  final TaskQueueOptions _options;
  final ConnectionService _connectionService;
  QueueStore? _store;

  final StreamController<QueueEvent> _eventsController =
      StreamController<QueueEvent>.broadcast();

  /// بث أحداث دورة حياة الطابور.
  Stream<QueueEvent> get events => _eventsController.stream;

  final StreamController<void> _changesController =
      StreamController<void>.broadcast();

  /// إشعار بكل تغيّر في المهام أو في [isDraining]، ومنه ما لا حدث له في
  /// [events] كالإزالة اليدوية وبدء التنفيذ.
  Stream<void> get changes => _changesController.stream;

  final Map<String, QueuedTaskHandler> _handlers = {};

  List<QueuedTask> _tasks = [];

  StreamSubscription<ConnectivityStatus>? _statusSubscription;
  Completer<void>? _wakeCompleter;
  String? _runningTaskId;
  bool _draining = false;
  bool _isDisposed = false;

  Future<void>? _initFuture;

  /// اكتملت التهيئة وصارت [_tasks] معتمدة؛ لا حفظ قبلها.
  bool _isReady = false;

  /// قُرئ المخزن بنجاح؛ قبل ذلك لا يُكتب فوقه كي لا تضيع مهامه.
  bool _isStoreLoaded = false;

  bool _isSaving = false;
  Future<void>? _activeSave;
  Future<void>? _queuedSave;

  /// سقف انتظار حفظ واحد: مخزن عالق لا يجوز أن يوقف الطابور.
  static const Duration _saveTimeout = Duration(seconds: 10);

  /// تنفيذات متأخرة بمفتاح [_exclusionKey].
  final Map<String, _LateRun> _lateRuns = {};

  /// مهام نجح تنفيذها المتأخر أثناء محاولة أحدث لها.
  final Set<String> _lateSuccesses = {};

  /// عدد مرات الفشل المتتالية بسبب الشبكة لكل مهمة، لحساب التأخير فقط.
  final Map<String, int> _networkFailures = {};

  /// عدّاد أحادي لتوليد معرفات فريدة داخل هذا الـ isolate.
  static int _idCounter = 0;

  /// مصنع المخزن الافتراضي؛ قابل للاستبدال في الاختبارات لمحاكاة فشل
  /// الإنشاء (كانقطاع قناة المنصة على بعض الأجهزة).
  @visibleForTesting
  static Future<QueueStore> Function() defaultStoreFactory =
      GetStorageQueueStore.create;

  /// المهام المعلّقة بترتيب إضافتها.
  List<QueuedTask> get pendingTasks => List.unmodifiable(
        _tasks.where((task) => task.status == TaskStatus.pending),
      );

  /// المهام الفاشلة نهائيًا.
  List<QueuedTask> get failedTasks => List.unmodifiable(
        _tasks.where((task) => task.status == TaskStatus.failed),
      );

  /// عدد المهام المعلّقة.
  int get pendingCount =>
      _tasks.where((task) => task.status == TaskStatus.pending).length;

  /// عدد المهام الفاشلة نهائيًا.
  int get failedCount =>
      _tasks.where((task) => task.status == TaskStatus.failed).length;

  /// هل حلقة التنفيذ تعمل الآن؟
  bool get isDraining => _draining;

  /// تسجيل معالج لنوع مهام؛ يُفضَّل قبل [init] حتى لا تفشل مهمة محمَّلة
  /// من قرص سابق لمجرد تأخر التسجيل. إعادة التسجيل لنوع تستبدل المعالج.
  void registerHandler(String type, TaskHandler handler) =>
      registerTaskHandler(type, (task) => handler(task.payload));

  /// مثل [registerHandler] لكن المعالج يستلم المهمة كاملة، وفيها `task.id`
  /// لمنع التكرار في الخادم.
  void registerTaskHandler(String type, QueuedTaskHandler handler) {
    if (_isDisposed) return;
    _handlers[type] = handler;
  }

  /// التهيئة — يجب استدعاؤها مع await قبل استخدام الطابور.
  /// الاستدعاء المتكرر آمن وينتظر التهيئة الجارية نفسها.
  Future<void> init() =>
      _isDisposed ? Future<void>.value() : _initFuture ??= _initialize();

  Future<void> _initialize() async {
    final store = _store ??= await _createDefaultStore();
    var loaded = <QueuedTask>[];
    try {
      loaded = await store.load();
      _isStoreLoaded = true;
    } on Object catch (e) {
      debugPrint('TaskQueue: فشل تحميل الطابور المحفوظ — يُعاد لاحقًا: $e');
    }
    if (_isDisposed) return;

    _tasks = List.of(loaded);
    _isReady = true;
    _notifyChanged();
    _statusSubscription =
        _connectionService.connectionStream.listen(_onStatusChanged);
    _scheduleDrain();
  }

  /// ينشئ المخزن الافتراضي، وإن فشل إنشاؤه هبط إلى مخزن في الذاكرة —
  /// فشل التخزين لا يجوز أن يجهض init كلها فيعلّق إقلاع التطبيق المضيف.
  Future<QueueStore> _createDefaultStore() async {
    try {
      return await defaultStoreFactory();
    } on Object catch (e) {
      debugPrint(
        'TaskQueue: فشل إنشاء مخزن القرص — الطابور يعمل في الذاكرة لهذه '
        'الجلسة: $e',
      );
      return MemoryQueueStore();
    }
  }

  /// إضافة مهمة إلى الطابور؛ إن كان هناك اتصال بدأ تنفيذها فورًا بالترتيب،
  /// وإلا بقيت معلّقة حتى عودة الاتصال. مهمة بنفس [groupId] لمهمة سابقة
  /// معلّقة أو فاشلة تحلّ محلّها (الأحدث تفوز).
  ///
  /// تُحفظ نسخة من [payload] كما يعيدها JSON. يرمي [ArgumentError] إن لم تكن
  /// قابلة للتسلسل (كاحتوائها على DateTime)، ولا تُضاف المهمة.
  Future<QueuedTask> enqueue({
    required String type,
    required Map<String, dynamic> payload,
    String? groupId,
  }) async {
    await _ensureUsable();
    final storedPayload = _copyPayload(payload);
    if (groupId != null) {
      _tasks.removeWhere((task) => task.groupId == groupId);
    }
    final task = QueuedTask(
      id: _newTaskId(),
      type: type,
      payload: storedPayload,
      groupId: groupId,
      maxAttempts: _options.maxAttempts,
      createdAt: DateTime.now(),
    );
    _tasks.add(task);
    await _persist();
    _emit(QueueTaskEnqueued(task));
    _scheduleDrain();
    return task;
  }

  /// إزالة مهمة من الطابور بمعرّفها؛ المهمة قيد التنفيذ الآن غير قابلة
  /// للإزالة (يعيد false).
  Future<bool> removeTask(String id) async {
    await _ensureUsable();
    if (id == _runningTaskId) return false;
    final before = _tasks.length;
    _tasks.removeWhere((task) => task.id == id);
    if (_tasks.length == before) return false;
    await _persist();
    return true;
  }

  /// إعادة جدولة مهمة فاشلة نهائيًا: تُصفَّر محاولاتها وتُلحق بآخر الطابور
  /// كمعلّقة جديدة. يعيد false إن لم توجد مهمة فاشلة بهذا المعرّف، أو وُجدت
  /// معلّقة أحدث بنفس groupId فتُحذف الفاشلة بدل إرسال بيانات قديمة بعدها.
  Future<bool> retryTask(String id) async {
    await _ensureUsable();
    final index = _tasks.indexWhere(
      (task) => task.id == id && task.status == TaskStatus.failed,
    );
    if (index == -1) return false;
    final old = _tasks.removeAt(index);
    final isSuperseded = old.groupId != null &&
        _tasks.any(
          (task) =>
              task.groupId == old.groupId && task.status == TaskStatus.pending,
        );
    if (isSuperseded) {
      await _persist();
      return false;
    }
    _tasks.add(
      QueuedTask(
        id: old.id,
        type: old.type,
        payload: old.payload,
        groupId: old.groupId,
        maxAttempts: old.maxAttempts,
        createdAt: old.createdAt,
      ),
    );
    await _persist();
    _scheduleDrain();
    return true;
  }

  /// حذف كل المهام الفاشلة نهائيًا؛ يعيد عدد المحذوفات.
  Future<int> clearFailed() async {
    await _ensureUsable();
    final before = _tasks.length;
    _tasks.removeWhere((task) => task.status == TaskStatus.failed);
    final removed = before - _tasks.length;
    if (removed > 0) await _persist();
    return removed;
  }

  /// إغلاق الاشتراك والبث وانتظار المهمة الجارية ثم الحفظ —
  /// آمن قبل init وبعد dispose.
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _statusSubscription?.cancel();
    _statusSubscription = null;
    _wake(); // أيقظ حلقة منتظرة لتلاحظ _isDisposed وتتوقف
    try {
      await _runningFuture;
    } on Object {
      // _executeAt لا يرمي أصلًا؛ حماية إضافية فقط.
    }
    if (_isReady) await _persist();
    await _eventsController.close();
    await _changesController.close();
  }

  Future<void>? _runningFuture;

  void _onStatusChanged(ConnectivityStatus status) {
    // الانقطاع لا يُلغي مهمة جارية؛ الحلقة نفسها تتوقف قبل بدء مهمة جديدة.
    if (!status.isOnline) {
      _wake();
      return;
    }
    // تأجيل سببه غياب الشبكة ينتهي بعودتها.
    for (var i = 0; i < _tasks.length; i++) {
      if (_networkFailures.containsKey(_tasks[i].id)) {
        _tasks[i] = _tasks[i].copyWith(nextAttemptAt: null);
      }
    }
    _scheduleDrain();
  }

  /// يرمي إن كانت الخدمة غير صالحة، وينتظر تهيئة جارية إن وُجدت.
  Future<void> _ensureUsable() async {
    _throwIfDisposed();
    final initFuture = _initFuture;
    if (initFuture == null) {
      throw StateError(
        'TaskQueueService غير مهيأة.\n'
        'استدعِ await queue.init() قبل إضافة المهام أو التحكم بالطابور.',
      );
    }
    if (_isReady) return;
    await initFuture;
    _throwIfDisposed();
  }

  void _throwIfDisposed() {
    if (_isDisposed) {
      throw StateError(
          'TaskQueueService مُهملة (dispose) — أنشئ مثيلًا جديدًا.');
    }
  }

  /// نسخة مستقلة عبر JSON: تكشف ما لا يُحفظ قبل دخوله الطابور (حمولة واحدة
  /// غير صالحة تُفشل حفظ الطابور كله)، وتعزل المهمة عن تعديل الأصل لاحقًا.
  static Map<String, dynamic> _copyPayload(Map<String, dynamic> payload) {
    try {
      return jsonDecode(jsonEncode(payload)) as Map<String, dynamic>;
    } on JsonUnsupportedObjectError catch (error) {
      throw ArgumentError(
        'حمولة المهمة غير قابلة للتسلسل إلى JSON '
        '(${error.unsupportedObject.runtimeType}) — حوّلها إلى نص أو رقم أولًا.',
      );
    }
  }

  String _newTaskId() {
    final micros = DateTime.now().microsecondsSinceEpoch;
    return '$micros-${_idCounter++}';
  }

  /// بدء الحلقة إن كانت متوقفة، أو إيقاظ حلقة منتظرة لإعادة مسح الطابور.
  void _scheduleDrain() {
    if (_isDisposed || !_isReady) return;
    if (!_connectionService.currentStatus.isOnline) return;
    if (_draining) {
      _wake();
      return;
    }
    unawaited(_drainLoop());
  }

  void _wake() {
    final completer = _wakeCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  /// الحلقة التسلسلية: تنفّذ أول مهمة مؤهلة، وتتخطى المؤجلة بـ nextAttemptAt
  /// وتقف عند انقطاع الاتصال أو فراغ الطابور أو بعد إيقاظها أثناء انتظار.
  Future<void> _drainLoop() async {
    _draining = true;
    _notifyChanged();
    try {
      while (!_isDisposed) {
        if (!_connectionService.currentStatus.isOnline) break;

        final now = DateTime.now();
        var eligibleIndex = -1;
        for (var i = 0; i < _tasks.length; i++) {
          final task = _tasks[i];
          if (task.status != TaskStatus.pending) continue;
          final due = _dueAt(task);
          if (due == null || !due.isAfter(now)) {
            eligibleIndex = i;
            break;
          }
        }

        if (eligibleIndex == -1) {
          // لا مهمة مؤهلة الآن: انتظر أقرب تأجيل أو حدثًا يوقظنا.
          final earliest = _earliestRetryTime();
          if (earliest == null) break; // لا معلّقة مؤجّلة أصلًا → توقف
          var delay = earliest.difference(DateTime.now());
          if (delay < Duration.zero) delay = Duration.zero;
          await _park(delay);
          continue;
        }

        await _execute(_tasks[eligibleIndex]);
      }
    } finally {
      _draining = false;
      _notifyChanged();
      _emit(const QueueDrained());
    }
  }

  /// مفتاح منع التزامن: مهمة واحدة، أو مجموعة groupId كاملة حتى لا يصل
  /// تنفيذ قديم متأخر بعد نسخة أحدث من البيانات نفسها.
  static String _exclusionKey(QueuedTask task) =>
      task.groupId == null ? 'task:${task.id}' : 'group:${task.groupId}';

  /// أقرب وقت مسموح لتنفيذ المهمة، أو null للتنفيذ فورًا.
  DateTime? _dueAt(QueuedTask task) {
    final scheduled = task.nextAttemptAt;
    final lateRun = _lateRuns[_exclusionKey(task)]?.retryAllowedAt;
    if (scheduled == null || lateRun == null) return scheduled ?? lateRun;
    return lateRun.isAfter(scheduled) ? lateRun : scheduled;
  }

  DateTime? _earliestRetryTime() {
    DateTime? earliest;
    for (final task in _tasks) {
      if (task.status != TaskStatus.pending) continue;
      final due = _dueAt(task);
      if (due == null) return null;
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    return earliest;
  }

  /// انتظار قابل للإيقاظ: مؤقت للمدة أو إشارة من [_wake] أيّهما أولًا.
  Future<void> _park(Duration delay) {
    final completer = _wakeCompleter = Completer<void>();
    final timer = Timer(delay, _wake);
    return completer.future.whenComplete(timer.cancel);
  }

  Future<void> _execute(QueuedTask task) async {
    _runningTaskId = task.id;
    final run = _runHandler(task);
    _runningFuture = run;
    Object? error;
    var isNetworkFailure = false;
    try {
      await run;
    } on Object catch (caught) {
      error = caught;
      isNetworkFailure = await _isNetworkFailure(caught);
    } finally {
      _runningTaskId = null;
      _runningFuture = null;
    }

    if (error == null || _lateSuccesses.remove(task.id)) {
      await _complete(task);
    } else {
      await _reschedule(task, error, isNetworkFailure: isNetworkFailure);
    }
  }

  Future<void> _complete(QueuedTask task) async {
    _tasks.removeWhere((t) => t.id == task.id);
    _networkFailures.remove(task.id);
    await _persist();
    _emit(QueueTaskSucceeded(task));
  }

  Future<void> _reschedule(
    QueuedTask task,
    Object error, {
    required bool isNetworkFailure,
  }) async {
    final index = _tasks.indexWhere((t) => t.id == task.id);
    if (index == -1) {
      // حلّت محلها مهمة أحدث أثناء تنفيذها: لا إعادة ولا حدث.
      _networkFailures.remove(task.id);
      return;
    }

    final attempt = task.attempts + 1;
    final isFinal = !isNetworkFailure && attempt >= task.maxAttempts;
    final int backoffStep;
    if (isNetworkFailure) {
      backoffStep = (_networkFailures[task.id] ?? 0) + 1;
      _networkFailures[task.id] = backoffStep;
    } else {
      backoffStep = attempt;
      _networkFailures.remove(task.id);
    }

    final updated = task.copyWith(
      attempts: isNetworkFailure ? task.attempts : attempt,
      status: isFinal ? TaskStatus.failed : TaskStatus.pending,
      lastError: _formatError(error),
      nextAttemptAt:
          isFinal ? null : DateTime.now().add(_retryDelay(backoffStep)),
    );
    _tasks[index] = updated;
    await _persist();
    _emit(
      isFinal
          ? QueueTaskFailedPermanently(updated, error: error)
          : QueueTaskRetrying(
              updated,
              attempt: attempt,
              error: error,
              isNetworkFailure: isNetworkFailure,
            ),
    );
  }

  /// هل سبب الفشل غياب الشبكة؟ تغليف التطبيق للخطأ قد يخفي نوعه، فيُسأل
  /// مراقب الاتصال أيضًا.
  Future<bool> _isNetworkFailure(Object error) async {
    if (error is TaskOfflineException) return true;
    if (_options.isNetworkError?.call(error) ?? false) return true;
    if (_isDisposed) return false;
    if (!await _connectionService.checkNow()) return true;
    // ثبت الوصول للإنترنت، ففشل المقبس يخص الخادم نفسه ويُحسب محاولة.
    return !_connectionService.verifiesReachability && isSocketError(error);
  }

  Future<void> _runHandler(QueuedTask task) async {
    final handler = _handlers[task.type];
    if (handler == null) {
      // معالج غائب = فشل قابل للإعادة؛ يرحم تسجيل معالجات متأخر بعد init.
      throw StateError('لا يوجد معالج مسجَّل لنوع المهمة "${task.type}"');
    }
    final execution = handler(task);
    await execution.timeout(
      _options.taskTimeout,
      onTimeout: () {
        _trackLateRun(task, execution);
        throw TimeoutException('تجاوزت المهمة مهلتها', _options.taskTimeout);
      },
    );
  }

  void _trackLateRun(QueuedTask task, Future<void> execution) {
    final key = _exclusionKey(task);
    final lateRun = _LateRun(DateTime.now().add(_options.taskTimeout * 2));
    _lateRuns[key] = lateRun;

    void release() {
      if (identical(_lateRuns[key], lateRun)) _lateRuns.remove(key);
    }

    unawaited(
      execution.then<void>(
        (_) {
          release();
          return _onLateSuccess(task);
        },
        onError: (Object _) {
          release();
          _scheduleDrain();
        },
      ),
    );
  }

  Future<void> _onLateSuccess(QueuedTask task) async {
    if (_isDisposed) return;
    if (_runningTaskId == task.id) {
      _lateSuccesses.add(task.id);
      return;
    }
    if (_tasks.any((t) => t.id == task.id)) await _complete(task);
    _scheduleDrain();
  }

  /// تأخير إعادة المحاولة بعد المحاولة رقم [failedAttempt]: يبدأ من
  /// initialRetryDelay ويتضاعف بـ retryDelayFactor حتى maxRetryDelay.
  Duration _retryDelay(int failedAttempt) {
    var delay = _options.initialRetryDelay;
    for (var i = 1; i < failedAttempt; i++) {
      final doubled = delay * _options.retryDelayFactor;
      if (doubled > _options.maxRetryDelay) {
        return _options.maxRetryDelay;
      }
      delay = doubled;
    }
    return delay > _options.maxRetryDelay ? _options.maxRetryDelay : delay;
  }

  String _formatError(Object error) {
    final text = error.toString();
    return text.length > QueuedTask.maxErrorLength
        ? text.substring(0, QueuedTask.maxErrorLength)
        : text;
  }

  /// حفظ أحدث لقطة بعد اكتمال أي حفظ جارٍ؛ الطلبات المتزامنة تتشارك حفظًا
  /// واحدًا، فلا تستقر على القرص لقطة أقدم.
  Future<void> _persist() {
    _notifyChanged();
    final queued = _queuedSave;
    if (queued != null) return queued;
    final active = _activeSave;
    if (active == null) return _startSave();
    return _queuedSave = active.then((_) {
      _queuedSave = null;
      return _startSave();
    });
  }

  Future<void> _startSave() {
    _isSaving = true;
    final save = _saveNow();
    // قد ينتهي متزامنًا (مخزن يرمي فورًا) فلا يبقى حفظ جارٍ يُنتظر.
    if (_isSaving) _activeSave = save;
    return save;
  }

  Future<void> _saveNow() async {
    final store = _store!;
    try {
      if (!_isStoreLoaded) {
        _mergeStored(await store.load());
        _isStoreLoaded = true;
      }
      await store.save(List.of(_tasks)).timeout(_saveTimeout);
    } on Object catch (e) {
      debugPrint('TaskQueue: فشل حفظ الطابور — تستمر الجلسة في الذاكرة: $e');
    } finally {
      _isSaving = false;
      _activeSave = null;
    }
  }

  /// ضمّ مهام مخزن تأخر تحميله قبل مهام الجلسة، إلا ما حلّ محله أحدث منه.
  void _mergeStored(List<QueuedTask> stored) {
    final groups = _tasks.map((task) => task.groupId).nonNulls.toSet();
    _tasks.insertAll(
      0,
      stored.where((task) => !groups.contains(task.groupId)),
    );
    _notifyChanged();
    _scheduleDrain();
  }

  void _notifyChanged() {
    if (!_changesController.isClosed) _changesController.add(null);
  }

  void _emit(QueueEvent event) {
    if (!_eventsController.isClosed) _eventsController.add(event);
  }
}
