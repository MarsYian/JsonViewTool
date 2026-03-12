import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:json_view_tool/main.dart';

void main() {
  testWidgets('renders workbench shell', (tester) async {
    final binding = tester.binding;
    await binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => binding.setSurfaceSize(null));

    await tester.pumpWidget(const JsonViewToolApp());

    expect(find.text('\u004a\u0053\u004f\u004e \u6a21\u5757\u6d4f\u89c8\u5668'), findsOneWidget);
    expect(find.text('\u5c55\u5f00\u641c\u7d22'), findsOneWidget);
    expect(find.text('\u004a\u0053\u004f\u004e \u6a21\u5757\u6811'), findsOneWidget);
    expect(find.text('\u6a21\u5757\u641c\u7d22'), findsNothing);
  });
}
