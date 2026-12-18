import 'dart:io';

import 'package:connectivity_kit/src/reachability/reachability_probe.dart';
import 'package:connectivity_kit/src/reachability/reachability_probe_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ServerSocket server;
  late ProbeTarget open;
  late ProbeTarget closed;

  setUp(() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    open = ProbeTarget('127.0.0.1', server.port);
    final temporary = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    closed = ProbeTarget('127.0.0.1', temporary.port);
    await temporary.close();
  });

  tearDown(() => server.close());

  Future<bool> probe(List<ProbeTarget> targets) => SocketReachabilityProbe(
        targets: targets,
        timeout: const Duration(seconds: 1),
      ).isReachable();

  test('هدف متاح', () async => expect(await probe([open]), isTrue));

  test('هدف مغلق وحيد', () async => expect(await probe([closed]), isFalse));

  test('حجب الهدف الأول لا يعني انقطاعًا إن نجح بديل', () async {
    expect(await probe([closed, closed, open]), isTrue);
  });

  test('فشل كل الأهداف', () async {
    expect(await probe([closed, closed]), isFalse);
  });

  test('هدف أول لا يرد لا يؤخر البدائل حتى انتهاء مهلته', () async {
    final watch = Stopwatch()..start();
    // 192.0.2.0/24 نطاق توثيق (RFC 5737) لا يرد.
    expect(await probe([const ProbeTarget('192.0.2.1', 53), open]), isTrue);
    expect(watch.elapsedMilliseconds, lessThan(900));
  });
}
