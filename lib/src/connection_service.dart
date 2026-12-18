import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';

import 'connectivity_source.dart';
import 'connectivity_status.dart';
import 'reachability/reachability_probe.dart';
import 'reachability/reachability_probe_stub.dart'
    if (dart.library.io) 'reachability/reachability_probe_io.dart';

/// إعدادات [ConnectionService].
class ConnectionOptions {
  const ConnectionOptions({
    /// مهلة انتظار حالة الانقطاع قبل بثّها، لتجنّب الأحداث المؤقتة الكاذبة.
    this.disconnectDebounce = const Duration(seconds: 3),

    /// تفعيل فحص الوصول الفعلي للإنترنت قبل اعتبار الاتصال متاحًا.
    /// معطَّل افتراضيًا؛ عند تفعيله تُعتبر الشبكة بلا إنترنت إن تكرر فشل
    /// الفحص [offlineConfirmations] مرات متتالية.
    this.enableReachability = false,

    /// مهلة فحص الوصول الفعلي.
    this.reachabilityTimeout = const Duration(seconds: 5),

    /// المضيف الأول في فحص الوصول (اتصال TCP مباشر بلا HTTP).
    this.probeHost = defaultProbeHost,

    /// منفذ المضيف الأول في فحص الوصول.
    this.probePort = defaultProbePort,

    /// أهداف تُجرَّب إن فشل الهدف الأول أو تأخر؛ يكفي نجاح واحد منها.
    /// عند تركها null تُستخدم [defaultFallbackTargets] مع الهدف الافتراضي
    /// فقط؛ أما من يحدد مضيفًا خاصًا به فلا يُفحص له غيره.
    this.fallbackProbeTargets,

    /// عدد مرات فشل الفحص المتتالية قبل إعلان الانقطاع: فشل واحد كثيرًا ما
    /// يكون عابرًا والإنترنت سليم.
    this.offlineConfirmations = 2,

    /// مهلة إعادة الفحص بعد فشله؛ تتضاعف بعد إعلان الانقطاع حتى
    /// [recheckInterval].
    this.failureRetryInterval = const Duration(seconds: 3),

    /// إعادة فحص دورية لوصول الإنترنت الفعلي. `Duration.zero` أو أقل
    /// يعطّلها (وتبقى إعادات التأكيد قبل إعلان الانقطاع).
    this.recheckInterval = const Duration(seconds: 30),
  });

  static const String defaultProbeHost = '1.1.1.1';
  static const int defaultProbePort = 53;

  /// مزوّدان ومنفذان مختلفان: حجب أحدهما لا يعني انقطاع الإنترنت.
  static const List<ProbeTarget> defaultFallbackTargets = [
    ProbeTarget('1.1.1.1', 443),
    ProbeTarget('8.8.8.8', 53),
    ProbeTarget('8.8.8.8', 443),
  ];

  final Duration disconnectDebounce;
  final bool enableReachability;
  final Duration reachabilityTimeout;
  final String probeHost;
  final int probePort;
  final List<ProbeTarget>? fallbackProbeTargets;
  final int offlineConfirmations;
  final Duration failureRetryInterval;
  final Duration recheckInterval;

  /// كل أهداف الفحص بترتيب تجربتها.
  List<ProbeTarget> get probeTargets {
    final isDefaultTarget =
        probeHost == defaultProbeHost && probePort == defaultProbePort;
    return [
      ProbeTarget(probeHost, probePort),
      ...fallbackProbeTargets ??
          (isDefaultTarget ? defaultFallbackTargets : const []),
    ];
  }
}

