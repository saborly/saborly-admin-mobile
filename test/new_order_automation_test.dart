import 'dart:async';

import 'package:Saborly_admin/services/new_order_automation.dart';
import 'package:Saborly_admin/services/spain_time.dart';
import 'package:flutter_test/flutter_test.dart';

class Shop {
  final accepted = <String>[];
  final tickets = <String>[];
  final messages = <String>[];
  var stored = <String>[];
  var status = 'pending';
  var items = <Object>[{'quantity': 1}];
  var createdAt = DateTime.utc(2026, 12, 10, 12);
  bool offline = false;
  bool printerCancels = false;
  /// Set to keep the print screen open.
  Completer<void>? printScreen;

  late final automation = NewOrderAutomation(
    fetchOrder: (id) async => offline
        ? null
        : {'_id': id, 'orderNumber': id, 'status': status, 'items': items, 'createdAt': createdAt.toIso8601String()},
    accept: (id) async {
      accepted.add(id);
      return true;
    },
    printTicket: (order) async {
      await printScreen?.future;
      if (printerCancels) return false;
      tickets.add('${order['_id']}');
      return true;
    },
    printedIds: () async => stored,
    savePrintedIds: (ids) async => stored = ids,
    report: messages.add,
    now: () => DateTime.utc(2026, 12, 10, 12, 5),
  );
}

void main() {
  test('an open print screen does not hold up accepting', () async {
    final shop = Shop()..printScreen = Completer<void>();
    await shop.automation.handle('a', autoAccept: true, autoPrint: true);
    await shop.automation.handle('b', autoAccept: true, autoPrint: true);
    expect(shop.accepted, ['a', 'b']);
    expect(shop.tickets, isEmpty);
    shop.printScreen!.complete();
    await shop.automation.printingDone;
    expect(shop.tickets, ['a', 'b']);
  });

  test('the same order reported three times is handled once', () async {
    final shop = Shop();
    await Future.wait([
      for (var i = 0; i < 3; i++) shop.automation.handle('a', autoAccept: true, autoPrint: true),
    ]);
    await shop.automation.printingDone;
    expect(shop.accepted, ['a']);
    expect(shop.tickets, ['a']);
  });

  test('a ticket already printed before a restart is not printed again', () async {
    final shop = Shop()..stored = ['a'];
    await shop.automation.handle('a', autoAccept: false, autoPrint: true);
    await shop.automation.printingDone;
    expect(shop.tickets, isEmpty);
  });

  test('no partial ticket: without the full order nothing prints, and it is retried', () async {
    final shop = Shop()..offline = true;
    await shop.automation.handle('a', autoAccept: true, autoPrint: true);
    expect(shop.accepted, isEmpty);
    expect(shop.messages, hasLength(1));
    shop.offline = false;
    shop.items = [];
    await shop.automation.handle('a', autoAccept: true, autoPrint: true);
    expect(shop.tickets, isEmpty);
    shop.items = [{'quantity': 1}];
    await shop.automation.handle('a', autoAccept: true, autoPrint: true);
    await shop.automation.printingDone;
    expect(shop.tickets, ['a']);
    expect(shop.accepted, ['a']);
  });

  test('a cancelled print is reported and not remembered as printed', () async {
    final shop = Shop()..printerCancels = true;
    await shop.automation.handle('a', autoAccept: false, autoPrint: true);
    await shop.automation.printingDone;
    expect(shop.stored, isEmpty);
    expect(shop.messages.single, contains('not printed'));
  });

  test('old, closed or already accepted orders are left alone', () async {
    final old = Shop()..createdAt = DateTime.utc(2026, 12, 10, 10);
    await old.automation.handle('a', autoAccept: true, autoPrint: true);
    final cancelled = Shop()..status = 'cancelled';
    await cancelled.automation.handle('a', autoAccept: true, autoPrint: true);
    final confirmed = Shop()..status = 'confirmed';
    await confirmed.automation.handle('a', autoAccept: true, autoPrint: false);
    await old.automation.printingDone;
    expect([...old.tickets, ...old.accepted, ...cancelled.tickets, ...cancelled.accepted, ...confirmed.accepted], isEmpty);
  });

  test('Spain time in winter and summer, and across both clock changes', () {
    String at(String utc) => toSpain(DateTime.parse(utc)).toIso8601String().substring(0, 16);
    expect(at('2026-12-31T23:15:00Z'), '2027-01-01T00:15');
    expect(at('2026-07-10T10:00:00Z'), '2026-07-10T12:00');
    expect(at('2026-03-29T00:59:00Z'), '2026-03-29T01:59');
    expect(at('2026-03-29T01:00:00Z'), '2026-03-29T03:00');
    expect(at('2026-10-25T00:59:00Z'), '2026-10-25T02:59');
    expect(at('2026-10-25T01:00:00Z'), '2026-10-25T02:00');
    expect(spainDate(DateTime.utc(2026, 12, 10, 23, 30)), '2026-12-11');
  });
}
