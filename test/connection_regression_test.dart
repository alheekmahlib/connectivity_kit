import 'dart:async';

import 'package:connectivity_kit/connectivity_kit.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fakes.dart';

Future<void> ms(int value) =>
    Future<void>.delayed(Duration(milliseconds: value));

const wifi = [ConnectivityResult.wifi];
const none = [ConnectivityResult.none];

ConnectionOptions fastOptions({
  int confirmations = 2,
  Duration recheck = const Duration(milliseconds: 200),
  Duration debounce = Duration.zero,
}) =>
    ConnectionOptions(
      enableReachability: true,
      offlineConfirmations: confirmations,
      failureRetryInterval: const Duration(milliseconds: 20),
      recheckInterval: recheck,
      disconnectDebounce: debounce,
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeConnectivitySource source;
  late FakeReachabilityProbe probe;

  setUp(() {
    source = FakeConnectivitySource();
    probe = FakeReachabilityProbe();
  });

  tearDown(() => source.close());

  Future<ConnectionService> start(ConnectionOptions options) async {
    final service = ConnectionService(
      connectivitySource: source,
      reachabilityProbe: probe,
      options: options,
    );
    addTearDown(service.dispose);
    await service.init();
    return service;
  }

  group('لا إعلان انقطاع كاذب', () {
    test('فشل فحص واحد عابر لا يغيّر الحالة', () async {
      final service = await start(fastOptions());
      final statuses = <ConnectivityStatus>[];
      service.connectionStream.listen(statuses.add);
      await ms(5);

      probe.reachable = false;
      await service.checkNow();
      probe.reachable = true;
      await ms(100);

      expect(statuses, [ConnectivityStatus.wifi]);
    });

    test('فشل متكرر يعلن الانقطاع ثم تُستعاد الحالة سريعًا', () async {
      probe.reachable = false;
      final service =
          await start(fastOptions(recheck: const Duration(days: 1)));
      await ms(60);
      expect(service.currentStatus, ConnectivityStatus.offline);

      probe.reachable = true;
      await ms(200); // أقصر بكثير من recheckInterval
      expect(service.currentStatus, ConnectivityStatus.wifi);
    });

    test('العودة من الخلفية تبطل الفحص المجمَّد وتعيد الفحص', () async {
      final service = await start(fastOptions(confirmations: 1));
      final statuses = <ConnectivityStatus>[];
      service.connectionStream.listen(statuses.add);
      await ms(5);

      // فحص جارٍ عند الذهاب للخلفية سينتهي بفشل زائف.
      probe
        ..reachable = false
        ..delay = const Duration(milliseconds: 40);
      unawaited(service.checkNow());
      await ms(5);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      await ms(60);
      final callsWhilePaused = probe.callCount;
      await ms(250);
      expect(probe.callCount, callsWhilePaused, reason: 'لا فحص في الخلفية');

      probe
        ..reachable = true
        ..delay = Duration.zero;
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      await ms(20);
      expect(probe.callCount, greaterThan(callsWhilePaused));
      expect(statuses, [ConnectivityStatus.wifi]);
    });

    test('حدث يصل قبل نتيجة الفحص الأولي يُبث متفائلًا أيضًا', () async {
      source.checkDelay = const Duration(milliseconds: 30);
      probe.delay = const Duration(milliseconds: 100);
      final service = ConnectionService(
        connectivitySource: source,
        reachabilityProbe: probe,
        options: fastOptions(),
      );
      addTearDown(service.dispose);
      final init = service.init();
      source.emit(wifi);
      await init;
      expect(service.currentStatus, ConnectivityStatus.wifi);
    });
  });

  test('انقطاع أثناء فحص جارٍ لا تلغيه نتيجة الفحص القديمة', () async {
    probe.delay = const Duration(milliseconds: 40);
    final service = await start(
      fastOptions(debounce: const Duration(milliseconds: 80)),
    );
    await ms(5);
    source.emit(none);
    await ms(160);
    expect(service.currentStatus, ConnectivityStatus.offline);
  });

  test('recheckInterval أقصر من زمن الفحص لا يلغي نتائجه', () async {
    probe
      ..reachable = false
      ..delay = const Duration(milliseconds: 40);
    final service = await start(
      fastOptions(recheck: const Duration(milliseconds: 10)),
    );
    await ms(200);
    expect(service.currentStatus, ConnectivityStatus.offline);
  });

  test('تبدّل wifi إلى الجوال يُبث دون انتظار الفحص', () async {
    final service = await start(fastOptions());
    await ms(5);
    probe.delay = const Duration(milliseconds: 200);
    source.emit(const [ConnectivityResult.mobile]);
    await ms(10);
    expect(service.currentStatus, ConnectivityStatus.cellular);
  });

  test('checkNow تستعيد الحالة فورًا وتعيد الوصول الفعلي', () async {
    probe.reachable = false;
    final service = await start(fastOptions(recheck: Duration.zero));
    await ms(60);
    expect(service.currentStatus, ConnectivityStatus.offline);
    expect(await service.checkNow(), isFalse);

    probe.reachable = true;
    expect(await service.checkNow(), isTrue);
    expect(service.currentStatus, ConnectivityStatus.wifi);
  });

  test('checkNow تلتقط تغيّر واجهة لم يصل حدثه', () async {
    final service = ConnectionService(
      connectivitySource: source..current = none,
      options: const ConnectionOptions(disconnectDebounce: Duration.zero),
    );
    addTearDown(service.dispose);
    await service.init();
    source.current = wifi; // بلا emit
    expect(await service.checkNow(), isTrue);
    expect(service.currentStatus, ConnectivityStatus.wifi);
  });

  test('الفاحص المحقون يُستخدم دون enableReachability', () async {
    probe.reachable = false;
    final service = await start(const ConnectionOptions());
    await ms(5);
    expect(probe.callCount, 1);
    expect(service.verifiesReachability, isTrue);
  });

  test('فشل checkConnectivity لا يرمي من init ويُعاد السؤال', () async {
    source.failOnCheck = true;
    final service = await start(fastOptions());
    expect(service.currentStatus, ConnectivityStatus.offline);

    source.failOnCheck = false;
    await ms(60);
    expect(service.currentStatus, ConnectivityStatus.wifi);
  });

  test('خطأ في بث المنصة لا يوقف المراقبة', () async {
    final service = await start(fastOptions());
    source.emitError(Exception('platform'));
    source.emit(const [ConnectivityResult.mobile]);
    await ms(10);
    expect(service.currentStatus, ConnectivityStatus.cellular);
  });

  group('connectionStream', () {
    test('كل مستمع لنفس الـ stream يستلم البذرة', () async {
      final service = await start(fastOptions());
      final stream = service.connectionStream;
      final first = <ConnectivityStatus>[];
      final second = <ConnectivityStatus>[];
      stream.listen(first.add);
      await ms(5);
      stream.listen(second.add);
      await ms(5);
      expect(first, [ConnectivityStatus.wifi]);
      expect(second, [ConnectivityStatus.wifi]);
    });

    test('إعادة الاشتراك الفورية لا تكرر الأحداث', () async {
      final service = await start(fastOptions());
      final stream = service.connectionStream;
      final received = <ConnectivityStatus>[];
      for (var i = 0; i < 3; i++) {
        unawaited(stream.listen((_) {}).cancel());
      }
      stream.listen(received.add);
      await ms(5);
      source.emit(const [ConnectivityResult.mobile]);
      await ms(20);
      expect(
        received,
        [ConnectivityStatus.wifi, ConnectivityStatus.cellular],
      );
    });

    test('ينغلق عند المستمعين مع dispose', () async {
      final service = await start(fastOptions());
      final done = Completer<void>();
      service.connectionStream.listen((_) {}, onDone: done.complete);
      await ms(5);
      await service.dispose();
      await done.future.timeout(const Duration(seconds: 1));
    });
  });

  group('أهداف الفحص', () {
    test('الهدف الافتراضي له بدائل، والمضيف المخصص يُفحص وحده', () {
      expect(const ConnectionOptions().probeTargets, hasLength(4));
      final custom = const ConnectionOptions(
        probeHost: 'intranet.example',
        probePort: 443,
      ).probeTargets;
      expect(custom.single.host, 'intranet.example');
    });
  });
}
