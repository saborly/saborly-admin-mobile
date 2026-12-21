import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:math';

class ApiService {
  static final ApiService instance = ApiService._internal();
  factory ApiService() => instance;

  final Dio _dio = Dio(
    BaseOptions(
      baseUrl: 'https://api.saborly.es/api/v1',
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      headers: {
        'Content-Type': 'application/json',
      },
    ),
  );

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  String? _authToken;
  String? _branchId;

  /// Called whenever a request comes back 401 (token missing/expired/invalid).
  /// The app wires this up to clear session state and route to login.
  void Function()? onUnauthorized;

  // lib/services/api_service.dart

  ApiService._internal() {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        // ONLY attach if not null and not empty
        if (_authToken != null && _authToken!.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $_authToken';
        }

        // ONLY attach branch ID for non-public routes
        if (_branchId != null &&
            _branchId!.isNotEmpty &&
            !options.path.contains('public')) {
          options.headers['X-Branch-Id'] = _branchId;
        }

        if (kDebugMode) debugPrint('🌐 Request: ${options.method} ${options.path}');
        return handler.next(options);
      },
      onError: (DioException e, handler) {
        if (kDebugMode) debugPrint('❌ API Error: ${e.response?.statusCode} - ${e.message}');
        if (e.response?.statusCode == 401 &&
            !e.requestOptions.path.contains('/auth/logout')) {
          setAuthToken(null);
          setBranchId(null);
          onUnauthorized?.call();
        }
        return handler.next(e);
      },
    ));
  }

  // Initialize from storage
  Future<void> initialize() async {
    _authToken = await _storage.read(key: 'auth_token');
    _branchId = await _storage.read(key: 'branch_id');
  }

  void setAuthToken(String? token) {
    _authToken = token;
    if (token != null) {
      _storage.write(key: 'auth_token', value: token);
    } else {
      _storage.delete(key: 'auth_token');
    }
  }

