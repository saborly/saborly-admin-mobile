/// What happens by itself when a new order shows up: auto-accept and
/// auto-print. Kept free of plugins and screens so it can be tested.
class NewOrderAutomation {
  NewOrderAutomation({
    required this.fetchOrder,
    required this.accept,
    required this.printTicket,
    required this.printedIds,
    required this.savePrintedIds,
    required this.report,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The full order from the server, or null if it can't be fetched.
  final Future<Map<String, dynamic>?> Function(String id) fetchOrder;
  final Future<bool> Function(String id) accept;

  /// Returns false if the ticket was not printed (for example, cancelled).
  final Future<bool> Function(Map<String, dynamic> order) printTicket;
  final Future<List<String>> Function() printedIds;
  final Future<void> Function(List<String> ids) savePrintedIds;

  /// Something staff need to know, such as a ticket that did not print.
  final void Function(String message) report;
  final DateTime Function() _now;

  /// Older orders found later (say, after the app was closed overnight) are
  /// left for staff to handle.
  static const Duration freshFor = Duration(minutes: 30);
  static const int _remembered = 300;

  final Set<String> _handled = {};
  Future<void> _printQueue = Future.value();

  /// Safe to call again for the same order: a push, the 30-second check and a
  /// tapped notification can all report it. Returns when accepting is done;
  /// printing carries on in its own queue so it never holds up accepting.
  Future<void> handle(String orderId, {required bool autoAccept, required bool autoPrint}) async {
    if (orderId.isEmpty || (!autoAccept && !autoPrint) || !_handled.add(orderId)) return;

    final order = await fetchOrder(orderId);
    final items = order?['items'];
    if (order == null || items is! List || items.isEmpty) {
      _handled.remove(orderId); // try again on the next report of it
      report("A new order couldn't be loaded, so it was not printed or accepted automatically.");
      return;
    }
    final created = DateTime.tryParse('${order['createdAt']}');
    if (created != null && _now().difference(created) > freshFor) return;
    final status = '${order['status']}';
    if (status == 'cancelled' || status == 'delivered') return;

    if (autoPrint) _queuePrint(orderId, order);
    if (autoAccept && status == 'pending' && !await accept(orderId)) {
      report('Order ${order['orderNumber'] ?? ''} could not be accepted automatically. Please accept it yourself.');
    }
  }

  /// One print screen at a time, and never the same ticket twice.
  void _queuePrint(String orderId, Map<String, dynamic> order) {
    _printQueue = _printQueue.then((_) async {
      try {
        final printed = await printedIds();
        if (printed.contains(orderId)) return;
        if (await printTicket(order)) {
          final all = [...printed, orderId];
          await savePrintedIds(all.length > _remembered ? all.sublist(all.length - _remembered) : all);
        } else {
          report('Order ${order['orderNumber'] ?? ''} was not printed.');
        }
      } catch (e) {
        report('Order ${order['orderNumber'] ?? ''} was not printed: $e');
      }
    });
  }

  /// Completes when everything queued so far has printed (used by tests).
  Future<void> get printingDone => _printQueue;
}
