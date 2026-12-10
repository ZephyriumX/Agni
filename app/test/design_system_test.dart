import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:agni_pulse/api.dart';
import 'package:agni_pulse/capture_validation.dart';
import 'package:agni_pulse/theme.dart';
import 'package:agni_pulse/widgets.dart';

Widget _wrap(Widget child,
        {Brightness brightness = Brightness.light, double textScale = 1}) =>
    MaterialApp(
      theme: buildTheme(brightness),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: child),
      ),
    );

void main() {
  test('theme builds in light and dark with large tap targets', () {
    for (final b in Brightness.values) {
      final t = buildTheme(b);
      expect(t.colorScheme.brightness, b);
      expect(t.materialTapTargetSize, MaterialTapTargetSize.padded);
      expect(t.snackBarTheme.behavior, SnackBarBehavior.floating);
    }
  });

  test('appearance choice is remembered', () async {
    SharedPreferences.setMockInitialValues({});
    await Appearance.set(ThemeMode.dark);
    Appearance.mode.value = ThemeMode.system;
    await Appearance.load();
    expect(Appearance.mode.value, ThemeMode.dark);
    await Appearance.set(ThemeMode.system);
  });

  test('errors are described in plain language', () {
    final offline = describeError(ApiError(
        ApiErrorKind.unreachable, 'SocketException: failed host lookup'));
    expect(offline.title, 'No connection');
    expect(offline.text, isNot(contains('SocketException')));
    expect(describeError(StateError('x')).title, 'Could not load');
  });

  testWidgets('ErrorView hides the raw error under Details and retries',
      (tester) async {
    var retried = 0;
    await tester.pumpWidget(_wrap(ErrorView(
        error: ApiError(ApiErrorKind.timeout, 'TimeoutException after 0:00:30'),
        onRetry: () => retried++)));
    expect(find.text('The server is waking up'), findsOneWidget);
    expect(find.text('TimeoutException after 0:00:30'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('TimeoutException after 0:00:30'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    expect(retried, 1);
  });

  testWidgets('MetricTile grows with large text and reads as one label',
      (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_wrap(
        const Wrap(children: [
          MetricTile(
              label: 'Heart rate', value: '72', unit: 'bpm', hint: 'resting')
        ]),
        textScale: 2));
    expect(tester.takeException(), isNull);
    expect(
        find.bySemanticsLabel('Heart rate: 72 bpm. resting'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('status pill announces its state', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_wrap(
        const StatusPill(status: CaptureStatus.pass, label: 'Signal quality'),
        brightness: Brightness.dark));
    expect(find.bySemanticsLabel(RegExp('Signal quality')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('skeleton stops pulsing when the OS reduces motion',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(body: SkeletonList(rows: 3)),
      ),
    ));
    // pumpAndSettle would time out if the animation were still repeating.
    await tester.pumpAndSettle();
    expect(find.byType(SkeletonList), findsOneWidget);
  });
}
