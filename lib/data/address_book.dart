import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'remote/api_service.dart';

class AddressItem {
  String id;
  String recipient;
  String phone;
  String dusun;
  String rt;
  String rw;
  String detail;
  String note;
  String label;
  String? pickupPoint;
  bool isPrimary;

  AddressItem({
    required this.id,
    required this.recipient,
    required this.phone,
    required this.dusun,
    required this.rt,
    required this.rw,
    required this.detail,
    this.note = '',
    this.label = 'Rumah',
    this.pickupPoint,
    this.isPrimary = false,
  });

  String get wilayah => '$dusun, RT $rt / RW $rw';

  AddressItem copy() => AddressItem(
        id: id,
        recipient: recipient,
        phone: phone,
        dusun: dusun,
        rt: rt,
        rw: rw,
        detail: detail,
        note: note,
        label: label,
        pickupPoint: pickupPoint,
        isPrimary: isPrimary,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'recipient': recipient,
        'phone': phone,
        'dusun': dusun,
        'rt': rt,
        'rw': rw,
        'detail': detail,
        'note': note,
        'label': label,
        'pickupPoint': pickupPoint,
        'isPrimary': isPrimary,
      };

  factory AddressItem.fromJson(Map<String, dynamic> json) {
    return AddressItem(
      id: json['id']?.toString() ?? '',
      recipient: json['recipient']?.toString() ?? '',
      phone: json['phone']?.toString() ?? '',
      dusun: json['dusun']?.toString() ?? '',
      rt: json['rt']?.toString() ?? '',
      rw: json['rw']?.toString() ?? '',
      detail: json['detail']?.toString() ?? '',
      note: json['note']?.toString() ?? '',
      label: json['label']?.toString() ?? 'Rumah',
      pickupPoint: json['pickupPoint']?.toString(),
      isPrimary: json['isPrimary'] == true,
    );
  }
}

/// Buku alamat pengguna.
///
/// Sumber kebenaran ada di server (`/api/addresses`, termasuk koordinat titik
/// antar). `SharedPreferences` hanya cache agar alamat tetap tampil saat
/// offline. Semua perubahan lewat [replace]; hasilnya disinkronkan ke server
/// lebih dulu, baru cache lokal diperbarui.
class AddressBook {
  AddressBook._();

  static const int maxAddresses = 4;
  static const String _storageKey = 'pasardesa_saved_addresses_v1';

  static final ValueNotifier<List<AddressItem>> addresses =
      ValueNotifier<List<AddressItem>>([]);

  static Future<void>? _initialization;

  /// Penyimpanan/pengambilan dijalankan satu per satu agar tidak saling
  /// menimpa dan tidak membuat alamat ganda di server.
  static Future<void> _queue = Future<void>.value();

  /// id lokal sementara -> id server, dari penyimpanan terakhir.
  static final Map<String, String> _idMap = {};

  static const List<String> _serverLabels = [
    'Rumah',
    'Toko/Lapak',
    'Kantor Desa',
    'Lainnya',
  ];

  /// id dari server adalah angka INT (maks 10 digit). id buatan aplikasi
  /// berawalan huruf atau berupa timestamp 13 digit, sehingga tidak tertukar.
  static bool _isServerId(String id) => RegExp(r'^\d{1,10}$').hasMatch(id);

  /// Ubah id lokal (sebelum disimpan ke server) menjadi id server terbaru.
  static String resolveId(String id) => _idMap[id] ?? id;

  static Future<void> init() {
    return _initialization ??= _loadFromStorage();
  }

  static Future<void> _loadFromStorage() async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(_storageKey);

