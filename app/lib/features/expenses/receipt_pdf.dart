import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/session.dart' show session;
import '../../widgets/ui.dart';
import 'common.dart';

/// The website's "EXPENSE RECEIPT" page; [print] is the Print Receipt variant (larger type).
Future<void> printExpenseReceipt(Json expense, List<Json> attachments, {required bool print}) async {
  pw.ThemeData? theme;
  var rupee = true;
  try {
    // Fonts with the rupee sign and Indic scripts; downloaded once by `printing`.
    theme = pw.ThemeData.withFont(
      base: await PdfGoogleFonts.notoSansRegular(),
      bold: await PdfGoogleFonts.notoSansBold(),
      fontFallback: [
        await PdfGoogleFonts.notoSansDevanagariRegular(),
        await PdfGoogleFonts.notoSansGujaratiRegular(),
      ],
    );
  } catch (e) {
    debugPrint('PDF fonts: $e');
    rupee = false;
  }

  final status = '${expense['status'] ?? ''}';
  final grey = PdfColor.fromHex('#666666');
  final badge = switch (status) {
    'submitted' => ('#fef3c7', '#92400e'),
    'verified' => ('#dbeafe', '#1e40af'),
    'approved' => ('#d1fae5', '#065f46'),
    'rejected' => ('#fee2e2', '#991b1b'),
    _ => ('#ffffff', '#000000'),
  };
  var amount = formatINR(toNum(expense['total_amount']));
  if (!rupee) amount = amount.replaceAll('₹', 'Rs. ');

  pw.Widget row(String label, pw.Widget value) => pw.Container(
        padding: pw.EdgeInsets.symmetric(vertical: print ? 8 : 6),
        decoration: pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColor.fromHex('#e5e7eb')))),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(label, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: grey)),
          pw.SizedBox(width: 16),
          pw.Expanded(child: pw.Align(alignment: pw.Alignment.centerRight, child: value)),
        ]),
      );
  pw.Widget text(Object? v) => pw.Text('${v ?? ''}', textAlign: pw.TextAlign.right);
  pw.Widget section(String title) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 18, bottom: 6),
        padding: const pw.EdgeInsets.only(bottom: 4),
        width: double.infinity,
        decoration: pw.BoxDecoration(
            border: pw.Border(
                bottom: pw.BorderSide(color: print ? PdfColors.black : PdfColors.grey400, width: print ? 1.5 : 1))),
        child: pw.Text(title, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: print ? 14 : 12)),
      );

  final doc = pw.Document(theme: theme);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: pw.EdgeInsets.all((print ? 15 : 20) * PdfPageFormat.mm),
    build: (_) => [
      pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.only(bottom: 14),
        decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(width: 1.5))),
        child: pw.Column(children: [
          pw.Text('EXPENSE RECEIPT', style: pw.TextStyle(fontSize: print ? 22 : 19, fontWeight: pw.FontWeight.bold)),
          if (session.organization?['name'] != null)
            pw.Text('${session.organization!['name']}',
                style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          pw.Text('PesoWise - Powered by Unimisk', style: pw.TextStyle(color: grey)),
        ]),
      ),
      section('Expense Details'),
      row('Transaction #:', text(expense['transaction_number'] ?? 'N/A')),
      row('Title:', text(expense['title'])),
      row('Destination:', text(expense['destination'])),
      row('Date of Expense:', text(formatDate(expense['trip_start']))),
      if ('${expense['purpose'] ?? ''}'.isNotEmpty) row('Purpose:', text(expense['purpose'])),
      row('Category:', text('${expense['category'] ?? ''}'.isEmpty ? 'N/A' : expense['category'])),
      row(
        'Status:',
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: pw.BoxDecoration(color: PdfColor.fromHex(badge.$1), borderRadius: pw.BorderRadius.circular(10)),
          child: pw.Text(status.toUpperCase(),
              style: pw.TextStyle(color: PdfColor.fromHex(badge.$2), fontWeight: pw.FontWeight.bold, fontSize: 10)),
        ),
      ),
      section('Employee Information'),
      row('Employee Name:', text(expense['user_name'])),
      row('Email:', text(expense['user_email'])),
      if (expense['assigned_engineer_name'] != null) row('Assigned Manager:', text(expense['assigned_engineer_name'])),
      section('Amount'),
      row(
        'Total Amount:',
        pw.Text(amount,
            style: pw.TextStyle(
                fontSize: print ? 24 : 19, fontWeight: pw.FontWeight.bold, color: PdfColor.fromHex('#2563eb'))),
      ),
      if (attachments.isNotEmpty) ...[
        section('Attachments'),
        for (final a in attachments)
          pw.Container(
            width: double.infinity,
            margin: const pw.EdgeInsets.symmetric(vertical: 3),
            padding: const pw.EdgeInsets.all(8),
            color: PdfColor.fromHex('#f9fafb'),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('${a['filename']}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
              pw.Text('${a['content_type']} • ${formatDate(a['created_at'])}', style: const pw.TextStyle(fontSize: 9)),
            ]),
          ),
      ],
      if ('${expense['admin_comment'] ?? ''}'.isNotEmpty) ...[
        section('Admin Comments'),
        pw.Text('${expense['admin_comment']}'),
      ],
      pw.SizedBox(height: 30),
      pw.Divider(thickness: 1.5),
      pw.Center(
          child: pw.Text('Generated on ${dateTimeAt(DateTime.now())}',
              style: pw.TextStyle(color: grey, fontSize: 10))),
      pw.Center(
          child: pw.Text('This is a computer-generated receipt.', style: pw.TextStyle(color: grey, fontSize: 10))),
    ],
  ));
  await Printing.layoutPdf(name: 'Expense Receipt - ${expense['title']}', onLayout: (_) => doc.save());
}
