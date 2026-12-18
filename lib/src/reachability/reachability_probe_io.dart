import 'dart:async';
import 'dart:io';

import 'reachability_probe.dart';

/// فحص الوصول عبر محاولة اتصال TCP مباشرة — أسرع وأخف من طلب HTTP
/// ولا يتأثر بذاكرة DNS المؤقتة.
///
/// يكفي نجاح هدف واحد: يُجرَّب الأول وحده، فإن فشل أو تأخر جُرِّبت البقية
/// معًا. شبكات كثيرة تحجب مضيفًا أو منفذًا بعينه والإنترنت فيها سليم.
class SocketReachabilityProbe implements ReachabilityProbe {
  SocketReachabilityProbe({required this.targets, required this.timeout})
      : assert(targets.isNotEmpty, 'يلزم هدف فحص واحد على الأقل');

  final List<ProbeTarget> targets;

  /// مهلة محاولة الاتصال بكل هدف.
  final Duration timeout;

  @override
  Future<bool> isReachable() {
    final result = Completer<bool>();
    var remaining = targets.length;
    var fallbacksStarted = false;

    Future<void> attempt(ProbeTarget target) async {
      final connected = await _canConnect(target);
      remaining--;
      if (result.isCompleted) return;
      if (connected || remaining == 0) result.complete(connected);
    }

    void startFallbacks() {
      if (fallbacksStarted || result.isCompleted) return;
      fallbacksStarted = true;
      targets.skip(1).forEach(attempt);
    }

    final headStart = Timer(timeout ~/ 5, startFallbacks);
    attempt(targets.first).then((_) => startFallbacks());
    return result.future.whenComplete(headStart.cancel);
  }

  Future<bool> _canConnect(ProbeTarget target) async {
    try {
      final socket = await Socket.connect(
        target.host,
        target.port,
        timeout: timeout,
      );
      socket.destroy();
      return true;
    } on Object {
      return false;
    }
  }
}