/// خدمة مراقبة الاتصال بالإنترنت: تبثّ [ConnectivityStatus] عند تغيّرها فقط،
/// مع debounce للانقطاع وخيار فحص الوصول الفعلي.
///
/// يبدأ كل مشترك جديد في [connectionStream] باستلام الحالة الراهنة فورًا
/// (بذرة) ثم التغييرات اللاحقة فقط — فلا يضيع المشترك الذي يُنشأ بعد
/// `init()` (مثل مزوّدات تُبنى مع أول إطار واجهة) الحالة الأولى.
///
/// تتوقف الفحوص الدورية والتطبيق في الخلفية، ويُعاد الفحص فور عودته: أندرويد
/// لا يوصل تغيّرات الشبكة لتطبيق في الخلفية، وأي فحص جُمِّد معه يفشل زيفًا.
///
/// يجب استدعاء [init] مع `await` قبل استخدام الخدمة، و[dispose] عند عدم
/// الحاجة إليها. استدعاء [dispose] قبل [init] آمن.
class ConnectionService {
  /// تمرير [reachabilityProbe] يفعّل فحص الوصول به ولو كان
  /// [ConnectionOptions.enableReachability] معطّلًا.
  ConnectionService({
    ConnectionOptions options = const ConnectionOptions(),
    ConnectivitySource? connectivitySource,
    ReachabilityProbe? reachabilityProbe,
  })  : _options = options,
        _connectivitySource =
            connectivitySource ?? const DefaultConnectivitySource(),
        _probe = reachabilityProbe ??
            (options.enableReachability
                ? SocketReachabilityProbe(
                    targets: options.probeTargets,
                    timeout: options.reachabilityTimeout,
                  )
                : null);

  final ConnectionOptions _options;
  final ConnectivitySource _connectivitySource;
  final ReachabilityProbe? _probe;

  final StreamController<ConnectivityStatus> _statusController =
      StreamController<ConnectivityStatus>.broadcast();

  /// بث الحالة الراهنة فورًا لكل مشترك (بذرة) ثم التغييرات اللاحقة فقط.
  Stream<ConnectivityStatus> get connectionStream =>
      Stream<ConnectivityStatus>.multi(
        (listener) {
          listener.add(_currentStatus);
          final subscription = _statusController.stream.listen(
            listener.add,
            onDone: listener.close,
          );
          listener.onCancel = subscription.cancel;
        },
        isBroadcast: true,
      );

  ConnectivityStatus _currentStatus = ConnectivityStatus.offline;

  /// آخر حالة اتصال معروفة.
  ConnectivityStatus get currentStatus => _currentStatus;

  /// هل تتحقق الخدمة من الوصول الفعلي، لا من واجهة الشبكة وحدها؟
  bool get verifiesReachability => _probe != null;

  /// آخر حالة لواجهة الشبكة نفسها قبل فحص الوصول، أو null إن لم تُعرف بعد.
  ConnectivityStatus? _interfaceStatus;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  AppLifecycleListener? _lifecycleListener;
  Timer? _disconnectTimer;
  Timer? _recheckTimer;
  Future<void>? _initFuture;
  bool _isDisposed = false;
  bool _isPaused = false;

  /// عدد أحداث الواجهة الواصلة: يمنع نتيجة checkConnectivity بدأت قبل حدث
  /// أحدث من الكتابة فوقه.
  int _interfaceEvents = 0;

  /// يُبطل أي فحص وصول جارٍ عند وصول حدث أحدث أو عند dispose.
  int _probeSequence = 0;
  Future<bool>? _activeProbe;

  int _consecutiveProbeFailures = 0;
  int _consecutiveQueryFailures = 0;

  /// دالة التهيئة — يجب استدعاؤها مع await قبل استخدام الخدمة.
  ///
  /// مع تفعيل فحص الوصول، تعود [init] بعد فحص واجهات الشبكة السريع فقط
  /// (نداء منصة) وتبث حالة الواجهة فورًا؛ أما نتيجة فحص الإنترنت الفعلي
  /// فتصل لاحقًا عبر [connectionStream] — فلا يُحجب إقلاع التطبيق عليها.
  ///
  /// لا ترمي إن فشل نداء المنصة: تبقى الحالة offline ويُعاد السؤال تلقائيًا.
  /// الاستدعاء المتكرر آمن وينتظر التهيئة الجارية نفسها.
  Future<void> init() =>
      _isDisposed ? Future<void>.value() : _initFuture ??= _initialize();

