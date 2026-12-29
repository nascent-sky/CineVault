import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

/// Hive's browser backend cannot drop an IndexedDB database while it still
/// holds a connection. Clear the records first, even if another tab is open.
Future<void> eraseAccountBox(HiveInterface hive, String name) async {
  if (hive.isBoxOpen(name)) {
    final box = hive.box<String>(name);
    await box.clear();
    await box.close();
  }
  final deletion = hive.deleteBoxFromDisk(name);
  if (kIsWeb) {
    // Another tab may delay removal of the now-empty database until it closes.
    await deletion.timeout(const Duration(seconds: 3), onTimeout: () {});
  } else {
    await deletion;
  }
}
