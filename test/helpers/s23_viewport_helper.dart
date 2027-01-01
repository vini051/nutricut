import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Official reference viewport for Samsung Galaxy S23 base:
/// `1080 × 2340 px` @ `devicePixelRatio = 3.0` -> **`360 × 780 dp`**.
const Size kGalaxyS23PhysicalSize = Size(1080, 2340);
const double kGalaxyS23DevicePixelRatio = 3.0;
const Size kGalaxyS23LogicalSize = Size(360, 780);

/// Configures the [WidgetTester] view to match Samsung Galaxy S23 base
/// (`1080 × 2340 px`, `DPR 3.0` -> `360 × 780 dp`) and automatically restores
/// default test view metrics on tearDown.
void configureGalaxyS23Viewport(WidgetTester tester) {
  final view = tester.view;
  view.physicalSize = kGalaxyS23PhysicalSize;
  view.devicePixelRatio = kGalaxyS23DevicePixelRatio;
  addTearDown(() {
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });
}

/// Wraps [child] with explicit [MediaQuery] overrides for Samsung Galaxy S23
/// (`textScaler`, optional simulated keyboard `viewInsetsBottom`, and safe top
/// status bar padding) inside [MaterialApp].
Widget wrapInGalaxyS23App({
  required Widget child,
  required ThemeData theme,
  TextScaler textScaler = TextScaler.noScaling,
  double viewInsetsBottom = 0,
}) {
  return MaterialApp(
    theme: theme,
    builder: (context, appChild) {
      final base = MediaQuery.of(context);
      return MediaQuery(
        data: base.copyWith(
          textScaler: textScaler,
          viewInsets: EdgeInsets.only(bottom: viewInsetsBottom),
          padding: const EdgeInsets.only(top: 28, bottom: 16),
        ),
        child: appChild!,
      );
    },
    home: child,
  );
}
