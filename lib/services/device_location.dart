import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../theme/app_theme.dart';

/// Hasil pemeriksaan izin + GPS.
enum LocationStatus { granted, denied, deniedForever, serviceOff }

class LocationResult {
  final LocationStatus status;
  final Position? position;

  /// true bila GPS tidak menjawab tepat waktu (posisi, jika ada, adalah
  /// posisi terakhir yang diketahui, bukan posisi segar).
  final bool timedOut;

  const LocationResult(this.status, {this.position, this.timedOut = false});

  bool get hasPosition => position != null;
}

/// Pembungkus geolocator: izin lokasi, status GPS, dan pembacaan posisi.
class DeviceLocation {
  DeviceLocation._();

  /// Cek (dan bila [request] true, minta) izin lokasi, lalu cek GPS aktif.
  static Future<LocationStatus> ensure({bool request = true}) async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied && request) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      return LocationStatus.deniedForever;
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.unableToDetermine) {
      return LocationStatus.denied;
    }
    if (!await Geolocator.isLocationServiceEnabled()) {
      return LocationStatus.serviceOff;
    }
    return LocationStatus.granted;
  }

  /// Baca posisi saat ini. Bila GPS lambat, jatuh ke posisi terakhir.
  static Future<LocationResult> current({bool request = true}) async {
    final status = await ensure(request: request);
    if (status != LocationStatus.granted) return LocationResult(status);

    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      return LocationResult(status, position: position);
    } on TimeoutException {
      Position? last;
      try {
        last = await Geolocator.getLastKnownPosition();
      } catch (_) {
        last = null; // tidak didukung di web
      }
      return LocationResult(status, position: last, timedOut: true);
    } catch (_) {
      return LocationResult(status);
    }
  }

  static Future<void> openAppSettings() => Geolocator.openAppSettings();

  static Future<void> openLocationSettings() =>
      Geolocator.openLocationSettings();

  /// Pesan singkat yang jelas untuk status yang belum `granted`.
  static String messageFor(LocationStatus status) {
    switch (status) {
      case LocationStatus.denied:
        return 'Izin lokasi belum diberikan.';
      case LocationStatus.deniedForever:
        return 'Izin lokasi ditolak permanen. Aktifkan lewat Pengaturan aplikasi.';
      case LocationStatus.serviceOff:
        return 'GPS belum aktif. Aktifkan lokasi di pengaturan HP.';
      case LocationStatus.granted:
        return '';
    }
  }

  /// Penjelasan sebelum dialog izin sistem muncul.
  /// Mengembalikan true bila pengguna memilih melanjutkan.
  static Future<bool> askRationale(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Izinkan akses lokasi?',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17),
        ),
        content: const Text(
          'Pasar Desa memakai lokasi Anda untuk menaruh titik antar pesanan '
          'di peta secara otomatis, sehingga kurir mudah menemukan alamat '
          'Anda. Lokasi hanya dibaca saat Anda membuka peta atau memilih '
          'titik antar.',
          style: TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Nanti saja'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Lanjutkan',
              style: TextStyle(
                color: AppColors.green,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
    return ok ?? false;
  }
}