  Future<void> _initialize() async {
    _connectivitySubscription =
        _connectivitySource.onConnectivityChanged.listen(
      _onConnectivityResult,
      onError: (Object error) =>
          debugPrint('ConnectionService: خطأ في بث حالة الشبكة: $error'),
    );
    _listenToLifecycle();

    final eventsBefore = _interfaceEvents;
    final status = await _queryInterface();
    if (status == null || _isDisposed || eventsBefore != _interfaceEvents) {
      return;
    }
    unawaited(_applyInterface(status));
  }

  /// فحص فوري لواجهة الشبكة والوصول الفعلي (إن كان مفعّلًا)؛ يعيد هل
  /// الإنترنت متاح الآن. عند النجاح تُحدَّث [currentStatus] فورًا، وعند
  /// الفشل يمر إعلان الانقطاع بالتأكيد والـ debounce المعتادين.
  Future<bool> checkNow() async {
    if (_isDisposed || _initFuture == null) return _currentStatus.isOnline;

    final eventsBefore = _interfaceEvents;
    var status = await _queryInterface();
    if (_isDisposed) return _currentStatus.isOnline;
    if (status == null || eventsBefore != _interfaceEvents) {
      status = _interfaceStatus;
    }
    if (status == null) return false;
    return _applyInterface(status, joinActiveProbe: true);
  }

  /// سؤال المنصة عن واجهات الشبكة؛ يعيد null ويجدول إعادة السؤال إن فشل.
  Future<ConnectivityStatus?> _queryInterface() async {
    try {
      final result = await _connectivitySource.checkConnectivity();
      _consecutiveQueryFailures = 0;
      return resolveConnectivityStatus(result);
    } on Object catch (error) {
      debugPrint('ConnectionService: تعذّر فحص واجهة الشبكة: $error');
      _consecutiveQueryFailures++;
      // بلا حالة معروفة لا يوقظنا شيء إن لم يصل حدث من المنصة.
      if (_interfaceStatus == null) {
        _scheduleCheck(_backoff(_consecutiveQueryFailures), checkNow);
      }
      return null;
    }
  }

