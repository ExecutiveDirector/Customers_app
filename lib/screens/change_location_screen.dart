// lib/screens/change_location_screen.dart
//
// Pick a location on an OpenStreetMap-based map (flutter_map) - no Google Maps
// key needed. Uber/Bolt-style: the pin stays in the centre of the screen and you
// move the map under it (or tap a spot, or search an address).
//
// Returns (unchanged contract, so every existing caller keeps working):
//   Navigator.pop(context, {
//     'location': LatLng (google_maps_flutter type),
//     'address': String,
//     'detailedAddress': String,
//   })
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' as ll;

class ChangeLocationScreen extends StatefulWidget {
  const ChangeLocationScreen({super.key});

  @override
  State<ChangeLocationScreen> createState() => _ChangeLocationScreenState();
}

class _ChangeLocationScreenState extends State<ChangeLocationScreen> {
  // Free Geoapify key (also used for address lookup + search). Free tier is plenty for
  // an app this size; for heavy traffic move it behind your backend or into --dart-define.
  static const String _geoapifyApiKey = String.fromEnvironment(
    'GEOAPIFY_KEY',
    defaultValue: '46d6b25bcfb743a290349dbe55f79528',
  );

  // Map tiles: Geoapify (OpenStreetMap data, key above), falling back to the public OSM server.
  static const String _tileUrl =
      'https://maps.geoapify.com/v1/tile/osm-bright/{z}/{x}/{y}.png?apiKey=$_geoapifyApiKey';
  static const String _tileFallbackUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  static const String _userAgentPackage = 'com.Aquagas.customer';

  // Nairobi CBD - used if GPS is off/denied so the person can still pick a spot.
  static const ll.LatLng _nairobi = ll.LatLng(-1.2921, 36.8219);

  final MapController _map = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  ll.LatLng? _center; // null until the first position is known
  ll.LatLng? _gps; // where the phone says we are
  bool _locating = true;
  bool _mapReady = false;

  String _address = '';
  String _detailedAddress = '';
  bool _resolving = false;

  Timer? _geocodeDebounce;
  Timer? _searchDebounce;
  int _geocodeSeq = 0;
  int _searchSeq = 0;
  List<_Place> _results = <_Place>[];
  bool _searching = false;
  String? _searchError; // shown under the search box when every provider failed
  int _tileErrors = 0;
  bool _tilesFailing = false;

  @override
  void initState() {
    super.initState();
    _initLocation();
  }

  @override
  void dispose() {
    _geocodeDebounce?.cancel();
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _map.dispose();
    super.dispose();
  }

  // ── location ──────────────────────────────────────────────────────────────
  Future<void> _initLocation() async {
    setState(() => _locating = true);
    final ll.LatLng? gps = await _readGps(showErrors: false);
    if (!mounted) return;
    setState(() {
      _gps = gps;
      _center = gps ?? _nairobi;
      _locating = false;
    });
    _reverseGeocode(_center!);
  }

