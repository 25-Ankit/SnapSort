// Normalized permission semantics shared by both storage adapters.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';

void main() {
  test('granted and limited permission both count as access', () {
    expect(StoragePermissionStatus.granted.hasAccess, isTrue);
    expect(StoragePermissionStatus.limited.hasAccess, isTrue);
  });

  test('denied, restricted, and undetermined are not access', () {
    expect(StoragePermissionStatus.denied.hasAccess, isFalse);
    expect(StoragePermissionStatus.restricted.hasAccess, isFalse);
    expect(StoragePermissionStatus.notDetermined.hasAccess, isFalse);
  });
}
