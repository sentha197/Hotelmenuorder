import 'dart:typed_data';

import 'package:dineqr_admin/app/app.dart';
import 'package:dineqr_admin/app/dependencies.dart';
import 'package:dineqr_admin/modules/billing/admin_bill_detail_screen.dart';
import 'package:dineqr_admin/modules/billing/bill_output_actions.dart';
import 'package:dineqr_admin/state/receipt_paper_controller.dart';
import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_core/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

class _FakePrinter implements ThermalPrinter {
  final jobs = <Uint8List>[];

  @override
  bool get isAvailable => true;

  @override
  String get description => 'Test printer';

  @override
  Future<void> printBytes(Uint8List bytes) async => jobs.add(bytes);
}

void main() {
  test('the paper width is remembered on the device', () async {
    final store = MemoryStore();
    final paper = ReceiptPaperController(store);
    expect(paper.paper, ReceiptPaper.mm80);
    await paper.select(ReceiptPaper.mm58);
    expect(ReceiptPaperController(store).paper, ReceiptPaper.mm58);
    expect(ReceiptPaper.mm58.columns, 32);
    expect(ReceiptPaper.mm80.columns, 48);
  });

  testWidgets('Receipt prints straight to the thermal printer at the chosen '
      'width, without leaving the bill', (tester) async {
    usePhoneScreen(tester);
    final printer = _FakePrinter();
    final deps = await AdminDependencies.create(
      store: MemoryStore(),
      printer: printer,
      config: const AppConfig(demoMode: true),
      menuLatency: Duration.zero,
      orderLatency: Duration.zero,
      seedDemoData: false,
    );
    final order = (await tester.runAsync(
      () => placeTestOrder(deps.orders, {'butter_chicken': 2}, table: 3),
    ))!;
    final invoice = deps.billing.forOrder(order.id)!;
    expect(billPdfFileName(invoice), '${invoice.billNumber}.pdf');

    await deps.admin.signIn('cashier@dineqr.demo', DemoCredentials.password);
    await tester.pumpWidget(DineQrAdminApp(dependencies: deps));
    await settle(tester, 900);
    await settle(tester, 900);
    await tester.tap(find.text(invoice.billNumber).first);
    await settle(tester, 900);
    expect(find.byType(AdminBillDetailScreen), findsOneWidget);
    expect(find.byTooltip('Save bill as PDF'), findsOneWidget);

    // 58 mm paper, then Receipt.
    await tester.tap(find.byTooltip('Thermal paper width (80 mm)'));
    await settle(tester, 400);
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<ReceiptPaper>, '58 mm paper'),
    );
    await settle(tester, 400);
    expect(deps.receiptPaper.paper, ReceiptPaper.mm58);
    await tester.tap(find.byTooltip('Print receipt (58 mm)'));
    await settle(tester, 400);

    expect(printer.jobs, hasLength(1));
    expect(
      printer.jobs.single,
      EscPosReceipt.encode(invoice, columns: ReceiptPaper.mm58.columns),
    );
    expect(find.text('Receipt sent to the thermal printer'), findsOneWidget);
    // Still on the bill: no preview screen.
    expect(find.byType(AdminBillDetailScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