  Future<ll.LatLng?> _readGps({required bool showErrors}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (showErrors) _snack('Turn on location services to use your current location');
        return null;
      }
      LocationPermission p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        if (showErrors) _snack('Location permission is off. Enable it in settings.');
        return null;
      }
      final Position pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 12));
      return ll.LatLng(pos.latitude, pos.longitude);
    } catch (e) {
      if (showErrors) _snack('Could not get your location');
      return null;
    }
  }

  Future<void> _goToMyLocation() async {
    final ll.LatLng? gps = await _readGps(showErrors: true);
    if (gps == null || !mounted) return;
    _gps = gps;
    _map.move(gps, 17);
  }

  // ── address lookup (Geoapify, OpenStreetMap data) ─────────────────────────
  void _onMapMoved(MapPosition pos, bool hasGesture) {
    final ll.LatLng? c = pos.center;
    if (c == null) return;
    _center = c;
    if (!hasGesture && !_mapReady) return;
    _geocodeDebounce?.cancel();
    setState(() => _resolving = true);
    _geocodeDebounce = Timer(const Duration(milliseconds: 600), () => _reverseGeocode(c));
  }

  Future<void> _reverseGeocode(ll.LatLng p) async {
    final int seq = ++_geocodeSeq;
    try {
      final Uri url = Uri.parse(
        'https://api.geoapify.com/v1/geocode/reverse?lat=${p.latitude}&lon=${p.longitude}&apiKey=$_geoapifyApiKey',
      );
      final http.Response res = await http.get(url).timeout(const Duration(seconds: 10));
      if (!mounted || seq != _geocodeSeq) return;
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
      final List<dynamic> feats = (data['features'] as List<dynamic>?) ?? <dynamic>[];
      if (feats.isEmpty) {
        setState(() {
          _address = 'Dropped pin';
          _detailedAddress = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
          _resolving = false;
        });
        return;
      }
      final Map<String, dynamic> props = (feats.first as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
      final List<String> parts = <String>[
        for (final String k in <String>['suburb', 'city', 'state', 'country'])
          if (props[k] is String && (props[k] as String).isNotEmpty) props[k] as String,
      ];
      setState(() {
        _address = (props['street'] as String?) ??
            (props['address_line1'] as String?) ??
            (props['formatted'] as String?) ??
            'Dropped pin';
        _detailedAddress = parts.join(', ');
        _resolving = false;
      });
    } catch (e) {
      debugPrint('Reverse geocode failed: $e');
      if (!mounted || seq != _geocodeSeq) return;
      final _Place? alt = await _reversePhoton(p);
      if (!mounted || seq != _geocodeSeq) return;
      if (alt != null) {
        setState(() {
          _address = alt.title;
          _detailedAddress = alt.subtitle;
          _resolving = false;
        });
        return;
      }
      // The coordinates are still valid; don't block the booking on a failed lookup.
      setState(() {
        _address = 'Dropped pin';
        _detailedAddress = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
        _resolving = false;
      });
    }
  }

  Future<_Place?> _reversePhoton(ll.LatLng p) async {
    try {
      final Uri url = Uri.https('photon.komoot.io', '/reverse', <String, String>{
        'lat': '${p.latitude}',
        'lon': '${p.longitude}',
        'lang': 'en',
      });
      final http.Response res = await http.get(url).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final List<dynamic> feats = ((json.decode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>?) ?? <dynamic>[];
      if (feats.isEmpty) return null;
      final Map<String, dynamic> props = ((feats.first as Map<String, dynamic>)['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      final String title = (props['street'] ?? props['name'] ?? '').toString();
      final String sub = <String>[
        for (final String k in <String>['district', 'city', 'state'])
          if (props[k] is String && (props[k] as String).isNotEmpty) props[k] as String,
      ].join(', ');
      if (title.isEmpty && sub.isEmpty) return null;
      return _Place(title: title.isEmpty ? sub : title, subtitle: title.isEmpty ? '' : sub, point: p);
    } catch (_) {
      return null;
    }
  }

  // ── search ────────────────────────────────────────────────────────────────
  void _onSearchChanged(String text) {
    _searchDebounce?.cancel();
    final String q = text.trim();
    if (q.length < 3) {
      setState(() {
        _results = <_Place>[];
        _searching = false;
        _searchError = null;
      });
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
    });
    _searchDebounce = Timer(const Duration(milliseconds: 400), () => _search(q));
  }

  Future<void> _search(String q) async {
    final int seq = ++_searchSeq;
    final ll.LatLng bias = _center ?? _nairobi;
    List<_Place>? out;
    try {
      out = await _searchGeoapify(q, bias);
    } catch (e) {
      debugPrint('Geoapify search failed: $e');
    }
    if (out == null || out.isEmpty) {
      // Second free provider (OpenStreetMap data, no key) in case the first is blocked/limited.
      try {
        out = await _searchPhoton(q, bias);
      } catch (e) {
        debugPrint('Photon search failed: $e');
      }
    }
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _searching = false;
      if (out == null) {
        _results = <_Place>[];
        _searchError = "Can't reach the search service. Check your internet and try again.";
      } else {
        _results = out;
        _searchError = out.isEmpty ? 'No places found for "$q"' : null;
      }
    });
  }

  Future<List<_Place>> _searchGeoapify(String q, ll.LatLng bias) async {
    final Uri url = Uri.https('api.geoapify.com', '/v1/geocode/autocomplete', <String, String>{
      'text': q,
      'filter': 'countrycode:ke',
      'bias': 'proximity:${bias.longitude},${bias.latitude}',
      'limit': '6',
      'apiKey': _geoapifyApiKey,
    });
    final http.Response res = await http.get(url).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
    final List<_Place> out = <_Place>[];
    for (final dynamic f in (data['features'] as List<dynamic>?) ?? <dynamic>[]) {
      final Map<String, dynamic> p = (f as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
      final num? lat = p['lat'] as num?;
      final num? lon = p['lon'] as num?;
      if (lat == null || lon == null) continue;
      out.add(_Place(
        title: (p['address_line1'] ?? p['name'] ?? p['formatted'] ?? '').toString(),
        subtitle: (p['address_line2'] ?? '').toString(),
        point: ll.LatLng(lat.toDouble(), lon.toDouble()),
      ));
    }
    return out;
  }

  // Photon (photon.komoot.io): free OpenStreetMap geocoder, no API key.
  Future<List<_Place>> _searchPhoton(String q, ll.LatLng bias) async {
    final Uri url = Uri.https('photon.komoot.io', '/api/', <String, String>{
      'q': q,
      'lat': '${bias.latitude}',
      'lon': '${bias.longitude}',
      'limit': '8',
      'lang': 'en',
      'bbox': '33.9,-4.8,41.9,5.1', // Kenya
    });
    final http.Response res = await http.get(url).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
    final List<_Place> out = <_Place>[];
    for (final dynamic f in (data['features'] as List<dynamic>?) ?? <dynamic>[]) {
      final Map<String, dynamic> feat = f as Map<String, dynamic>;
      final List<dynamic>? c = (feat['geometry'] as Map<String, dynamic>?)?['coordinates'] as List<dynamic>?;
      if (c == null || c.length < 2) continue;
      final Map<String, dynamic> p = (feat['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      final String name = (p['name'] ?? p['street'] ?? '').toString();
      final String sub = <String>[
        for (final String k in <String>['street', 'district', 'city', 'state'])
          if (p[k] is String && (p[k] as String).isNotEmpty && p[k] != name) p[k] as String,
      ].join(', ');
      if (name.isEmpty && sub.isEmpty) continue;
      out.add(_Place(
        title: name.isEmpty ? sub : name,
        subtitle: name.isEmpty ? '' : sub,
        point: ll.LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
      ));
    }
    return out;
  }

  void _pickResult(_Place p) {
    _searchFocus.unfocus();
    setState(() {
      _results = <_Place>[];
      _searchCtrl.text = p.title;
    });
    _map.move(p.point, 17);
  }

  // ── confirm ───────────────────────────────────────────────────────────────
  void _confirm() {
    final ll.LatLng? c = _center;
    if (c == null) return;
    Navigator.pop(context, <String, dynamic>{
      'location': LatLng(c.latitude, c.longitude), // google_maps_flutter type, as before
      'address': _address,
      'detailedAddress': _detailedAddress,
    });
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Select Location'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
      ),
      body: _locating || _center == null
          ? const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Getting your location...'),
              ]),
            )
          : Stack(children: <Widget>[
              FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: _center!,
                  initialZoom: 16,
                  minZoom: 3,
                  maxZoom: 19,
                  onMapReady: () => _mapReady = true,
                  onPositionChanged: _onMapMoved,
                  onTap: (TapPosition _, ll.LatLng point) => _map.move(point, _map.camera.zoom),
                ),
                children: <Widget>[
                  TileLayer(
                    urlTemplate: _tileUrl,
                    fallbackUrl: _tileFallbackUrl,
                    userAgentPackageName: _userAgentPackage,
                    maxNativeZoom: 19,
                    errorTileCallback: (TileImage tile, Object error, StackTrace? st) {
                      // Handled here so a dropped tile download is never treated as a crash.
                      if (++_tileErrors >= 4 && !_tilesFailing && mounted) {
                        setState(() => _tilesFailing = true);
                      }
                    },
                  ),
                  if (_gps != null)
                    MarkerLayer(markers: <Marker>[
                      Marker(
                        point: _gps!,
                        width: 22,
                        height: 22,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.blue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: const <BoxShadow>[BoxShadow(blurRadius: 4, color: Colors.black26)],
                          ),
                        ),
                      ),
                    ]),
                  const RichAttributionWidget(
                    alignment: AttributionAlignment.bottomLeft,
                    attributions: <SourceAttribution>[
                      TextSourceAttribution('OpenStreetMap contributors'),
                      TextSourceAttribution('Geoapify'),
                    ],
                  ),
                ],
              ),
              // Fixed centre pin: the tip of the pin sits exactly on the map centre.
              IgnorePointer(
                child: Center(
                  child: Transform.translate(
                    offset: const Offset(0, -24),
                    child: Icon(Icons.location_on, size: 48, color: Colors.red.shade500),
                  ),
                ),
              ),
              // Search box + results
              Positioned(
                top: 12,
                left: 12,
                right: 12,
                child: Column(children: <Widget>[
                  Material(
                    elevation: 4,
                    borderRadius: BorderRadius.circular(12),
                    child: TextField(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      onChanged: _onSearchChanged,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: 'Search address or place',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _searching
                            ? const Padding(
                                padding: EdgeInsets.all(14),
                                child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                              )
                            : (_searchCtrl.text.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      _onSearchChanged('');
                                    },
                                  )),
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  if (_searchError != null && _results.isEmpty)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                      child: Text(_searchError!, style: TextStyle(color: Colors.grey[700], fontSize: 13)),
                    ),
                  if (_tilesFailing)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(12)),
                      child: const Text(
                        'Map is loading slowly - check your internet. You can still search an address or move the pin.',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  if (_results.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      constraints: const BoxConstraints(maxHeight: 260),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: const <BoxShadow>[BoxShadow(blurRadius: 6, color: Colors.black26)],
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: _results.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (BuildContext c, int i) {
                          final _Place p = _results[i];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.place_outlined),
                            title: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: p.subtitle.isEmpty ? null : Text(p.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () => _pickResult(p),
                          );
                        },
                      ),
                    ),
                ]),
              ),
              // My-location button
              Positioned(
                right: 12,
                bottom: 200,
                child: FloatingActionButton.small(
                  heroTag: 'myLocation',
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black87,
                  onPressed: _goToMyLocation,
                  child: const Icon(Icons.my_location),
                ),
              ),
              // Address card + confirm
              Positioned(left: 16, right: 16, bottom: 16, child: _addressCard()),
            ]),
    );
  }

  Widget _addressCard() {
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Row(children: <Widget>[
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(8)),
              child: Icon(Icons.location_on, color: Colors.red.shade400, size: 24),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text('Selected location',
                    style: TextStyle(fontSize: 12, color: Colors.grey[600], fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                Text(
                  _address.isEmpty || _resolving ? 'Finding address...' : _address,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.black87),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_detailedAddress.isNotEmpty && !_resolving)
                  Text(_detailedAddress,
                      style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _center == null ? null : _confirm,
              icon: const Icon(Icons.check_circle_outline, size: 20),
              label: const Text('Confirm Location', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red.shade400,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Place {
  final String title;
  final String subtitle;
  final ll.LatLng point;
  const _Place({required this.title, required this.subtitle, required this.point});
}
