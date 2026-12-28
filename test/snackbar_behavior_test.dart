import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';

void main() {
  test('Dark theme SnackBarThemeData uses elevated dark surface, floating 12px radius, and emerald action', () {
    final dark = AppTheme.darkTheme();
    final sbTheme = dark.snackBarTheme;

    expect(sbTheme.behavior, SnackBarBehavior.floating);
    expect(sbTheme.backgroundColor, const Color(0xFF232730));
    expect(sbTheme.actionTextColor, AppTheme.emerald);
    expect(sbTheme.contentTextStyle?.color, AppTheme.darkTextPrimary);
    expect(sbTheme.shape, isA<RoundedRectangleBorder>());
    final shape = sbTheme.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(12));
  });

  testWidgets('AppSnackBar clears previous notifications (never stacks) and auto-dismisses after 3s even with SnackBarAction + accessibleNavigation', (tester) async {
    var undoTapped = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: MediaQuery(
          data: const MediaQueryData(accessibleNavigation: true),
          child: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => AppSnackBar.show(
                      context,
                      'Primeiro aviso',
                    ),
                    child: const Text('Show 1'),
                  ),
                  ElevatedButton(
                    onPressed: () => AppSnackBar.show(
                      context,
                      'Item removido',
                      action: SnackBarAction(
                        label: 'Desfazer',
                        onPressed: () => undoTapped = true,
                      ),
                    ),
                    child: const Text('Show Undo'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // Trigger first notification
    await tester.tap(find.text('Show 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Primeiro aviso'), findsOneWidget);

    // Immediately trigger second notification -> must replace without stacking
    await tester.tap(find.text('Show Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Primeiro aviso'), findsNothing);
    expect(find.text('Item removido'), findsOneWidget);
    expect(find.text('Desfazer'), findsOneWidget);

    // Even with accessibleNavigation=true and SnackBarAction, fallback 3s timer
    // MUST dismiss the SnackBar automatically so it never gets stuck on screen.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Item removido'), findsNothing);
    expect(undoTapped, isFalse);
  });
}
