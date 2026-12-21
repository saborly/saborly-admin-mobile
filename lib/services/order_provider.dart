// providers/order_provider.dart
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Saborly_admin/services/api_service.dart';
import 'package:Saborly_admin/services/firebase_messaging_service.dart';
import 'package:Saborly_admin/services/new_order_automation.dart';
import 'package:Saborly_admin/services/order_print_service.dart';
import 'package:Saborly_admin/services/spain_time.dart';

class OrderProvider with ChangeNotifier {
  List<Map<String, dynamic>> _orders = [];
  Map<String, int> _statusCounts = {};
  Map<String, List<Map<String, dynamic>>> _ordersByStatus = {};
  bool _isLoading = false;
  String? _error;
  
  bool _autoPrintEnabled = true;
  bool _autoAcceptEnabled = false;
  static const _autoPrintKey = 'auto_print';
  static const _autoAcceptKey = 'auto_accept';
  static const _printedKey = 'printed_order_ids';

  OrderProvider() {
    _restorePreferences();
  }

  Future<void> _restorePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    _autoPrintEnabled = prefs.getBool(_autoPrintKey) ?? _autoPrintEnabled;
    _autoAcceptEnabled = prefs.getBool(_autoAcceptKey) ?? _autoAcceptEnabled;
    notifyListeners();
  }

  /// A message about something that didn't happen automatically; the orders
  /// screen shows it and then clears it.
  String? _notice;
  String? get notice => _notice;
  void clearNotice() => _notice = null;

  /// The server's reason when the last status change was refused.
  String? _statusError;
  String? get statusError => _statusError;

  late final NewOrderAutomation _automation = NewOrderAutomation(
    fetchOrder: loadOrderDetails,
    accept: (id) => updateOrderStatus(id, 'confirmed'),
    printTicket: OrderPrintService.printOrder,
    printedIds: () async =>
        (await SharedPreferences.getInstance()).getStringList(_printedKey) ?? const [],
    savePrintedIds: (ids) async =>
        (await SharedPreferences.getInstance()).setStringList(_printedKey, ids),
    report: (message) {
      _notice = message;
      notifyListeners();
    },
  );

  Future<void> _automate(String orderId) =>
      _automation.handle(orderId, autoAccept: _autoAcceptEnabled, autoPrint: _autoPrintEnabled);

  List<Map<String, dynamic>> get orders => _orders;

  Map<String, int> get statusCounts => _statusCounts;

  Map<String, List<Map<String, dynamic>>> get ordersByStatus => _ordersByStatus;


  bool get isLoading => _isLoading;
  String? get error => _error;
  bool get autoPrintEnabled => _autoPrintEnabled;
  bool get autoAcceptEnabled => _autoAcceptEnabled;

  List<Map<String, dynamic>> getOrdersByStatus(String status) {
    return _ordersByStatus[status] ?? [];
  }

  int getStatusCount(String status) {
    return _statusCounts[status] ?? 0;
  }

  void toggleAutoPrint(bool value) {
    _autoPrintEnabled = value;
    notifyListeners();
    SharedPreferences.getInstance().then((p) => p.setBool(_autoPrintKey, value));
  }

  void toggleAutoAccept(bool value) {
    _autoAcceptEnabled = value;
    notifyListeners();
    SharedPreferences.getInstance().then((p) => p.setBool(_autoAcceptKey, value));
  }

  // Pending orders already known to this screen; null until the first load.
  Set<String>? _knownPending;
  int? _loadingGeneration;
  // Raised when the branch or account changes, so slower answers are dropped.
  int _generation = 0;
  Map<String, dynamic>? _todayFromServer;

  /// Forget everything about the previous branch or account.
  void reset() {
    _generation++;
    _orders = [];
    _activeDeliveries = [];
    _availableDrivers = [];
    _knownPending = null;
    _todayFromServer = null;
    _error = null;
    _isLoading = false;
    _organizeOrders();
    notifyListeners();
  }

  /// `silent` is the background refresh: no spinner, keeps the list on errors.
  Future<void> loadOrders({String? status, bool silent = false}) async {
    final generation = _generation;
    if (_loadingGeneration == generation) return;
    _loadingGeneration = generation;
    if (!silent) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }

    try {
      final data = await ApiService.instance.getOrders(status: status, limit: 50);
      final orders = List<Map<String, dynamic>>.from(data);
      var arrived = <String>{};
      Map<String, dynamic>? today;
      if (status == null) {
        // Older pending orders must never drop off behind newer ones.
        final pending = List<Map<String, dynamic>>.from(
            await ApiService.instance.getOrders(status: 'pending', limit: 50));
        final ids = orders.map((o) => o['_id']).toSet();
        orders.addAll(pending.where((o) => !ids.contains(o['_id'])));

        final pendingIds = pending.map((o) => '${o['_id']}').toSet();
        if (generation != _generation) return;
        arrived = _knownPending == null ? {} : pendingIds.difference(_knownPending!);
        _knownPending = pendingIds;
        today = await _fetchTodayStats();
      }
      if (generation != _generation) return;
      _orders = orders;
      if (status == null) _todayFromServer = today;
      _organizeOrders();
      _error = null;
      // An order found by this check (its push never arrived) still rings,
      // and is accepted and printed like any other.
      if (arrived.isNotEmpty) {
        FirebaseMessagingService.startOrderSound();
        for (final id in arrived) {
          _automate(id);
        }
      }
    } catch (e) {
      if (generation != _generation) return;
      _error = e.toString();
      debugPrint('Error loading orders: $e');
    } finally {
      if (_loadingGeneration == generation) _loadingGeneration = null;
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Today's totals counted by the server: the list here only holds the newest
  /// orders, so adding those up came out low on a busy day.
  Future<Map<String, dynamic>?> _fetchTodayStats() async {
    try {
      final today = spainDate(DateTime.now());
      return await ApiService.instance.getOrderStats(startDate: today, endDate: today);
    } catch (e) {
      debugPrint('Could not load today\'s totals: $e');
      return null;
    }
  }

  // ==================== LIVE DELIVERIES / DRIVERS ====================

  List<Map<String, dynamic>> _activeDeliveries = [];
  List<Map<String, dynamic>> _availableDrivers = [];
  bool _deliveriesLoading = false;

  List<Map<String, dynamic>> get activeDeliveries => _activeDeliveries;
  List<Map<String, dynamic>> get availableDrivers => _availableDrivers;
  bool get deliveriesLoading => _deliveriesLoading;

  Future<void> loadActiveDeliveries() async {
    _deliveriesLoading = true;
    notifyListeners();
    try {
      final data = await ApiService.instance.getActiveDeliveries();
      _activeDeliveries = List<Map<String, dynamic>>.from(data);
    } catch (e) {
      debugPrint('Error loading active deliveries: $e');
    } finally {
      _deliveriesLoading = false;
      notifyListeners();
    }
  }

  /// Replaces the active-deliveries list from a `branch:active_deliveries_update`
  /// socket payload — called by LiveDeliveriesScreen, keeps this provider as
  /// the single source of truth regardless of REST vs. socket origin.
  void applyActiveDeliveriesUpdate(List<dynamic> orders) {
    _activeDeliveries = List<Map<String, dynamic>>.from(orders);
    notifyListeners();
  }

  Future<void> loadAvailableDrivers() async {
    try {
      final data = await ApiService.instance.getAvailableDrivers();
      _availableDrivers = List<Map<String, dynamic>>.from(data);
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading available drivers: $e');
    }
  }

  /// Returns null on success, or an error message to show the admin.
  Future<String?> createDriver({
    required String firstName,
    required String lastName,
    required String email,
    required String phone,
    required String password,
    String? vehicleType,
  }) async {
    try {
      await ApiService.instance.createDriver(
        firstName: firstName,
        lastName: lastName,
        email: email,
        phone: phone,
        password: password,
        vehicleType: vehicleType,
      );
      await loadAvailableDrivers();
      return null;
    } catch (e) {
      debugPrint('Error creating driver: $e');
      return e.toString();
    }
  }

  Future<bool> assignDriver(String orderId, String driverId) async {
    try {
      await ApiService.instance.assignDriver(orderId: orderId, driverId: driverId);
      return true;
    } catch (e) {
      debugPrint('Error assigning driver: $e');
      _error = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<Map<String, dynamic>?> loadOrderDetails(String orderId) async {
    try {
      return await ApiService.instance.getOrderDetails(orderId);
    } catch (e) {
      debugPrint('Error loading order details: $e');
      return null;
    }
  }

  Future<bool> updateOrderStatus(String orderId, String newStatus) async {
    try {
      await ApiService.instance.updateOrderStatus(
        orderId: orderId,
        status: newStatus,
      );
      _statusError = null;

      final index = _orders.indexWhere((o) => o['_id'] == orderId);
      if (index != -1) {
        _orders[index]['status'] = newStatus;
        _organizeOrders();
        notifyListeners();
      }

      return true;
    } catch (e) {
      debugPrint('Error updating order status: $e');
      _statusError = e.toString();
      return false;
    }
  }

  /// A push said a new order arrived.
  Future<void> addNewOrder(Map<String, dynamic> order) async {
    final id = '${order['_id'] ?? ''}';
    if (id.isEmpty) return;
    final generation = _generation;
    final full = await loadOrderDetails(id);
    if (generation != _generation) return;

    _orders.removeWhere((o) => o['_id'] == id);
    _orders.insert(0, full ?? order);
    _knownPending?.add(id); // the 30-second check must not ring it again
    _organizeOrders();
    notifyListeners();

    await _automate(id);
  }

  void _organizeOrders() {
    _statusCounts = {};
    _ordersByStatus = {
      'pending': [],
      'confirmed': [],
      'preparing': [],
      'ready': [],
      'delivered':[],
      'completed': [],
      'cancelled': [],
    };

    for (var order in _orders) {
      final status = order['status'] as String;
      _statusCounts[status] = (_statusCounts[status] ?? 0) + 1;
      
      if (_ordersByStatus.containsKey(status)) {
        _ordersByStatus[status]!.add(order);
      }
    }
  }

  Map<String, dynamic> getTodayStats() {
    final today = spainDate(DateTime.now());

    final todayOrders = _orders.where((order) {
      final created = DateTime.tryParse('${order['createdAt']}');
      return created != null && spainDate(created) == today;
    }).toList();

    int countOf(String status) => todayOrders.where((o) => o['status'] == status).length;
    final delivered = countOf('delivered');
    final listedRevenue = todayOrders
        .where((o) => !const ['cancelled', 'refunded', 'failed-delivery'].contains(o['status']))
        .fold<double>(0, (sum, o) => sum + ((o['total'] is num) ? (o['total'] as num).toDouble() : 0));
    final server = _todayFromServer;
    int fromServer(String key, int fallback) => (server?[key] as num?)?.toInt() ?? fallback;

    return {
      'totalOrders': fromServer('totalOrders', todayOrders.length),
      'completedOrders': fromServer('completedOrders', delivered),
      'revenue': (server?['totalRevenue'] as num?)?.toDouble() ?? listedRevenue,
      'pendingOrders': fromServer('pendingOrders', countOf('pending')),
      'preparingOrders': countOf('preparing'),
      'deliveredCount': fromServer('completedOrders', delivered),
    };
  }

}