// Change 'void' to 'Future<void>' and add 'async'
  Future<void> setBranchId(String? id) async {
    _branchId = id;
    if (id != null) {
      await _storage.write(key: 'branch_id', value: id);
    } else {
      await _storage.delete(key: 'branch_id');
    }
  }

  String? get authToken => _authToken;
  String? get branchId => _branchId;

  // ==================== AUTH ENDPOINTS ====================

  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    required String branchId,
  }) async {
    try {
      final response = await _dio.post(
        '/auth/login',
        data: {
          'email': email,
          'password': password,
          'branchId': branchId,
        },
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }
// lib/services/api_service.dart

// Add this alongside your other methods:
  Future<Map<String, dynamic>> getBranches() async {
    try {
      final response = await _dio.get('/branches');
      if (response.data is List) {
        return {'branches': response.data};
      }
      return response.data as Map<String, dynamic>;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

// Also updating getPublicBranches to return a Map for consistency
// Change return type to Future<Map<String, dynamic>>
  Future<Map<String, dynamic>> getPublicBranches() async {
    try {
      final response = await _dio.get('/branches/public');
      if (response.data is List) {
        return {'branches': response.data};
      }
      return response.data as Map<String, dynamic>;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getProfile() async {
    try {
      final response = await _dio.get('/auth/profile');
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> logout() async {
    try {
      await _dio.post('/auth/logout');
    } on DioException catch (e) {
      // 401/403 just means the session was already invalid server-side;
      // that's still a successful logout from the client's perspective.
      if (e.response?.statusCode != 401 && e.response?.statusCode != 403) {
        rethrow;
      }
    } finally {
      setAuthToken(null);
      setBranchId(null);
      await _safeDeleteAll();
    }
  }

  Future<void> _safeDeleteAll() async {
    try {
      await _storage.deleteAll();
    } catch (_) {
      // Old data was encrypted with Android Keystore (before encryptedSharedPreferences migration).
      // Fall back to deleting with the legacy options so logout always succeeds.
      try {
        const legacyStorage = FlutterSecureStorage();
        await legacyStorage.deleteAll();
      } catch (e) {
        debugPrint('Logout storage clear failed: $e');
      }
    }
  }

  /// A random id for this installation. Every install used to register as
  /// 'admin_device', so logging in on a second device silenced the first.
  Future<String> pushDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('push_device_id');
    if (id == null || id.isEmpty) {
      final random = Random.secure();
      id = 'admin-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
      await prefs.setString('push_device_id', id);
    }
    return id;
  }

  /// Stop the server pushing new orders to this device.
  Future<void> removeFCMToken() async {
    await _dio.delete('/auth/fcm-token', data: {'deviceId': await pushDeviceId()});
  }

  // Update FCM Token
  Future<Map<String, dynamic>> updateFCMToken({
    required String fcmToken,
    String? deviceId,
    String platform = 'android',
  }) async {
    try {
      final response = await _dio.post(
        '/auth/fcm-token',
        data: {
          'fcmToken': fcmToken,
          'deviceId': deviceId ?? await pushDeviceId(),
          'platform': platform,
        },
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  // ==================== ORDER ENDPOINTS ====================

  Future<Map<String, dynamic>> getOrderDetails(String orderId) async {
    try {
      final response = await _dio.get('/orders/$orderId');
      if (response.data is Map && response.data['order'] != null) {
        return response.data['order'];
      }
      return response.data as Map<String, dynamic>;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<List<dynamic>> getOrders({
    String? status,
    int page = 1,
    int limit = 20,
  }) async {
    try {
      final response = await _dio.get(
        '/orders/getall',
        queryParameters: {
          if (status != null && status != 'all') 'status': status,
          'page': page,
          'limit': limit,
          'sort': '-createdAt',
        },
      );
      if (response.data is List) {
        return response.data;
      }
      if (response.data is Map && response.data['orders'] != null) {
        return response.data['orders'];
      }
      return [];
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> updateOrderStatus({
    required String orderId,
    required String status,
    String? message,
  }) async {
    try {
      final response = await _dio.patch(
        '/orders/$orderId/status',
        data: {
          'status': status,
          if (message != null) 'message': message,
        },
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> cancelOrder({
    required String orderId,
    required String reason,
  }) async {
    try {
      final response = await _dio.patch(
        '/orders/$orderId/cancel',
        data: {
          'reason': reason,
        },
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  // ==================== DRIVERS / LIVE TRACKING ====================

  Future<List<dynamic>> getAvailableDrivers() async {
    try {
      final response = await _dio.get('/drivers/available');
      return (response.data['drivers'] as List?) ?? [];
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<List<dynamic>> getActiveDeliveries() async {
    try {
      final response = await _dio.get('/drivers/active-deliveries');
      return (response.data['orders'] as List?) ?? [];
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> assignDriver({
    required String orderId,
    required String driverId,
  }) async {
    try {
      final response = await _dio.patch(
        '/orders/$orderId/assign-driver',
        data: {'driverId': driverId},
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> createDriver({
    required String firstName,
    required String lastName,
    required String email,
    required String phone,
    required String password,
    String? vehicleType,
  }) async {
    try {
      final response = await _dio.post(
        '/drivers',
        data: {
          'firstName': firstName,
          'lastName': lastName,
          'email': email,
          'phone': phone,
          'password': password,
          if (vehicleType != null) 'vehicleType': vehicleType,
        },
      );
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  /// Dates are 'YYYY-MM-DD' and mean whole days in Spain.
  Future<Map<String, dynamic>> getOrderStats({
    String? startDate,
    String? endDate,
  }) async {
    try {
      final response = await _dio.get(
        '/orders/stats',
        queryParameters: {
          if (startDate != null) 'startDate': startDate,
          if (endDate != null) 'endDate': endDate,
        },
      );
      if (response.data is Map && response.data['stats'] != null) {
        return response.data['stats'];
      }
      return response.data as Map<String, dynamic>;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  // ==================== ERROR HANDLER ====================

  String _handleError(DioException error) {
    if (error.response != null) {
      final data = error.response?.data;
      if (data is Map<String, dynamic>) {
        return data['message'] ?? 'An error occurred';
      }
      return 'An error occurred';
    } else if (error.type == DioExceptionType.connectionTimeout) {
      return 'Connection timeout. Please check your internet connection.';
    } else if (error.type == DioExceptionType.receiveTimeout) {
      return 'Receive timeout. Server is taking too long to respond.';
    } else if (error.type == DioExceptionType.connectionError) {
      return 'Connection error. Please check your internet connection.';
    } else {
      return 'Network error. Please try again.';
    }
  }
}
