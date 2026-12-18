import 'dart:async';

import 'package:connectivity_kit/connectivity_kit.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

/// مصدر اتصال مزيف يقود الأحداث يدويًا بدل قنوات المنصة.
class FakeConnectivitySource implements ConnectivitySource {
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();

  List<ConnectivityResult> current = const [ConnectivityResult.wifi];

  /// عند true يرمي checkConnectivity كفشل قناة المنصة.
  bool failOnCheck = false;

  /// تأخير checkConnectivity لمحاكاة السباق مع أحداث الـ stream.
  Duration checkDelay = Duration.zero;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async {
    if (checkDelay > Duration.zero) {
      await Future<void>.delayed(checkDelay);
    }
    if (failOnCheck) throw Exception('fake platform failure');
    return current;
  }

  void emitError(Object error) => _controller.addError(error);

  void emit(List<ConnectivityResult> results) {
    current = results;
    _controller.add(results);
  }

  Future<void> close() => _controller.close();
}

/// فاحص وصول مزيف بعدد استدعاءات وتأخير قابلين للضبط.
class FakeReachabilityProbe implements ReachabilityProbe {
  FakeReachabilityProbe({this.reachable = true, this.delay = Duration.zero});

  bool reachable;
  Duration delay;
  int callCount = 0;

  @override
  Future<bool> isReachable() async {
    callCount++;
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return reachable;
  }
}

/// مخزن طابور في الذاكرة مع خيار محاكاة فشل الحفظ والتحميل وبطئهما.
class FakeQueueStore implements QueueStore {
  FakeQueueStore({this.failOnSave = false});

  /// عند true يرمي load استثناءً كقراءة متعذّرة مؤقتًا.
  bool failOnLoad = false;

  Duration loadDelay = Duration.zero;

  /// تأخير كل حفظ حسب ترتيبه (من 0)؛ لمحاكاة حفظ أول أبطأ من تاليه.
  Duration Function(int index)? saveDelay;

  /// عند true يرمي save استثناءً لمحاكاة خلل التخزين.
  bool failOnSave;

  /// آخر لقطة ناجحة حفظها المخزن؛ تستخدم أيضًا لتحميل حالة سابقة.
  List<QueuedTask> saved = [];

  int saveCount = 0;

  @override
  Future<List<QueuedTask>> load() async {
    if (loadDelay > Duration.zero) await Future<void>.delayed(loadDelay);
    if (failOnLoad) throw Exception('fake load failure');
    return List.of(saved);
  }

  @override
  Future<void> save(List<QueuedTask> tasks) async {
    final delay = saveDelay?.call(saveCount);
    saveCount++;
    if (delay != null) await Future<void>.delayed(delay);
    if (failOnSave) throw Exception('fake store failure');
    saved = List.of(tasks);
  }
}
