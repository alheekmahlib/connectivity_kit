import 'dart:io';

/// هل الخطأ فشل اتصال على مستوى المقبس؟
bool isSocketError(Object error) => error is SocketException;
