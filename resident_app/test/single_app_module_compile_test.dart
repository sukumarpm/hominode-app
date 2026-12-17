import 'package:admin_app/admin_app.dart' as admin;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/main.dart' as resident;
import 'package:security_app/main.dart' as security;

void main() {
  test('all three existing app entry points compile in the host dependency graph', () {
    // Construct the root widgets only; do not initialize Firebase or contact
    // production. The test compiler resolves their transitive Dart imports.
    expect(const resident.MyApp(), isA<Widget>());
    expect(const admin.MyApp(), isA<Widget>());
    expect(const security.SecurityApp(), isA<Widget>());
  });
}