    if (raw == null || raw.trim().isEmpty) {
      addresses.value = [];
      return;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final loaded = decoded
            .whereType<Map>()
            .map(
              (item) => AddressItem.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList();

        addresses.value = _normalize(loaded);
      } else {
        addresses.value = [];
      }
    } catch (error) {
      debugPrint('Gagal membaca alamat tersimpan: $error');
      addresses.value = [];
    }
  }

  static List<AddressItem> snapshot() =>
      addresses.value.map((address) => address.copy()).toList();

  /// Ambil alamat terbaru dari server (dipanggil setelah login / sesi
  /// dipulihkan). Bila server tidak terjangkau, cache lokal tetap dipakai.
  ///
  /// Alamat lama yang hanya ada di HP sengaja TIDAK diunggah otomatis: cache
  /// itu bisa milik akun lain yang pernah login di perangkat yang sama.
  static Future<void> load() {
    return _enqueue(() async {
      await init();
      try {
        final rows = await ApiService.instance.fetchAddresses();
        final items = rows.map(_fromServer).toList();
        await _commit(_normalize(items));
      } catch (error) {
        debugPrint('Gagal memuat alamat dari server: $error');
      }
    });
  }

  /// Hapus semua alamat dari memori dan cache (dipanggil saat logout).
  static Future<void> clear() async {
    _initialization = null;
    _idMap.clear();
    addresses.value = [];
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_storageKey);
    } catch (error) {
      debugPrint('Gagal menghapus cache alamat: $error');
    }
  }

  /// Simpan daftar alamat: sinkron ke server, lalu perbarui cache lokal.
  /// Melempar error bila server menolak / tidak terjangkau; dalam kasus itu
  /// daftar lokal dikembalikan ke kondisi server.
  static Future<void> replace(List<AddressItem> updated) {
    return _enqueue(() async {
      await init();
      final desired = _normalize(updated);
      try {
        final synced = await _syncToServer(addresses.value, desired);
        await _commit(_normalize(synced));
      } catch (_) {
        try {
          final rows = await ApiService.instance.fetchAddresses();
          await _commit(_normalize(rows.map(_fromServer).toList()));
        } catch (_) {
          // Offline: biarkan daftar lokal apa adanya.
        }
        rethrow;
      }
    });
  }

  static Future<void> _enqueue(Future<void> Function() task) {
    final next = _queue.catchError((_) {}).then((_) => task());
    _queue = next;
    return next;
  }

  static Future<void> _commit(List<AddressItem> list) async {
    addresses.value = list.map((a) => a.copy()).toList();

    final preferences = await SharedPreferences.getInstance();
    final saved = await preferences.setString(
      _storageKey,
      jsonEncode(list.map((a) => a.toJson()).toList()),
    );
    if (!saved) {
      throw StateError('Alamat tidak berhasil disimpan ke perangkat.');
    }
  }

  // ---------------------------------------------------------------------
  // Sinkronisasi ke server
  // ---------------------------------------------------------------------

  static Future<List<AddressItem>> _syncToServer(
    List<AddressItem> before,
    List<AddressItem> desired,
  ) async {
    final api = ApiService.instance;
    final beforeById = {for (final a in before) a.id: a};
    final desiredIds = desired.map((a) => a.id).toSet();

    // 1. Hapus dulu agar slot (maks 4) kosong untuk alamat baru.
    var deletedPrimary = false;
    for (final old in before) {
      if (_isServerId(old.id) && !desiredIds.contains(old.id)) {
        await api.deleteAddress(int.parse(old.id));
        if (old.isPrimary) deletedPrimary = true;
      }
    }

    // 2. Ubah yang berubah, buat yang baru.
    final result = <AddressItem>[];
    var primaryHandledByCreate = false;

    for (final item in desired) {
      final copy = item.copy();

      if (_isServerId(item.id)) {
        final prev = beforeById[item.id];
        final changed = prev == null ||
            jsonEncode(_toServer(prev)) != jsonEncode(_toServer(item));
        if (changed) {
          await api.updateAddress(int.parse(item.id), _toServer(item));
        }
      } else {
        final newId = await api.createAddress({
          ..._toServer(item),
          'is_primary': item.isPrimary,
        });
        _idMap[item.id] = '$newId';
        copy.id = '$newId';
        if (item.isPrimary) primaryHandledByCreate = true;
      }

      result.add(copy);
    }

    // 3. Pastikan alamat utama sesuai pilihan pengguna.
    final wanted = result.where((a) => a.isPrimary).toList();
    if (wanted.isNotEmpty && !primaryHandledByCreate) {
      final target = wanted.first;
      final wasPrimary = beforeById[target.id]?.isPrimary == true;
      if (!wasPrimary || deletedPrimary) {
        await api.setPrimaryAddress(int.parse(target.id));
      }
    }

    return result;
  }

  static String _labelToServer(String label) {
    final normalized = label.replaceAll(RegExp(r'\s*/\s*'), '/').trim();
    return _serverLabels.contains(normalized) ? normalized : 'Lainnya';
  }

  static String _labelFromServer(String label) =>
      label == 'Toko/Lapak' ? 'Toko / Lapak' : label;

  static String? _cut(String value, int max) {
    final text = value.trim();
    if (text.isEmpty) return null;
    return text.length > max ? text.substring(0, max) : text;
  }

  /// "lat, lng" -> [lat, lng], atau null bila kosong/tidak valid.
  static List<double>? _parsePoint(String? raw) {
    if (raw == null) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final lat = double.tryParse(parts[0].trim());
    final lng = double.tryParse(parts[1].trim());
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return [lat, lng];
  }

  static Map<String, dynamic> _toServer(AddressItem a) {
    final point = _parsePoint(a.pickupPoint);
    final rt = a.rt.trim();
    final rw = a.rw.trim();

    return {
      'recipient_name': a.recipient.trim(),
      'phone': a.phone.trim(),
      'label': _labelToServer(a.label),
      'dusun': _cut(a.dusun, 100),
      'rt_rw': (rt.isEmpty && rw.isEmpty) ? null : _cut('$rt/$rw', 50),
      'full_address': a.detail.trim(),
      'address_note': _cut(a.note, 255),
      // Kolom server DECIMAL(10,7).
      'latitude': point == null ? null : double.parse(point[0].toStringAsFixed(7)),
      'longitude':
          point == null ? null : double.parse(point[1].toStringAsFixed(7)),
    };
  }

  static AddressItem _fromServer(Map<String, dynamic> m) {
    String text(dynamic v) => v == null ? '' : v.toString().trim();

    String cleanRt(String v) =>
        v.replaceAll(RegExp(r'\b(RT|RW)\b', caseSensitive: false), '').trim();

    final rtRwParts = text(m['rt_rw']).split('/');
    final lat = double.tryParse(text(m['latitude']));
    final lng = double.tryParse(text(m['longitude']));
    final primary = m['is_primary'];

    return AddressItem(
      id: text(m['id']),
      recipient: text(m['recipient_name']),
      phone: text(m['phone']),
      dusun: text(m['dusun']),
      rt: cleanRt(rtRwParts.first),
      rw: rtRwParts.length > 1 ? cleanRt(rtRwParts[1]) : '',
      detail: text(m['full_address']),
      note: text(m['address_note']),
      label: _labelFromServer(text(m['label']).isEmpty ? 'Rumah' : text(m['label'])),
      pickupPoint: (lat != null && lng != null)
          ? '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}'
          : null,
      isPrimary: primary == true || primary == 1 || primary == '1',
    );
  }

  static List<AddressItem> _normalize(List<AddressItem> source) {
    final result =
        source.take(maxAddresses).map((address) => address.copy()).toList();

    if (result.isEmpty) return result;

    var primaryIndex = result.indexWhere((address) => address.isPrimary);
    if (primaryIndex < 0) primaryIndex = 0;

    for (var i = 0; i < result.length; i++) {
      result[i].isPrimary = i == primaryIndex;
    }

    return result;
  }
}
