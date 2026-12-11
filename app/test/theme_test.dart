import 'package:flutter_test/flutter_test.dart';
import 'package:pesowise_employee/core/prefs.dart';
import 'package:pesowise_employee/core/theme.dart';

void main() {
  test('Old Money recolours the app and switching back restores it', () {
    final blue = AppColors.primary;
    dashboardTheme.value = 'old-money';
    expect(AppColors.primary, isNot(blue));
    expect(buildTheme().colorScheme.primary, AppColors.primary);
    expect(buildTheme().scaffoldBackgroundColor, AppColors.page);
    dashboardTheme.value = 'default';
    expect(AppColors.primary, blue);
    expect(buildTheme().colorScheme.primary, blue);
  });
}
