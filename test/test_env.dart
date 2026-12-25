import 'dart:io';

import 'package:corefit/services/database_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the real [DatabaseService] on a throwaway directory. It is a
/// singleton, so call this once per test file.
Future<void> initTestDatabase() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = await Directory.systemTemp.createTemp('corefit_test');
  mockChannel('plugins.flutter.io/path_provider', (_) => dir.path);
  await DatabaseService.instance.init();
}

void mockChannel(String name, Object? Function(MethodCall) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    MethodChannel(name),
    (call) async => handler(call),
  );
}
