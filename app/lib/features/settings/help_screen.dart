import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'web_widgets.dart';

const _indigo500 = Color(0xFF6366F1);
const _gray400 = Color(0xFF9CA3AF);
const _gray500 = Color(0xFF6B7280);
const _gray700 = Color(0xFF374151);

const _legal = [
  (Icons.verified_user_outlined, 'Privacy Policy', '/privacy', 'How we collect, use, and protect your data'),
  (Icons.description_outlined, 'Terms & Conditions', '/toc', 'Terms governing your use of PesoWise'),
  (Icons.cookie_outlined, 'Cookie Policy', '/cookies', 'How we use cookies and tracking'),
  (Icons.error_outline, 'Disclaimer', '/disclaimer', 'Limitations of liability and warranty'),
  (Icons.visibility_outlined, 'Activity Insights Notice', '/legal/activity-insights', 'What is tracked when Activity Insights is enabled'),
  (Icons.description_outlined, 'Data Processing Policy', '/legal/data-processing', "How PesoWise processes your organisation's data"),
  (Icons.balance, 'Data Rights & Grievance', '/legal/data-rights', 'How to request access, correction, deletion, or raise a grievance'),
];

/// HelpTutorial.tsx with the employee manual from the website's help.json.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  static bool _allowed(Object? entry) {
    final required = (entry as Map)['requiresFeatures'] as List?;
    return required == null || required.every((k) => session.hasFlag('$k'));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([session, I18n.instance]),
        builder: (context, _) {
          final sectionsRaw = I18n.instance.node('help:employee.sections');
          final linksRaw = I18n.instance.node('help:employee.quickLinks');
          final sections = [
            if (sectionsRaw is Map)
              for (final s in sectionsRaw.values)
                if (_allowed(s)) s as Map,
          ];
          final links = [
            if (linksRaw is List)
              for (final l in linksRaw)
                if (_allowed(l)) l as Map,
          ];
          return AppPage(children: [
            _header(context, links),
            const SizedBox(height: 24),
            for (final (i, s) in sections.indexed) ...[
              if (i > 0) const SizedBox(height: 16),
              _section(i + 1, s),
            ],
            const SizedBox(height: 24),
            _legalCard(),
          ]);
        },
      );

  /// Gradient indigo-600 to blue-600 title block over the quick links.
  Widget _header(BuildContext context, List<Map> links) => Card(
        elevation: 8,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF4F46E5), Color(0xFF2563EB)])),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('help:employee.displayName'), style: const TextStyle(color: Colors.white, fontSize: 20, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: -0.6)),
                  const SizedBox(height: 8),
                  Text(t('help:employee.summary'), style: const TextStyle(color: Color(0xFFE0E7FF), fontSize: 14, height: 1.4)),
                ]),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(99)),
                  child: Text(t('help:ui.lastUpdated', {'date': t('help:employee.lastUpdated')}), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('help:ui.quickLinks').toUpperCase(), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0.35, color: _gray700)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final l in links)
                  l['route'] != null
                      ? OutlinedButton(
                          style: OutlinedButton.styleFrom(minimumSize: const Size(36, 36), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
                          onPressed: () => context.go('${l['route']}'),
                          child: Text('${l['label']}'),
                        )
                      : _outlineBadge('${l['label']}'),
              ]),
            ]),
          ),
        ]),
      );

  Widget _outlineBadge(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(99)),
        child: Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      );

  Widget _section(int number, Map section) => Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              _outlineBadge('$number'),
              const SizedBox(width: 12),
              Expanded(child: Text('${section['title']}', style: const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w600, letterSpacing: -0.4))),
            ]),
            const SizedBox(height: 8),
            for (final (i, p) in ((section['paragraphs'] as List?) ?? const []).indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Padding(padding: EdgeInsets.only(top: 8, right: 10), child: CircleAvatar(radius: 3, backgroundColor: _indigo500)),
                  Expanded(child: Text('$p', style: const TextStyle(fontSize: 14, height: 24 / 14, color: _gray700))),
                ]),
              ),
          ]),
        ),
      );

  Widget _legalCard() => WebCard(
        title: 'Legal & Privacy',
        icon: Icons.verified_user_outlined,
        iconSize: 20,
        iconColor: _indigo500,
        headerBottom: 8,
        description: 'Your rights, our policies, and how your data is handled on PesoWise.',
        descriptionStyle: const TextStyle(fontSize: 14, height: 1.4, color: _gray500),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          LayoutBuilder(
            builder: (context, box) {
              // Two columns from the website's sm breakpoint.
              final two = MediaQuery.sizeOf(context).width >= 640;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final (icon, label, path, description) in _legal)
                  SizedBox(width: two ? (box.maxWidth - 8) / 2 : box.maxWidth, child: _legalTile(icon, label, path, description)),
              ]);
            },
          ),
          const SizedBox(height: 12),
          const Text('These pages are publicly accessible. Links open in a new tab.', style: TextStyle(fontSize: 12, color: _gray400)),
        ]),
      );

  Widget _legalTile(IconData icon, String label, String path, String description) => Material(
        color: const Color(0xFFF9FAFB),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: const BorderSide(color: Color(0xFFF3F4F6))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => launchUrl(Uri.parse('https://pesowise.unimisk.com$path'), mode: LaunchMode.externalApplication),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 2, right: 12), child: Icon(icon, size: 16, color: _indigo500)),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Color(0xFF1F2937))),
                  const SizedBox(height: 2),
                  Text(description, style: const TextStyle(fontSize: 12, color: _gray500)),
                ]),
              ),
            ]),
          ),
        ),
      );
}
