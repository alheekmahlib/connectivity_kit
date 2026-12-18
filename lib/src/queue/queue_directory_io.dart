import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// مجلد حفظ الطابور، أو null لاستخدام مجلد get_storage الافتراضي.
///
/// الافتراضي هو مجلد المستندات. على Windows وLinux وmacOS غير المعزول هذا
/// مجلد المستخدم المشترك بين كل التطبيقات، فيكتب تطبيقان يستعملان الحزمة في
/// الملف نفسه؛ لذلك يُحفظ هناك في مجلد دعم التطبيق الخاص به.
Future<String?> resolveQueueDirectory(String container) async {
  if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
    return null;
  }
  try {
    final support = await getApplicationSupportDirectory();
    final isSandboxed =
        Platform.isMacOS && support.path.contains('/Library/Containers/');
    if (isSandboxed) return null;
    await _copyLegacyQueue(container, support);
    return support.path;
  } on Object catch (error) {
    debugPrint('TaskQueueStore: تعذّر تحديد مجلد دعم التطبيق: $error');
    return null;
  }
}

/// ينسخ طابور الإصدارات السابقة (≤ 0.4.1) مرة واحدة. الأصل يبقى مكانه لأنه
/// قد يحوي مهام تطبيق آخر.
Future<void> _copyLegacyQueue(String container, Directory support) async {
  final separator = Platform.pathSeparator;
  final current = File('${support.path}$separator$container.gs');
  if (current.existsSync()) return;
  final documents = await getApplicationDocumentsDirectory();
  final legacy = File('${documents.path}$separator$container.gs');
  if (!legacy.existsSync()) return;
  await support.create(recursive: true);
  await legacy.copy(current.path);
}
