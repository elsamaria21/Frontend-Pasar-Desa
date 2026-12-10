import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../../config/api_config.dart';
import '../../models/product.dart';
import '../local/db/app_database.dart';
import '../remote/api_service.dart';

class ProductRepository {
  final AppDatabase _db;
  final ApiService _api;

  static const Duration cacheValidityDuration = Duration(minutes: 5);
  static const String _keyTerlaris = 'cache_terlaris_ids';
  static const String _keyTerjual = 'cache_terjual_by_id';

  ProductRepository({AppDatabase? db, ApiService? api})
      : _db = db ?? appDatabase,
        _api = api ?? ApiService.instance;

  Product _entryToModel(ProductEntry entry) {
    return Product(
      id: entry.id,
      name: entry.name,
      shortName: entry.shortName,
      seller: entry.seller,
      category: entry.category,
      price: entry.price,
      unit: entry.unit,
      image: entry.image,
      rating: entry.rating,
      stock: entry.stock,
    );
  }

  Stream<List<Product>> watchProducts() {
    return _db.watchAllProducts().map(
          (entries) => entries.map(_entryToModel).toList(),
        );
  }

  Stream<List<Product>> watchProductsByCategory(String category) {
    return _db.watchProductsByCategory(category).map(
          (entries) => entries.map(_entryToModel).toList(),
        );
  }

  Future<List<Product>> getCachedProducts() async {
    final entries = await _db.getAllProducts();
    return entries.map(_entryToModel).toList();
  }

  Future<DateTime?> getLastCacheTime() async {
    final millis = await _db.getLatestCacheTimestamp();
    if (millis == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true).toLocal();
  }

  static double _angka(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}') ?? 0;
  }

  static String _teks(dynamic value, String fallback) {
    final text = '${value ?? ''}'.trim();
    return text.isEmpty ? fallback : text;
  }

  ProductsTableCompanion _toCompanion(Map<String, dynamic> row, int fetchedAt) {
    final name = _teks(row['name'], 'Produk');
    final unit = _teks(row['unit'], 'kg');

    return ProductsTableCompanion.insert(
      id: '${row['id']}',
      name: name,
      shortName: name,
      seller: _teks(row['penjual'] ?? row['sumber'], 'BUMDes Sukorejo'),
      category: _teks(row['category_name'], 'Lainnya'),
      price: _angka(row['price']).round(),
      unit: _teks(row['ukuran'], unit),
      image: ApiConfig.resolveMediaUrl(row['image'] as String?),
      rating: 0,
      stock: _angka(row['stock']).floor(),
      lastFetched: fetchedAt,
    );
  }

  // Produk terlaris = jumlah `terjual` tertinggi (harus > 0); bila imbang, semuanya dapat label.
  static Set<String> hitungTerlaris(List<Map<String, dynamic>> rows) {
    var tertinggi = 0.0;
    for (final row in rows) {
      final terjual = _angka(row['terjual']);
      if (terjual > tertinggi) tertinggi = terjual;
    }
    if (tertinggi <= 0) return {};
    return rows
        .where((row) => _angka(row['terjual']) == tertinggi)
        .map((row) => '${row['id']}')
        .toSet();
  }

  // Dimuat dari penyimpanan lokal supaya label tetap tampil saat aplikasi dibuka offline.
  Future<void> loadTerlaris() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      terlarisIds
        ..clear()
        ..addAll(prefs.getStringList(_keyTerlaris) ?? const <String>[]);
      final raw = prefs.getString(_keyTerjual);
      if (raw != null) {
        final peta = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        terjualById
          ..clear()
          ..addAll(peta.map((k, v) => MapEntry(k, (v as num).toInt())));
      }
    } catch (_) {}
  }

  Future<void> _simpanTerlaris(
    Set<String> ids,
    Map<String, int> terjual,
  ) async {
    terlarisIds
      ..clear()
      ..addAll(ids);
    terjualById
      ..clear()
      ..addAll(terjual);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_keyTerlaris, ids.toList());
      await prefs.setString(_keyTerjual, jsonEncode(terjual));
    } catch (_) {}
  }

  Future<bool> syncProducts({bool forceRefresh = false}) async {
    try {
      final latestMillis = await _db.getLatestCacheTimestamp();
      final nowUtcMillis = DateTime.now().toUtc().millisecondsSinceEpoch;

      if (!forceRefresh && latestMillis != null) {
        final cacheAge = Duration(milliseconds: nowUtcMillis - latestMillis);
        if (cacheAge < cacheValidityDuration) {
          return true;
        }
      }

      final rows = await _api.fetchProducts();
      final companions =
          rows.map((r) => _toCompanion(r, nowUtcMillis)).toList();

      // Diisi sebelum data masuk database agar label muncul bersamaan dengan daftar produk.
      await _simpanTerlaris(
        hitungTerlaris(rows),
        {for (final r in rows) '${r['id']}': _angka(r['terjual']).round()},
      );
      await _db.replaceProductsAtomic(companions);

      return true;
    } catch (e) {
      return false;
    }
  }

  Future<void> clearCache() async {
    await _db.clearProductsCache();
  }
}
