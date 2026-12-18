import 'queued_task.dart';

/// دالة تنفيذ مهمة من الطابور؛ تُسجَّل باسم النوع في `TaskQueueService`.
///
/// التنفيذ مسؤولية التطبيق المستهلك (نداء API، مزامنة، ...) والآثار
/// الجانبية (تحديث قاعدة البيانات المحلية مثلًا) تتم داخل الدالة نفسها.
/// رمي أي استثناء يعني فشل المحاولة وتُعاد جدولتها وفق سياسة المحاولات.
///
/// التسليم «مرة واحدة على الأقل»: قد تُنفَّذ المهمة مرتين إن أُغلق التطبيق
/// قبل تسجيل نجاحها. إن كان التكرار ضارًا استعمل [QueuedTaskHandler] وأرسل
/// `task.id` إلى الخادم مفتاحًا لمنع التكرار.
typedef TaskHandler = Future<void> Function(Map<String, dynamic> payload);

/// معالج يستلم المهمة كاملة بدل حمولتها فقط؛ `task.id` ثابت عبر كل محاولات
/// المهمة وإعادات تشغيل التطبيق.
typedef QueuedTaskHandler = Future<void> Function(QueuedTask task);

/// يرميه المعالج ليعلن أن الفشل سببه غياب الشبكة لا المهمة نفسها، فلا
/// تُحسب المحاولة من رصيدها.
class TaskOfflineException implements Exception {
  const TaskOfflineException([this.cause]);

  /// الخطأ الأصلي إن وُجد.
  final Object? cause;

  @override
  String toString() =>
      cause == null ? 'TaskOfflineException' : 'TaskOfflineException: $cause';
}
