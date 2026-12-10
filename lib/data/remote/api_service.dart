import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../../config/api_config.dart';
import '../local/storage/secure_storage_service.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class ApiService {
  static final ApiService instance = ApiService._();
  ApiService._();

  final http.Client _client = http.Client();

  void Function()? onUnauthorized;

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool auth = true,
    String? token,
  }) async {
    final uri = Uri.parse('${ApiConfig.api}$path').replace(
      queryParameters: query,
    );

    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
    };

    String? usedToken;
    if (auth) {
      usedToken = token ?? await SecureStorageService.instance.getAccessToken();
      if (usedToken != null && usedToken.isNotEmpty) {
        headers['Authorization'] = 'Bearer $usedToken';
      }
    }

    final http.Response response;
    try {
      final request = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) request.body = jsonEncode(body);

      final streamed = await _client.send(request).timeout(ApiConfig.timeout);
      response = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const ApiException(
        'Server terlalu lama merespons. Periksa sinyal Anda lalu coba lagi.',
      );
    } on SocketException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet Anda.',
      );
    } on http.ClientException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet Anda.',
      );
    }

    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {
      json = null;
    }

    final ok = response.statusCode >= 200 && response.statusCode < 300;

    if (ok && json != null && json['success'] != false) {
      return json.containsKey('data') ? json['data'] : json;
    }

    if (ok && response.bodyBytes.isEmpty) {
      return null;
    }

    if (response.statusCode == 401 && usedToken != null && auth) {
      onUnauthorized?.call();
    }

    final message = json?['message'];
    throw ApiException(
      message is String && message.isNotEmpty
          ? message
          : 'Terjadi kesalahan pada server (${response.statusCode}).',
      statusCode: response.statusCode,
    );
  }

  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    final data = await _send(
      'POST',
      '/auth/login',
      body: {'email': email, 'password': password},
      auth: false,
    );
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, dynamic>> register({
    required String name,
    required String email,
    required String password,
    String? phone,
  }) async {
    final data = await _send(
      'POST',
      '/auth/register',
      body: {
        'name': name,
        'email': email,
        'password': password,
        if (phone != null && phone.isNotEmpty) 'phone': phone,
      },
      auth: false,
    );
    return Map<String, dynamic>.from(data as Map);
  }

  Future<void> requestPasswordResetOtp({
    required String phone,
  }) async {
    await _send(
      'POST',
      '/auth/forgot-password',
      body: {'phone': phone},
      auth: false,
    );
  }

  Future<String> verifyPasswordResetOtp({
    required String phone,
    required String otp,
  }) async {
    final data = await _send(
      'POST',
      '/auth/verify-otp',
      body: {
        'phone': phone,
        'otp': otp,
      },
      auth: false,
    );

    if (data is! Map || data['resetToken'] is! String) {
      throw const ApiException(
        'Respons verifikasi OTP tidak valid. Silakan ulangi proses.',
      );
    }

    final resetToken = (data['resetToken'] as String).trim();
    if (resetToken.isEmpty) {
      throw const ApiException(
        'Token pemulihan tidak diterima. Silakan minta OTP baru.',
      );
    }

    return resetToken;
  }

  Future<void> resetPassword({
    required String resetToken,
    required String newPassword,
  }) async {
    await _send(
      'POST',
      '/auth/reset-password',
      body: {
        'resetToken': resetToken,
        'newPassword': newPassword,
      },
      auth: false,
    );
  }

  Future<void> updateProfile({
    required String name,
    String? phone,
    String? token,
  }) async {
    await _send(
      'PUT',
      '/users/profile',
      body: {'name': name, 'phone': phone},
      token: token,
    );
  }

  Future<List<Map<String, dynamic>>> fetchProducts() async {
    final data = await _send('GET', '/products', auth: false);
    return (data as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Scan produk dari foto: mengirim gambar ke backend (`POST /search/scan`).
  /// Mengembalikan JSON utuh: `data` (produk berurutan paling cocok), `detections`, `terms`.
  /// Memakai batas waktu lebih panjang karena inferensi YOLO butuh beberapa detik.
  Future<Map<String, dynamic>> scanProductImage(String filePath) async {
    final token = await SecureStorageService.instance.getAccessToken();

    final request = http.MultipartRequest(
      'POST',
      Uri.parse('${ApiConfig.api}/search/scan'),
    )..headers['Accept'] = 'application/json';

    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    request.files.add(await http.MultipartFile.fromPath('image', filePath));

    final http.Response response;
    try {
      final streamed = await _client.send(request).timeout(
            const Duration(seconds: 45),
          );
      response = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const ApiException(
        'Analisis foto terlalu lama. Periksa sinyal Anda lalu coba lagi.',
      );
    } on SocketException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet Anda.',
      );
    } on http.ClientException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet Anda.',
      );
    }

    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {
      json = null;
    }

    final ok = response.statusCode >= 200 && response.statusCode < 300;
    if (ok && json != null && json['success'] != false) return json;

    if (response.statusCode == 401 && token != null) {
      onUnauthorized?.call();
    }

    final message = json?['message'];
    throw ApiException(
      message is String && message.isNotEmpty
          ? message
          : 'Terjadi kesalahan pada server (${response.statusCode}).',
      statusCode: response.statusCode,
    );
  }

  Future<Map<String, dynamic>> createOrder(Map<String, dynamic> payload) async {
    final data = await _send('POST', '/orders', body: payload);
    return Map<String, dynamic>.from(data as Map);
  }

  Future<List<Map<String, dynamic>>> fetchMyOrders() async {
    final data = await _send('GET', '/orders');
    return (data as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<void> cancelOrder(int id) async {
    await _send('PATCH', '/orders/$id/status', body: {'status': 'dibatalkan'});
  }

  /// Membuat (atau mengambil yang sudah ada) tagihan Midtrans Snap untuk pesanan [kode].
  /// Mengembalikan `redirectUrl` untuk dibuka di WebView.
  Future<Map<String, dynamic>> createMidtransSnap(String kode) async {
    final data = await _send('POST', '/payments/midtrans/snap',
        body: {'orderCode': kode});
    return Map<String, dynamic>.from(data as Map);
  }

  /// Status pembayaran terbaru; server menyinkronkannya dengan Midtrans lebih dulu.
  /// `paymentStatus`: menunggu | lunas | gagal | kedaluwarsa | dikembalikan.
  Future<Map<String, dynamic>> fetchPaymentStatus(String kode) async {
    final data = await _send(
        'GET', '/payments/midtrans/status/${Uri.encodeComponent(kode)}');
    return Map<String, dynamic>.from(data as Map);
  }

  Future<void> receiveOrder(String kode) async {
    await _send('PATCH', '/orders/${Uri.encodeComponent(kode)}/receive');
  }

  // ---------------------------------------------------------------------------
  // Alamat pengguna (termasuk titik antar: latitude & longitude)
  // ---------------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> fetchAddresses() async {
    final data = await _send('GET', '/addresses');
    return (data as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Mengembalikan id alamat baru di server.
  Future<int> createAddress(Map<String, dynamic> body) async {
    final data = await _send('POST', '/addresses', body: body);
    return int.parse('${(data as Map)['id']}');
  }

  Future<void> updateAddress(int id, Map<String, dynamic> body) async {
    await _send('PUT', '/addresses/$id', body: body);
  }

  Future<void> setPrimaryAddress(int id) async {
    await _send('PATCH', '/addresses/$id/primary');
  }

  Future<void> deleteAddress(int id) async {
    await _send('DELETE', '/addresses/$id');
  }

  /// Voucher yang disimpan pengguna beserta status `terpakai`.
  Future<List<Map<String, dynamic>>> fetchVouchers() async {
    final data = await _send('GET', '/vouchers');
    return (data as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Simpan/klaim kode voucher. Server menolak kode yang tidak valid (404)
  /// atau sudah pernah dipakai (409).
  Future<Map<String, dynamic>> claimVoucher(String kode) async {
    final data = await _send('POST', '/vouchers/klaim', body: {'kode': kode});
    return Map<String, dynamic>.from(data as Map);
  }
}
