import 'package:agentdeck/shared/scroll_behavior.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _list(ScrollController controller,
        {required ScrollBehavior behavior,
        bool textSelection = false,
        Future<void> Function()? onRefresh}) =>
    MaterialApp(
      scrollBehavior: behavior,
      home: Scaffold(
        body: Builder(builder: (context) {
          Widget list = ListView(controller: controller, children: [
            for (var i = 0; i < 50; i++)
              SizedBox(height: 60, child: Text('row $i')),
          ]);
          if (onRefresh != null) {
            list = RefreshIndicator(onRefresh: onRefresh, child: list);
          }
          return textSelection
              ? TextSelectionScrollConfiguration(child: list)
              : list;
        }),
      ),
    );

void main() {
  test('the app scroll behavior adds the mouse to the drag devices', () {
    const behavior = AgentDeckScrollBehavior();
    expect(behavior.dragDevices, contains(PointerDeviceKind.mouse));
    expect(behavior.dragDevices,
        containsAll(const MaterialScrollBehavior().dragDevices));
  });

  testWidgets('a mouse drag scrolls a list as a finger does', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
        _list(controller, behavior: const AgentDeckScrollBehavior()));
    await tester.drag(find.text('row 5'), const Offset(0, -300),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
  });

  testWidgets('without the app behavior a mouse drag does not scroll',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
        _list(controller, behavior: const MaterialScrollBehavior()));
    await tester.drag(find.text('row 5'), const Offset(0, -300),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });

  testWidgets('pulling down with the mouse refreshes', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var refreshes = 0;
    await tester.pumpWidget(_list(controller,
        behavior: const AgentDeckScrollBehavior(),
        onRefresh: () async => refreshes++));
    await tester.drag(find.text('row 1'), const Offset(0, 400),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });

  testWidgets(
      'text areas leave mouse drags for selecting text and keep touch scrolling',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(_list(controller,
        behavior: const AgentDeckScrollBehavior(), textSelection: true));
    final inside = ScrollConfiguration.of(tester.element(find.text('row 0')));
    expect(inside.dragDevices, isNot(contains(PointerDeviceKind.mouse)));

    await tester.drag(find.text('row 5'), const Offset(0, -300),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);

    await tester.drag(find.text('row 5'), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
  });
}
