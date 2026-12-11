import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import 'core/env.dart';
import 'core/i18n.dart';
import 'core/prefs.dart';
import 'core/session.dart';
import 'core/theme.dart';
import 'router.dart';
import 'widgets/intro.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await I18n.instance.init();
  await initializeDateFormatting();
  await loadPrefs();
  dashboardTheme.addListener(_repaintAll);
  await Supabase.initialize(url: Env.supabaseUrl, publishableKey: Env.supabaseAnonKey);
  Session.instance.init();
  runApp(const PesoWiseApp());
}

/// Colours are read while building and painting, so a theme change has to
/// rebuild and repaint everything already on screen.
void _repaintAll() => WidgetsBinding.instance.addPostFrameCallback((_) {
      void visit(Element element) {
        element.markNeedsBuild();
        final render = element.renderObject;
        render?.markNeedsPaint();
        element.visitChildren(visit);
      }

      WidgetsBinding.instance.rootElement?.visitChildren(visit);
    });

class PesoWiseApp extends StatelessWidget {
  const PesoWiseApp({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([I18n.instance, dashboardTheme]),
        builder: (context, _) => MaterialApp.router(
          title: 'PesoWise',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(),
          locale: Locale(I18n.instance.lang),
          supportedLocales: [for (final l in I18n.languages.keys) Locale(l)],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          routerConfig: router,
          // Large system text crowded the screens: follow it only a little.
          builder: (context, child) => MediaQuery.withClampedTextScaling(maxScaleFactor: 1.05, child: IntroOverlay(child: child!)),
        ),
      );
}
