import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' show Distance, LatLng, LengthUnit;

import '../services/device_location.dart';
import '../theme/app_theme.dart';

/// Titik tengah awal peta (Desa Sukorejo) bila alamat belum punya koordinat.
const LatLng kDefaultMapCenter = LatLng(-7.5381, 110.8294);

const String _kTileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
const String _kUserAgent = 'com.example.pasar_desa_umkm';
const Color _kInk = Color(0xFF10231B);
const Color _kBlue = Color(0xFF1A73E8);

/// Format koordinat untuk ditampilkan/disimpan, contoh: -7.538100, 110.829400
String formatCoord(double lat, double lng) =>
    '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}';

/// Baca teks "lat, lng" (format `formatCoord`) menjadi [LatLng].
/// Mengembalikan null bila kosong atau tidak valid.
LatLng? parseCoord(String? raw) {
  if (raw == null) return null;
  final parts = raw.split(',');
  if (parts.length != 2) return null;
  final lat = double.tryParse(parts[0].trim());
  final lng = double.tryParse(parts[1].trim());
  if (lat == null || lng == null) return null;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  return LatLng(lat, lng);
}

String _formatDistance(double meters) {
  if (meters < 1000) return '${meters.round()} m';
  return '${(meters / 1000).toStringAsFixed(1)} km';
}

enum _PointSource { initial, gps, manual }

/// Halaman layar penuh untuk menaruh titik antar.
///
/// - Alamat baru: peta otomatis berpindah ke posisi GPS pengguna.
/// - Titik biru = posisi pengguna saat ini (lingkaran = akurasi GPS).
/// - Pin hijau di tengah = titik antar yang akan disimpan.
/// Hasil dikembalikan lewat `Navigator.pop(context, LatLng)`; `null` bila
/// pengguna kembali tanpa memilih.
class MapPickerScreen extends StatefulWidget {
  final LatLng? initial;

  const MapPickerScreen({super.key, this.initial});

  @override
  State<MapPickerScreen> createState() => _MapPickerScreenState();
}