  void _listenToLifecycle() {
    final WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } on Object {
      return; // بيئة بلا binding (اختبارات وحدة نقية): لا دورة حياة لنتابعها
    }
    _lifecycleListener = AppLifecycleListener(
      binding: binding,
      onPause: _onAppPaused,
      onResume: _onAppResumed,
    );
  }

  void _onAppPaused() {
    _isPaused = true;
    _cancelPendingChecks();
  }

  void _onAppResumed() {
    if (!_isPaused) return;
    _isPaused = false;
    _cancelPendingChecks();
    _consecutiveProbeFailures = 0;
    unawaited(checkNow());
  }

  void _cancelPendingChecks() {
    _invalidateProbe();
    _recheckTimer?.cancel();
    _recheckTimer = null;
    _disconnectTimer?.cancel();
    _disconnectTimer = null;
  }

  void _onConnectivityResult(List<ConnectivityResult> result) {
    _interfaceEvents++;
    unawaited(_applyInterface(resolveConnectivityStatus(result)));
  }

  /// تطبيق حالة الواجهة مع فحص الوصول الفعلي إن كان مفعّلًا؛ يعيد هل
  /// الإنترنت متاح.
  Future<bool> _applyInterface(
    ConnectivityStatus status, {
    bool joinActiveProbe = false,
  }) async {
    final previous = _interfaceStatus;
    _interfaceStatus = status;

    if (status == ConnectivityStatus.offline) {
      // فحص جارٍ بدأ قبل الانقطاع نتيجته قديمة: لا يجوز أن تلغي الانقطاع.
      _invalidateProbe();
      _recheckTimer?.cancel();
      _consecutiveProbeFailures = 0;
      _updateWithDebounce(ConnectivityStatus.offline);
      return false;
    }
    if (_probe == null) {
      _updateWithDebounce(status);
      return true;
    }

    if (status != previous) {
      _consecutiveProbeFailures = 0;
      // أول حالة تُبث متفائلةً، وتبدّل الواجهة ونحن متصلون (wifi ← cellular)
      // يُبث فورًا. أما العودة من انقطاع فتنتظر نجاح الفحص.
      if (previous == null || _currentStatus.isOnline) {
        _updateWithDebounce(status);
      }
    }
    final active = _activeProbe;
    if (joinActiveProbe && active != null && status == previous) return active;
    return _runProbe();
  }

  void _invalidateProbe() {
    _probeSequence++;
    _activeProbe = null;
  }

  Future<bool> _runProbe() {
    _invalidateProbe();
    _recheckTimer?.cancel();
    return _activeProbe = _probeAndApply(_probeSequence);
  }

  Future<bool> _probeAndApply(int sequence) async {
    bool reachable;
    try {
      // المهلة حماية من فاحص محقون يعلَق؛ أوسع من مهلة الهدف الواحد لأن
      // الأهداف الاحتياطية تبدأ متأخرة قليلًا.
      reachable = await _probe!
          .isReachable()
          .timeout(_options.reachabilityTimeout * 1.5);
    } on Object {
      reachable = false;
    }
    if (_isDisposed || sequence != _probeSequence) return reachable;

    _activeProbe = null;
    if (reachable) {
      _consecutiveProbeFailures = 0;
      _updateWithDebounce(_interfaceStatus!);
    } else {
      _consecutiveProbeFailures++;
      if (_consecutiveProbeFailures >= _options.offlineConfirmations) {
        _updateWithDebounce(ConnectivityStatus.offline);
      }
    }
    _scheduleNextProbe();
    return reachable;
  }

  /// الفحص التالي يُجدول بعد اكتمال سابقه لا بمؤقت دوري، فلا يُبطل فحص
  /// بطيء نفسه بفحص لاحق.
  void _scheduleNextProbe() {
    final failures = _consecutiveProbeFailures;
    final isConfirming =
        failures > 0 && failures < _options.offlineConfirmations;
    if (isConfirming) {
      _scheduleCheck(_options.failureRetryInterval, _runProbe);
    } else if (_options.recheckInterval > Duration.zero) {
      _scheduleCheck(
        failures == 0
            ? _options.recheckInterval
            : _backoff(failures - _options.offlineConfirmations + 1),
        _runProbe,
      );
    }
  }

  void _scheduleCheck(Duration delay, Future<bool> Function() check) {
    if (_isDisposed || _isPaused) return;
    _recheckTimer?.cancel();
    _recheckTimer = Timer(delay, () => unawaited(check()));
  }

  /// تأخير متضاعف يبدأ من failureRetryInterval وسقفه recheckInterval.
  Duration _backoff(int failures) {
    const fallbackCap = Duration(seconds: 30);
    final cap = _options.recheckInterval > Duration.zero
        ? _options.recheckInterval
        : fallbackCap;
    if (_options.failureRetryInterval <= Duration.zero) return cap;
    final exponent = (failures - 1).clamp(0, 10);
    final delay = _options.failureRetryInterval * (1 << exponent);
    return delay < cap ? delay : cap;
  }

  /// اتصال فعلي: يُطبَّق فورًا مع إلغاء أي انتظار انقطاع معلّق.
  /// انقطاع محتمل: انتظر مهلة الـ debounce قبل البثّ.
  void _updateWithDebounce(ConnectivityStatus newStatus) {
    if (newStatus != ConnectivityStatus.offline) {
      _disconnectTimer?.cancel();
      _disconnectTimer = null;
      _applyStatus(newStatus);
    } else {
      if (_disconnectTimer?.isActive ?? false) return;
      _disconnectTimer = Timer(_options.disconnectDebounce, () {
        _disconnectTimer = null;
        _applyStatus(ConnectivityStatus.offline);
      });
    }
  }

  /// بث الحالة الجديدة فقط إذا تغيّرت عن السابقة.
  void _applyStatus(ConnectivityStatus newStatus) {
    if (_isDisposed || newStatus == _currentStatus) return;
    _currentStatus = newStatus;
    _statusController.add(newStatus);
    debugPrint('Connectivity status updated: $newStatus');
  }

  /// إغلاق الاشتراك والـ StreamController — آمن قبل init وبعد dispose.
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _cancelPendingChecks();
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    await _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    await _statusController.close();
  }
}
