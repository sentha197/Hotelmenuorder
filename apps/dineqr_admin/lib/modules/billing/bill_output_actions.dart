import 'dart:typed_data';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';

import '../../services/pdf_downloads.dart';
import '../../state/receipt_paper_controller.dart';
import '../../widgets/admin_widgets.dart';

/// `DQ-2026-00066.pdf`: the bill number, made safe for a file name.
String billPdfFileName(Invoice invoice) {
  final safe = invoice.billNumber
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return '${safe.isEmpty ? 'bill' : safe}.pdf';
}

/// The bill details' top-right actions:
/// - **Receipt** prints at once on the thermal roll chosen here: straight to
///   a connected thermal printer (ESC/POS), otherwise through the system
///   print dialog with a roll-sized page. No preview screen.
/// - **Save PDF** saves `<bill number>.pdf` onto the device.
/// Both stay on the bill details screen.
class BillOutputActions extends StatefulWidget {
  const BillOutputActions({super.key, required this.invoice});

  final Invoice invoice;

  @override
  State<BillOutputActions> createState() => _BillOutputActionsState();
}

enum _Busy { print, pdf }

class _BillOutputActionsState extends State<BillOutputActions> {
  _Busy? _busy;

  /// Refuses a bill with nothing on it, so no blank receipt or PDF is made.
  void _requireItems(Invoice invoice) {
    if (invoice.lines.isEmpty) {
      throw StateError('This bill has no items to print.');
    }
  }

  Future<void> _run(
    _Busy kind,
    Future<void> Function() action, {
    String? success,
  }) async {
    if (_busy != null) return;
    setState(() => _busy = kind);
    try {
      await runAdminAction(context, action, success: success);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _printReceipt() {
    final invoice = widget.invoice;
    final printer = context.read<ThermalPrinter>();
    final paper = context.read<ReceiptPaperController>().paper;
    return _run(
      _Busy.print,
      () async {
        _requireItems(invoice);
        if (printer.isAvailable) {
          await printer.printBytes(
            EscPosReceipt.encode(invoice, columns: paper.columns),
          );
          return;
        }
        // Compact roll receipt (no logo) as one page as long as the bill.
        final bytes = await ReceiptPdf.build(
          invoice,
          format: paper.pdfFormat,
          printedAt: DateTime.now(),
        );
        await Printing.layoutPdf(
          name: 'Receipt ${invoice.billNumber}',
          format: paper.pdfFormat,
          onLayout: (_) async => bytes,
        );
      },
      success: printer.isAvailable
          ? 'Receipt sent to the thermal printer'
          : null,
    );
  }

  Future<void> _savePdf() {
    final invoice = widget.invoice;
    final fileName = billPdfFileName(invoice);
    return _run(_Busy.pdf, () async {
      _requireItems(invoice);
      final Uint8List bytes = await ReceiptPdf.build(
        invoice,
        format: PdfPageFormat.a5,
        logoPng: await BrandAssets.logoPng(),
        printedAt: DateTime.now(),
      );
      final where = await PdfDownloads.save(bytes, fileName);
      if (where != null && mounted) {
        showAppSnackBar(
          context,
          'Saved $fileName to $where',
          icon: Icons.download_done_rounded,
          actionLabel: 'SHARE',
          onAction: () => FileExport.sharePdf(bytes, fileName),
          duration: const Duration(seconds: 5),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final paper = context.watch<ReceiptPaperController>();
    // Phones show icons; wider screens add the labels.
    final wide = MediaQuery.sizeOf(context).width >= 560;
    Widget action({
      required String label,
      required String tooltip,
      required IconData icon,
      required _Busy kind,
      required VoidCallback onPressed,
    }) {
      final busy = _busy == kind;
      final glyph = busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon);
      final enabled = _busy == null;
      if (!wide) {
        return IconButton(
          tooltip: tooltip,
          icon: glyph,
          onPressed: enabled ? onPressed : null,
        );
      }
      return Tooltip(
        message: tooltip,
        child: TextButton.icon(
          onPressed: enabled ? onPressed : null,
          icon: glyph,
          label: Text(label),
          style: TextButton.styleFrom(foregroundColor: AppColors.primary),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopupMenuButton<ReceiptPaper>(
          tooltip: 'Thermal paper width (${paper.paper.label})',
          icon: const Icon(Icons.straighten_rounded),
          initialValue: paper.paper,
          onSelected: paper.select,
          itemBuilder: (_) => [
            for (final option in ReceiptPaper.values)
              CheckedPopupMenuItem(
                value: option,
                checked: option == paper.paper,
                child: Text('${option.label} paper'),
              ),
          ],
        ),
        action(
          label: 'Receipt',
          tooltip: 'Print receipt (${paper.paper.label})',
          icon: Icons.print_rounded,
          kind: _Busy.print,
          onPressed: _printReceipt,
        ),
        action(
          label: 'Save PDF',
          tooltip: 'Save bill as PDF',
          icon: Icons.download_rounded,
          kind: _Busy.pdf,
          onPressed: _savePdf,
        ),
      ],
    );
  }
}