class _MapPickerScreenState extends State<MapPickerScreen>
    with WidgetsBindingObserver {
  final MapController _controller = MapController();
  late final ValueNotifier<LatLng> _center;

  StreamSubscription<Position>? _positionSub;
  LatLng? _me;
  double? _accuracy;

  LocationStatus? _status; // null = belum dicek / sedang normal
  bool _locating = false;
  late _PointSource _source;

  String? _addressText;
  bool _addressLoading = false;
  Timer? _geoTimer;
  int _geoSeq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _center = ValueNotifier<LatLng>(widget.initial ?? kDefaultMapCenter);
    _source = widget.initial == null ? _PointSource.manual : _PointSource.initial;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _geoTimer?.cancel();
    _positionSub?.cancel();
    _center.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// Pengguna kembali dari Pengaturan: cek ulang izin tanpa memunculkan dialog.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_status == null || _status == LocationStatus.granted) return;
    DeviceLocation.ensure(request: false).then((s) {
      if (!mounted) return;
      if (s == LocationStatus.granted) {
        _locate(auto: true);
      } else {
        setState(() => _status = s);
      }
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _onMapReady() {
    if (widget.initial == null) {
      _locate(auto: true); // alamat baru: langsung ke posisi pengguna
    } else {
      _scheduleGeocode(immediate: true);
      _trackIfAlreadyAllowed(); // tampilkan titik biru tanpa dialog izin
    }
  }

  Future<void> _trackIfAlreadyAllowed() async {
    final s = await DeviceLocation.ensure(request: false);
    if (!mounted || s != LocationStatus.granted) return;
    final r = await DeviceLocation.current(request: false);
    if (!mounted || r.position == null) return;
    setState(() {
      _me = LatLng(r.position!.latitude, r.position!.longitude);
      _accuracy = r.position!.accuracy;
    });
    _startTracking();
  }

  void _startTracking() {
    _positionSub?.cancel();
    _positionSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
      ),
    ).listen(
      (p) {
        if (!mounted) return;
        setState(() {
          _me = LatLng(p.latitude, p.longitude);
          _accuracy = p.accuracy;
        });
      },
      onError: (_) {},
    );
  }

  /// Pindahkan peta ke posisi GPS pengguna.
  /// [auto] = true: dipakai otomatis saat peta dibuka; pesan error tidak
  /// muncul sebagai toast (status tampil di banner).
  Future<void> _locate({bool auto = false}) async {
    if (_locating) return;
    setState(() => _locating = true);

    try {
      var status = await DeviceLocation.ensure(request: false);
      if (status == LocationStatus.denied) {
        if (!mounted) return;
        final proceed = await DeviceLocation.askRationale(context);
        if (!proceed) {
          if (mounted) setState(() => _status = status);
          return;
        }
      }

      final result = await DeviceLocation.current(request: true);
      if (!mounted) return;

      if (result.position == null) {
        setState(() => _status = result.status);
        if (!auto) {
          _toast(
            result.status == LocationStatus.granted
                ? 'Tidak dapat membaca lokasi saat ini. Coba lagi di tempat terbuka.'
                : DeviceLocation.messageFor(result.status),
          );
        }
        return;
      }

      final p = result.position!;
      final point = LatLng(p.latitude, p.longitude);
      setState(() {
        _status = LocationStatus.granted;
        _me = point;
        _accuracy = p.accuracy;
        _source = _PointSource.gps;
      });
      _controller.move(point, 18);
      _center.value = point;
      _scheduleGeocode(immediate: true);
      _startTracking();

      if (result.timedOut) {
        _toast('Sinyal GPS lemah, memakai lokasi terakhir yang diketahui.');
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  // ---------------------------------------------------------------------
  // Nama jalan dari koordinat (OpenStreetMap Nominatim), ditunda sampai
  // peta berhenti digeser agar tidak membanjiri server.
  // ---------------------------------------------------------------------
  void _scheduleGeocode({bool immediate = false}) {
    _geoTimer?.cancel();
    _geoTimer = Timer(
      immediate ? Duration.zero : const Duration(milliseconds: 700),
      _reverseGeocode,
    );
  }

  Future<void> _reverseGeocode() async {
    final c = _center.value;
    final seq = ++_geoSeq;
    if (mounted) setState(() => _addressLoading = true);

    String? text;
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': '${c.latitude}',
        'lon': '${c.longitude}',
        'zoom': '18',
        'accept-language': 'id',
      });
      final res = await http.get(uri, headers: {
        'User-Agent': '$_kUserAgent (PasarDesa UMKM)',
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final json = jsonDecode(utf8.decode(res.bodyBytes));
        final name = json is Map ? json['display_name'] : null;
        if (name is String && name.trim().isNotEmpty) text = name.trim();
      }
    } catch (_) {
      text = null;
    }

    if (!mounted || seq != _geoSeq) return;
    setState(() {
      _addressText = text;
      _addressLoading = false;
    });
  }

  void _confirm() => Navigator.pop(context, _center.value);

  String get _sourceLabel {
    switch (_source) {
      case _PointSource.gps:
        return 'Dari lokasi Anda';
      case _PointSource.initial:
        return 'Titik tersimpan';
      case _PointSource.manual:
        return 'Dipilih manual';
    }
  }

  Widget _statusBanner() {
    final s = _status;
    if (s == null || s == LocationStatus.granted) return const SizedBox.shrink();

    late final String actionLabel;
    late final VoidCallback onAction;
    switch (s) {
      case LocationStatus.deniedForever:
        actionLabel = 'Buka Pengaturan';
        onAction = DeviceLocation.openAppSettings;
        break;
      case LocationStatus.serviceOff:
        actionLabel = 'Aktifkan GPS';
        onAction = DeviceLocation.openLocationSettings;
        break;
      default:
        actionLabel = 'Izinkan';
        onAction = () => _locate();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF4E0),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFFFD79A)),
        ),
        child: Row(
          children: [
            const Icon(Icons.location_off_rounded,
                size: 18, color: Color(0xFFB26A00)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${DeviceLocation.messageFor(s)} '
                'Geser peta secara manual atau aktifkan lokasi.',
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  color: _kInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: onAction,
              child: Text(
                actionLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: AppColors.green,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x26000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: ValueListenableBuilder<LatLng>(
        valueListenable: _center,
        builder: (context, c, _) {
          final me = _me;
          final meters = me == null
              ? null
              : const Distance().as(LengthUnit.Meter, me, c);

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Titik Antar Terpilih',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        color: _kInk,
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.green.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _sourceLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.green,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.place_outlined,
                      size: 16, color: AppColors.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _addressLoading
                          ? 'Mencari nama jalan…'
                          : (_addressText ??
                              'Nama jalan tidak ditemukan. Gunakan koordinat '
                                  'dan isi patokan rumah pada form alamat.'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: _kInk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.my_location_outlined,
                      size: 16, color: AppColors.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Koordinat: ${formatCoord(c.latitude, c.longitude)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                ],
              ),
              if (meters != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.circle, size: 12, color: _kBlue),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        'Lokasi Anda: ${_formatDistance(meters)} dari pin'
                        '${_accuracy != null ? ' · akurasi ±${_accuracy!.round()} m' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: meters > 1000
                              ? const Color(0xFFB26A00)
                              : _kInk,
                        ),
                      ),
                    ),
                  ],
                ),
                if (meters > 1000)
                  const Padding(
                    padding: EdgeInsets.only(top: 4, left: 21),
                    child: Text(
                      'Pin cukup jauh dari lokasi Anda. Pastikan ini titik antar yang benar.',
                      style: TextStyle(fontSize: 11.5, color: Color(0xFFB26A00)),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _confirm,
                  icon: const Icon(Icons.check_rounded, size: 20),
                  label: const Text(
                    'Pakai Titik Ini',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.green,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final start = widget.initial ?? kDefaultMapCenter;
    final me = _me;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: start,
                initialZoom: widget.initial == null ? 16 : 18,
                minZoom: 5,
                maxZoom: 19,
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
                onMapReady: _onMapReady,
                onPositionChanged: (camera, hasGesture) {
                  _center.value = camera.center;
                  if (hasGesture) {
                    if (_source != _PointSource.manual) {
                      setState(() => _source = _PointSource.manual);
                    }
                    _scheduleGeocode();
                  }
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: _kTileUrl,
                  userAgentPackageName: _kUserAgent,
                ),
                if (me != null && _accuracy != null)
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: me,
                        radius: _accuracy!.clamp(5, 500).toDouble(),
                        useRadiusInMeter: true,
                        color: _kBlue.withValues(alpha: 0.15),
                        borderColor: _kBlue.withValues(alpha: 0.4),
                        borderStrokeWidth: 1,
                      ),
                    ],
                  ),
                if (me != null)
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: me,
                        width: 22,
                        height: 22,
                        child: Container(
                          decoration: BoxDecoration(
                            color: _kBlue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: const [
                              BoxShadow(blurRadius: 5, color: Colors.black38),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                const SimpleAttributionWidget(
                  source: Text('© OpenStreetMap contributors'),
                ),
              ],
            ),
          ),

          // Pin tetap di tengah layar; ujung bawah pin = titik terpilih.
          const IgnorePointer(
            child: Center(
              child: Padding(
                padding: EdgeInsets.only(bottom: 44),
                child: Icon(
                  Icons.location_on_rounded,
                  size: 44,
                  color: AppColors.green,
                  shadows: [Shadow(blurRadius: 6, color: Colors.black38)],
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(
                  color: AppColors.green,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),

          // Bar atas + banner izin.
          SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    children: [
                      Material(
                        color: Colors.white,
                        shape: const CircleBorder(),
                        elevation: 2,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => Navigator.maybePop(context),
                          child: const Padding(
                            padding: EdgeInsets.all(10),
                            child: Icon(Icons.arrow_back_ios_new_rounded,
                                size: 18, color: _kInk),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x22000000),
                                blurRadius: 6,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Text(
                            'Geser peta, taruh pin hijau tepat di titik antar',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: _kInk,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                _statusBanner(),
              ],
            ),
          ),

          // Panel bawah.
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Material(
                      color: Colors.white,
                      shape: const CircleBorder(),
                      elevation: 3,
                      child: Tooltip(
                        message: 'Lokasi saya',
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: _locating ? null : () => _locate(),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: _locating
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.4,
                                      color: AppColors.green,
                                    ),
                                  )
                                : const Icon(Icons.my_location_rounded,
                                    size: 22, color: _kBlue),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _infoCard(),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Pratinjau peta kecil (tidak bisa digeser) dengan pin di titik [point].
/// Bungkus dengan `GestureDetector` bila ingin bisa di-tap; widget ini sudah
/// memakai `IgnorePointer` sehingga tap diteruskan ke pembungkusnya.
class MapPinPreview extends StatelessWidget {
  final LatLng point;
  final double height;

  const MapPinPreview({super.key, required this.point, this.height = 128});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: IgnorePointer(
        child: Stack(
          children: [
            Positioned.fill(
              child: FlutterMap(
                // Key berganti agar peta ikut pindah saat titik diubah.
                key: ValueKey('${point.latitude},${point.longitude}'),
                options: MapOptions(
                  initialCenter: point,
                  initialZoom: 17,
                  interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.none,
                  ),
                ),
                children: [
                  TileLayer(
                    urlTemplate: _kTileUrl,
                    userAgentPackageName: _kUserAgent,
                  ),
                  const SimpleAttributionWidget(
                    source: Text('© OpenStreetMap contributors'),
                  ),
                ],
              ),
            ),
            const Center(
              child: Padding(
                padding: EdgeInsets.only(bottom: 34),
                child: Icon(
                  Icons.location_on_rounded,
                  size: 34,
                  color: AppColors.green,
                  shadows: [Shadow(blurRadius: 5, color: Colors.black38)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
