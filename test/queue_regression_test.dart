import 'dart:async';
import 'dart:io';

import 'package:connectivity_kit/connectivity_kit.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fakes.dart';
import 'task_queue_service_test.dart' show until;

Future<void> ms(int value) =>
    Future<void>.delayed(Duration(milliseconds: value));

const wifi = [ConnectivityResult.wifi];
const none = [ConnectivityResult.none];

QueuedTask task(
  String id, {
  TaskStatus status = TaskStatus.pending,
  String? groupId,
  Map<String, dynamic> payload = const {},
}) =>
    QueuedTask(
      id: id,
      type: 'x',
      payload: payload,
      maxAttempts: 3,
      createdAt: DateTime(2026),
      status: status,
      groupId: groupId,
    );

void main() {
  late FakeConnectivitySource source;
  late FakeQueueStore store;

  setUp(() {
    source = FakeConnectivitySource();
    store = FakeQueueStore();
  });

  tearDown(() => source.close());

  Future<TaskQueueService> create({
    bool online = true,
    ReachabilityProbe? probe,
    TaskQueueOptions options = const TaskQueueOptions(
      initialRetryDelay: Duration(milliseconds: 10),
    ),
  }) async {
    source.current = online ? wifi : none;
    final connection = ConnectionService(
      connectivitySource: source,
      reachabilityProbe: probe,
      options: const ConnectionOptions(disconnectDebounce: Duration.zero),
    );
    await connection.init();
    final queue = TaskQueueService(
      connectionService: connection,
      store: store,
      options: options,
    );
    addTearDown(() async {
      await queue.dispose();
      await connection.dispose();
    });
    return queue;
  }

  group('لا تضيع المهام المحفوظة', () {
    test('dispose قبل init لا يمسح المخزن', () async {
      store.saved = [task('a'), task('b')];
      final queue = await create(online: false);
      await queue.dispose();
      expect(store.saved, hasLength(2));
    });

    test('dispose أثناء init لا يمسح المخزن', () async {
      store
        ..saved = [task('a')]
        ..loadDelay = const Duration(milliseconds: 20);
      final queue = await create(online: false);
      final init = queue.init();
      await queue.dispose();
      await init;
      expect(store.saved, hasLength(1));
    });

    test('الإضافة أثناء init تنتظر التحميل', () async {
      store
        ..saved = [task('a'), task('b')]
        ..loadDelay = const Duration(milliseconds: 20);
      final queue = await create(online: false);
      final init = queue.init();
      final added = await queue.enqueue(type: 'x', payload: {});
      await init;
      expect(queue.pendingTasks.map((t) => t.id), ['a', 'b', added.id]);
      expect(store.saved, hasLength(3));
    });

    test('تعذّر التحميل مؤقتًا لا يستبدل المخزن ثم تُضم مهامه', () async {
      store
        ..saved = [task('a'), task('old', groupId: 'g')]
        ..failOnLoad = true;
      final queue = await create(online: false);
      await queue.init();
      final first = await queue.enqueue(type: 'x', payload: {}, groupId: 'g');
      expect(store.saved, hasLength(2));

      store.failOnLoad = false;
      final second = await queue.enqueue(type: 'x', payload: {});
      expect(store.saved.map((t) => t.id), ['a', first.id, second.id]);
      expect(queue.pendingCount, 3);
    });

    test('حمولة غير قابلة للتسلسل تُرفض ولا تمس البقية', () async {
      final queue = await create(online: false);
      await queue.init();
      await queue.enqueue(type: 'x', payload: {'v': 1}, groupId: 'g');
      await expectLater(
        queue.enqueue(
          type: 'x',
          payload: {'at': DateTime(2026)},
          groupId: 'g',
        ),
        throwsArgumentError,
      );
      expect(queue.pendingTasks.single.payload, {'v': 1});
      expect(store.saved, hasLength(1));
    });

    test('تعديل الحمولة الأصلية بعد الإضافة لا يغيّر المهمة', () async {
      final queue = await create(online: false);
      await queue.init();
      final payload = {
        'tags': ['a'],
      };
      await queue.enqueue(type: 'x', payload: payload);
      payload['tags']!.add('b');
      expect(queue.pendingTasks.single.payload['tags'], ['a']);
    });

    test('حفظ أبطأ لا يستقر بعد حفظ أحدث', () async {
      store.saveDelay = (i) => Duration(milliseconds: i == 0 ? 40 : 2);
      final queue = await create(online: false);
      await queue.init();
      final first = queue.enqueue(type: 'x', payload: {});
      await ms(5); // الحفظ الأول جارٍ
      await Future.wait([
        first,
        for (var i = 0; i < 3; i++) queue.enqueue(type: 'x', payload: {}),
      ]);
      expect(store.saved, hasLength(4));
      expect(store.saveCount, 2, reason: 'الطلبات المتزامنة تُدمج');
    });
  });

  group('غياب الشبكة لا يستهلك المحاولات', () {
    test('SocketException دون فحص وصول', () async {
      final queue = await create();
      var reachable = false;
      var calls = 0;
      queue.registerHandler('x', (_) async {
        calls++;
        if (!reachable) throw const SocketException('no route');
      });
      final retries = <QueueTaskRetrying>[];
      queue.events.listen((e) {
        if (e is QueueTaskRetrying) retries.add(e);
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => calls > 4);
      expect(queue.failedCount, 0);
      expect(queue.pendingTasks.single.attempts, 0);
      expect(retries.first.isNetworkFailure, isTrue);

      reachable = true;
      await until(() => queue.pendingCount == 0);
      expect(queue.failedCount, 0);
    });

    test('خطأ مغلَّف يُكشف بسؤال مراقب الاتصال', () async {
      final probe = FakeReachabilityProbe(reachable: false);
      final queue = await create(probe: probe);
      var calls = 0;
      queue.registerHandler('x', (_) async {
        calls++;
        throw Exception('رسالة عامة من طبقة الشبكة');
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => calls > 0);
      await ms(20);
      expect(queue.pendingTasks.single.attempts, 0);
    });

    test('خادم متوقف والإنترنت سليم: تُحسب المحاولات', () async {
      final queue = await create(probe: FakeReachabilityProbe());
      queue.registerHandler(
        'x',
        (_) async => throw const SocketException('connection refused'),
      );
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => queue.failedCount == 1);
    });

    test('المصنّف المخصص وTaskOfflineException', () async {
      final queue = await create(
        options: TaskQueueOptions(
          maxAttempts: 1,
          initialRetryDelay: const Duration(milliseconds: 10),
          isNetworkError: (error) => error is FormatException,
        ),
      );
      final errors = <Object>[
        const FormatException(),
        const TaskOfflineException('dio'),
      ];
      queue.registerHandler('x', (_) async {
        if (errors.isNotEmpty) throw errors.removeAt(0);
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => queue.pendingCount == 0);
      expect(queue.failedCount, 0);
      expect(errors, isEmpty);
    });

    test('عودة الاتصال تنهي تأجيل الشبكة فورًا', () async {
      final queue = await create(
        options: const TaskQueueOptions(initialRetryDelay: Duration(hours: 1)),
      );
      var calls = 0;
      queue.registerHandler('x', (_) async {
        if (++calls == 1) throw const TaskOfflineException();
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => calls == 1);
      source.emit(none);
      await ms(10);
      expect(queue.isDraining, isFalse);
      source.emit(wifi);
      await until(() => queue.pendingCount == 0);
    });
  });

  group('تجاوز المهلة', () {
    const options = TaskQueueOptions(
      taskTimeout: Duration(milliseconds: 40),
      initialRetryDelay: Duration(milliseconds: 5),
    );

    test('لا تنفيذ مكرر، والنجاح المتأخر نجاح', () async {
      final queue = await create(options: options);
      var active = 0;
      var maxActive = 0;
      var sends = 0;
      queue.registerHandler('x', (_) async {
        active++;
        if (active > maxActive) maxActive = active;
        await ms(80);
        active--;
        sends++;
      });
      final succeeded = <String>[];
      queue.events.listen((e) {
        if (e is QueueTaskSucceeded) succeeded.add(e.task.id);
      });
      await queue.init();
      final added = await queue.enqueue(type: 'x', payload: {});
      await ms(250);
      expect((sends, maxActive), (1, 1));
      expect(succeeded, [added.id]);
      expect(queue.pendingCount + queue.failedCount, 0);
      expect(store.saved, isEmpty);
    });

    test('لا تحجب المهام الأخرى، وتحجب مجموعتها', () async {
      final queue = await create(options: options);
      final finished = <Object?>[];
      queue.registerHandler('x', (payload) async {
        await ms(payload['ms'] as int);
        finished.add(payload['n']);
      });
      await queue.init();
      await queue.enqueue(
        type: 'x',
        payload: {'n': 'old', 'ms': 90},
        groupId: 'g',
      );
      await ms(10);
      await queue.enqueue(
        type: 'x',
        payload: {'n': 'new', 'ms': 1},
        groupId: 'g',
      );
      await queue.enqueue(type: 'x', payload: {'n': 'other', 'ms': 1});
      await until(() => finished.length == 3);
      expect(finished, ['other', 'old', 'new']);
    });

    test('معالج لا ينتهي أبدًا لا يعلّق المهمة', () async {
      final queue = await create(options: options);
      var calls = 0;
      queue.registerHandler('x', (_) async {
        if (++calls == 1) await Completer<void>().future;
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {});
      await until(() => queue.pendingCount == 0);
      expect(calls, 2);
    });
  });

  group('groupId: الأحدث يفوز', () {
    test('الإضافة تزيل الفاشلة الأقدم من مجموعتها', () async {
      store.saved = [task('old', status: TaskStatus.failed, groupId: 'g')];
      final queue = await create(online: false);
      await queue.init();
      await queue.enqueue(type: 'x', payload: {'v': 2}, groupId: 'g');
      expect(queue.failedCount, 0);
      expect(await queue.retryTask('old'), isFalse);
    });

    test('retryTask لا ترسل القديمة بعد معلّقة أحدث', () async {
      store.saved = [
        task('old', status: TaskStatus.failed, groupId: 'g'),
        task('new', groupId: 'g'),
      ];
      final queue = await create(online: false);
      await queue.init();
      expect(await queue.retryTask('old'), isFalse);
      expect(queue.pendingTasks.single.id, 'new');
      expect(queue.failedCount, 0);
    });

    test('فشل مهمة استُبدلت أثناء تنفيذها لا يبث إعادة', () async {
      final queue = await create();
      final events = <QueueEvent>[];
      queue.events.listen(events.add);
      queue.registerHandler('x', (payload) async {
        await ms(20);
        if (payload['v'] == 1) throw Exception('قديمة');
      });
      await queue.init();
      await queue.enqueue(type: 'x', payload: {'v': 1}, groupId: 'g');
      await ms(5);
      await queue.enqueue(type: 'x', payload: {'v': 2}, groupId: 'g');
      await until(() => events.whereType<QueueTaskSucceeded>().isNotEmpty);
      expect(events.whereType<QueueTaskRetrying>(), isEmpty);
    });
  });

  test('registerTaskHandler يمرر معرّفًا ثابتًا عبر المحاولات', () async {
    final queue = await create();
    final ids = <String>[];
    queue.registerTaskHandler('x', (task) async {
      ids.add(task.id);
      if (ids.length == 1) throw Exception('أول');
    });
    await queue.init();
    final added = await queue.enqueue(type: 'x', payload: {});
    await until(() => queue.pendingCount == 0);
    expect(ids, [added.id, added.id]);
  });

  test('الوسيط يتابع بدء التنفيذ والإزالة اليدوية', () async {
    store.saved = [task('a')];
    final queue = await create(online: false);
    final release = Completer<void>();
    queue.registerHandler('x', (_) => release.future);
    await queue.init();
    final controller = TaskQueueController(service: queue)..onInit();
    addTearDown(controller.onClose);

    source.emit(wifi);
    await until(() => controller.isDraining.value);
    release.complete();
    await until(() => !controller.isDraining.value);

    source.emit(none);
    await ms(5);
    final added = await queue.enqueue(type: 'x', payload: {});
    await ms(1);
    expect(controller.pendingCount.value, 1);
    await queue.removeTask(added.id);
    await ms(1);
    expect(controller.pendingCount.value, 0);
  });

  testWidgets('dispose داخل runAsync لا يعلق بعد عمل في منطقة الاختبار',
      (tester) async {
    final connection = ConnectionService(connectivitySource: source);
    final queue = TaskQueueService(connectionService: connection, store: store);
    await queue.init();
    await queue.enqueue(type: 'x', payload: {});
    await tester.runAsync(() async {
      await queue.dispose();
      await connection.dispose();
    });
    expect(store.saved, hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 5)));
}
