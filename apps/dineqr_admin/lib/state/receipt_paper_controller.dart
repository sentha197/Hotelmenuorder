import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';

/// Thermal receipt rolls: 58 mm (32 characters a line) and 80 mm (48).
enum ReceiptPaper {
  mm80(80, 48),
  mm58(58, 32);

  const ReceiptPaper(this.millimetres, this.columns);

  final int millimetres;

  /// Characters per line in ESC/POS ([EscPosReceipt]).
  final int columns;

  String get label => '$millimetres mm';

  /// A roll page as long as the receipt, for the system print dialog.
  PdfPageFormat get pdfFormat => PdfPageFormat(
    millimetres * PdfPageFormat.mm,
    double.infinity,
    marginAll: 2 * PdfPageFormat.mm,
  );
}

/// The thermal roll width this device prints receipts on, saved on the
/// device (80 mm until 58 mm is chosen).
class ReceiptPaperController extends ChangeNotifier {
  ReceiptPaperController(this._store)
    : _paper = _store.read(storageKey) == ReceiptPaper.mm58.name
          ? ReceiptPaper.mm58
          : ReceiptPaper.mm80;

  static const storageKey = 'admin.receiptPaper';

  final KeyValueStore _store;
  ReceiptPaper _paper;

  ReceiptPaper get paper => _paper;

  Future<void> select(ReceiptPaper paper) async {
    if (paper == _paper) return;
    _paper = paper;
    notifyListeners();
    await _store.write(storageKey, paper.name);
  }
}
