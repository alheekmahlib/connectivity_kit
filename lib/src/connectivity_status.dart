import 'package:connectivity_plus/connectivity_plus.dart';

/// حالات الاتصال الموحّدة للتطبيق.
enum ConnectivityStatus {
  /// شبكة غير خلوية: Wi-Fi أو Ethernet أو VPN أو Bluetooth أو نوع غير معروف.
  wifi,

  /// بيانات الجوال (شبكة خلوية) أو قمر صناعي — اتصال محدود أو مدفوع غالبًا.
  cellular,

  /// لا توجد واجهة شبكة متاحة، أو فشل فحص الوصول الفعلي.
  offline,
}

/// أدوات مساعدة مختصرة فوق [ConnectivityStatus].
extension ConnectivityStatusX on ConnectivityStatus {
  /// هل يوجد اتصال متاح (أي حالة غير [ConnectivityStatus.offline])؟
  bool get isOnline => this != ConnectivityStatus.offline;

  /// هل الاتصال عبر بيانات الجوال؟ مفيد لتحذير المستخدم قبل التنزيلات.
  bool get isCellular => this == ConnectivityStatus.cellular;
}

/// تحويل قائمة [ConnectivityResult] إلى حالة واحدة.
///
/// الأولوية: wifi/ethernet، ثم بيانات الجوال والقمر الصناعي، ثم ما بقي من
/// الواجهات. الجوال مقدَّم على vpn لأن VPN يعمل فوق واجهة أخرى: القائمة
/// `[mobile, vpn]` تعني استهلاك بيانات الجوال. وiOS تبلّغ عن VPN بـ `other`.
ConnectivityStatus resolveConnectivityStatus(List<ConnectivityResult> results) {
  if (results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet)) {
    return ConnectivityStatus.wifi;
  }
  if (results.contains(ConnectivityResult.mobile) ||
      results.contains(ConnectivityResult.satellite)) {
    return ConnectivityStatus.cellular;
  }
  if (results.contains(ConnectivityResult.vpn) ||
      results.contains(ConnectivityResult.bluetooth) ||
      results.contains(ConnectivityResult.other)) {
    return ConnectivityStatus.wifi;
  }
  return ConnectivityStatus.offline;
}
