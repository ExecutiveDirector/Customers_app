// lib/screens/change_location_screen.dart
//
// Pick a delivery location on an OpenStreetMap-based map (flutter_map) - no
// Google Maps key needed. Uber/Bolt-style: the pin stays in the centre of the
// screen and you move the map under it (or tap a spot, or search an address).
//
// What it does for the customer:
//   * opens instantly (last known / saved spot), then jumps to the live GPS fix
//   * tells them WHY location failed (GPS off / permission denied / no signal)
//     and offers a one-tap fix, instead of silently showing Nairobi CBD
//   * search with suggestions: "Use my current location", recent places, and
//     live results (with a fallback provider and visible error/empty states)
//   * saves the confirmed spot on the device (DeliveryLocationService) so the
//     Home "Deliver to" header and outlet list follow it
//
// Returns (unchanged contract, so every existing caller keeps working):
//   Navigator.pop(context, {
//     'location': LatLng (google_maps_flutter type),
//     'address': String,
//     'detailedAddress': String,
//   })
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:latlong2/latlong.dart' as ll;

import 'package:aquagas/services/delivery_location_service.dart';
import 'package:aquagas/services/location_service.dart';

enum _GpsIssue { servicesOff, denied, deniedForever, noSignal }

class ChangeLocationScreen extends StatefulWidget {
  /// true (default): the confirmed spot becomes the customer's delivery location
  /// (Home "Deliver to"). Pass false when the picker is only used to choose a
  /// point for something else, e.g. parcel pickup / drop-off.
  final bool saveAsDeliveryLocation;

  const ChangeLocationScreen({super.key, this.saveAsDeliveryLocation = true});

  @override
  State<ChangeLocationScreen> createState() => _ChangeLocationScreenState();
}

class _ChangeLocationScreenState extends State<ChangeLocationScreen> with WidgetsBindingObserver {
  // Map tiles: Geoapify (OpenStreetMap data), falling back to the public OSM server.
  static const String _tileUrl =
      'https://maps.geoapify.com/v1/tile/osm-bright/{z}/{x}/{y}.png?apiKey=${DeliveryLocationService.geoapifyKey}';
  static const String _tileFallbackUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  static const String _userAgentPackage = 'com.Aquagas.customer';

  // Nairobi CBD - only used if we have nothing better, so the person can still pick a spot.
  static const ll.LatLng _nairobi = ll.LatLng(-1.2921, 36.8219);

  final MapController _map = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  ll.LatLng? _center; // null until the first position is known
  ll.LatLng? _gps; // where the phone says we are
  ll.LatLng? _pendingMove; // a move requested before the map was ready
  _GpsIssue? _gpsIssue;
  bool _findingGps = false;
  bool _mapReady = false;
  bool _userMoved = false; // true once the person has dragged the map themselves

  String _address = '';
  String _detailedAddress = '';
  bool _resolving = false;

  Timer? _geocodeDebounce;
  Timer? _searchDebounce;
  int _geocodeSeq = 0;
  int _searchSeq = 0;
  List<PlaceSuggestion> _results = <PlaceSuggestion>[];
  List<PlaceSuggestion> _recents = <PlaceSuggestion>[];
  bool _searching = false;
  bool _searchDone = false; // a search for the current text has finished
  bool _searchFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchFocus.addListener(() {
      if (mounted) setState(() {});
    });
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _geocodeDebounce?.cancel();
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _map.dispose();
    super.dispose();
  }

  // Coming back from the system settings screen -> try GPS again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _gpsIssue != null && !_findingGps) {
      _refreshGps();
    }
  }

  // ── start-up ──────────────────────────────────────────────────────────────
  Future<void> _init() async {
    final DeliveryLocation? saved = await DeliveryLocationService.load();
    final List<PlaceSuggestion> recents = await DeliveryLocationService.loadRecents();

    // Show the map immediately from whatever we already know; refine with GPS below.
    ll.LatLng? start;
    if (saved != null && saved.isManual) {
      start = ll.LatLng(saved.lat, saved.lng);
    } else {
      try {
        final Position? last = await Geolocator.getLastKnownPosition();
        if (last != null) start = ll.LatLng(last.latitude, last.longitude);
      } catch (_) {/* not available on every platform */}
    }
    if (!mounted) return;
    setState(() {
      _recents = recents;
      _center = start ?? _nairobi;
    });
    _reverseGeocode(_center!);
    _refreshGps(moveMap: saved == null || !saved.isManual);
  }

  /// Gets a fresh GPS fix. Moves the map to it unless the person is already
  /// somewhere they chose (or has started dragging the map).
  Future<void> _refreshGps({bool moveMap = true, bool force = false}) async {
    if (!mounted) return;
    setState(() => _findingGps = true);
    final ll.LatLng? gps = await _readGps();
    if (!mounted) return;
    setState(() {
      _findingGps = false;
      if (gps != null) _gps = gps;
    });
    if (gps != null && (force || (moveMap && !_userMoved))) _moveTo(gps);
  }

  Future<ll.LatLng?> _readGps() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _setIssue(_GpsIssue.servicesOff);
        return null;
      }
      LocationPermission p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.deniedForever) {
        _setIssue(_GpsIssue.deniedForever);
        return null;
      }
      if (p == LocationPermission.denied) {
        _setIssue(_GpsIssue.denied);
        return null;
      }
      try {
        final Position pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 10),
          ),
        );
        _setIssue(null);
        return ll.LatLng(pos.latitude, pos.longitude);
      } on TimeoutException {
        // Weak GPS (indoors): a recent fix is still far better than nothing.
        final Position? last = await Geolocator.getLastKnownPosition();
        if (last != null) {
          _setIssue(null);
          return ll.LatLng(last.latitude, last.longitude);
        }
        _setIssue(_GpsIssue.noSignal);
        return null;
      }
    } catch (e) {
      debugPrint('GPS read failed: $e');
      _setIssue(_GpsIssue.noSignal);
      return null;
    }
  }

  void _setIssue(_GpsIssue? issue) {
    if (!mounted) return;
    setState(() => _gpsIssue = issue);
  }

  void _moveTo(ll.LatLng p, [double zoom = 17]) {
    if (_mapReady) {
      _map.move(p, zoom);
    } else {
      _pendingMove = p;
    }
  }

  Future<void> _goToMyLocation() async {
    _searchFocus.unfocus();
    if (_gps != null) _moveTo(_gps!); // instant, then refine
    _userMoved = false;
    await _refreshGps(force: true);
    if (_gps == null && _gpsIssue != null) _snack(_issueMessage(_gpsIssue!));
  }

  String _issueMessage(_GpsIssue i) {
    switch (i) {
      case _GpsIssue.servicesOff:
        return 'Location is turned off on your phone.';
      case _GpsIssue.denied:
        return 'Location permission was denied.';
      case _GpsIssue.deniedForever:
        return 'Location permission is blocked. Enable it in app settings.';
      case _GpsIssue.noSignal:
        return "Couldn't get a GPS fix. Try again outdoors, or search below.";
    }
  }

  String _issueButton(_GpsIssue i) {
    switch (i) {
      case _GpsIssue.servicesOff:
        return 'Turn on';
      case _GpsIssue.deniedForever:
        return 'Settings';
      case _GpsIssue.denied:
      case _GpsIssue.noSignal:
        return 'Retry';
    }
  }

  Future<void> _fixIssue(_GpsIssue i) async {
    switch (i) {
      case _GpsIssue.servicesOff:
        await Geolocator.openLocationSettings();
        break;
      case _GpsIssue.deniedForever:
        await Geolocator.openAppSettings();
        break;
      case _GpsIssue.denied:
      case _GpsIssue.noSignal:
        await _refreshGps(force: true);
        break;
    }
  }

  // ── address lookup ────────────────────────────────────────────────────────
  void _onMapMoved(MapPosition pos, bool hasGesture) {
    final ll.LatLng? c = pos.center;
    if (c == null) return;
    _center = c;
    if (hasGesture) _userMoved = true;
    if (!hasGesture && !_mapReady) return;
    _geocodeDebounce?.cancel();
    setState(() => _resolving = true);
    _geocodeDebounce = Timer(const Duration(milliseconds: 600), () => _reverseGeocode(c));
  }

  Future<void> _reverseGeocode(ll.LatLng p) async {
    final int seq = ++_geocodeSeq;
    final ResolvedAddress? r = await DeliveryLocationService.reverseGeocode(p.latitude, p.longitude);
    if (!mounted || seq != _geocodeSeq) return;
    setState(() {
      if (r != null) {
        _address = r.address;
        _detailedAddress = r.detailed;
      } else {
        // The coordinates are still valid; don't block the booking on a failed lookup.
        _address = 'Dropped pin';
        _detailedAddress = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
      }
      _resolving = false;
    });
  }

  // ── search ────────────────────────────────────────────────────────────────
  void _onSearchChanged(String text) {
    _searchDebounce?.cancel();
    final String q = text.trim();
    if (q.length < 2) {
      _searchSeq++; // drop any in-flight search
      setState(() {
        _results = <PlaceSuggestion>[];
        _searching = false;
        _searchDone = false;
        _searchFailed = false;
      });
      return;
    }
    setState(() {
      _searching = true;
      _searchDone = false;
      _searchFailed = false;
    });
    _searchDebounce = Timer(const Duration(milliseconds: 350), () => _search(q));
  }

  Future<void> _search(String q) async {
    final int seq = ++_searchSeq;
    try {
      final ll.LatLng bias = _center ?? _nairobi;
      final List<PlaceSuggestion> out = await DeliveryLocationService.searchPlaces(
        q,
        biasLat: bias.latitude,
        biasLng: bias.longitude,
      );
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = out;
        _searching = false;
        _searchDone = true;
        _searchFailed = false;
      });
    } catch (e) {
      debugPrint('Search failed: $e');
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = <PlaceSuggestion>[];
        _searching = false;
        _searchDone = true;
        _searchFailed = true;
      });
    }
  }

  Future<void> _pickResult(PlaceSuggestion p) async {
    _searchFocus.unfocus();
    _searchDebounce?.cancel();
    _searchSeq++;
    setState(() {
      _results = <PlaceSuggestion>[];
      _searching = false;
      _searchDone = false;
      _searchCtrl.text = p.title;
    });
    _userMoved = true; // the person chose this spot; don't let a late GPS fix yank the map away
    _moveTo(ll.LatLng(p.lat, p.lng));
    final List<PlaceSuggestion> recents = await DeliveryLocationService.addRecent(p);
    if (mounted) setState(() => _recents = recents);
  }

  // ── confirm ───────────────────────────────────────────────────────────────
  Future<void> _confirm() async {
    final ll.LatLng? c = _center;
    if (c == null) return;
    // Confirming right on top of the GPS dot = "use my current location": keep
    // following the phone. Anywhere else = a spot the person chose; stay there.
    final bool followGps = _gps != null &&
        LocationService.calculateDistance(c.latitude, c.longitude, _gps!.latitude, _gps!.longitude) < 0.05;
    final String address = _address.isEmpty ? 'Dropped pin' : _address;
    if (widget.saveAsDeliveryLocation) {
      await DeliveryLocationService.save(DeliveryLocation(
        lat: c.latitude,
        lng: c.longitude,
        address: address,
        detailedAddress: _detailedAddress,
        isManual: !followGps,
      ));
    }
    if (!mounted) return;
    Navigator.pop(context, <String, dynamic>{
      'location': LatLng(c.latitude, c.longitude), // google_maps_flutter type, as before
      'address': address,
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
      // The address card should not ride up over the map when the keyboard opens.
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: const Text('Select Location'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
      ),
      body: _center == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(children: <Widget>[
              FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: _center!,
                  initialZoom: 16,
                  minZoom: 3,
                  maxZoom: 19,
                  onMapReady: () {
                    _mapReady = true;
                    final ll.LatLng? p = _pendingMove;
                    if (p != null) {
                      _pendingMove = null;
                      _map.move(p, 17);
                    }
                  },
                  onPositionChanged: _onMapMoved,
                  onTap: (TapPosition _, ll.LatLng point) {
                    _searchFocus.unfocus();
                    _userMoved = true;
                    _map.move(point, _map.camera.zoom);
                  },
                ),
                children: <Widget>[
                  TileLayer(
                    urlTemplate: _tileUrl,
                    fallbackUrl: _tileFallbackUrl,
                    userAgentPackageName: _userAgentPackage,
                    maxNativeZoom: 19,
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
              // Search box + suggestions (+ GPS problem banner when idle)
              Positioned(
                top: 12,
                left: 12,
                right: 12,
                child: Column(children: <Widget>[
                  _searchBox(),
                  if (_showDropdown) _dropdown() else if (_gpsIssue != null) _gpsBanner(_gpsIssue!),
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
                  onPressed: _findingGps ? null : _goToMyLocation,
                  child: _findingGps
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.my_location),
                ),
              ),
              // Address card + confirm
              Positioned(left: 16, right: 16, bottom: 16, child: _addressCard()),
            ]),
    );
  }

  bool get _hasQuery => _searchCtrl.text.trim().length >= 2;

  // Only while the search box is active; tapping the map closes it.
  bool get _showDropdown => _searchFocus.hasFocus;

  Widget _searchBox() {
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(12),
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocus,
        onChanged: _onSearchChanged,
        textInputAction: TextInputAction.search,
        onSubmitted: (String t) {
          _searchDebounce?.cancel();
          if (t.trim().length >= 2) {
            setState(() {
              _searching = true;
              _searchDone = false;
              _searchFailed = false;
            });
            _search(t.trim());
          }
        },
        decoration: InputDecoration(
          hintText: 'Search address, estate or landmark',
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
    );
  }

  Widget _dropdown() {
    final List<Widget> rows = <Widget>[];

    if (!_hasQuery) {
      // Nothing typed yet: offer the quick options.
      rows.add(ListTile(
        dense: true,
        leading: const Icon(Icons.my_location, color: Colors.blue),
        title: const Text('Use my current location'),
        subtitle: _gpsIssue == null ? null : Text(_issueMessage(_gpsIssue!), maxLines: 2),
        onTap: _goToMyLocation,
      ));
      for (final PlaceSuggestion r in _recents) {
        rows.add(_suggestionTile(r, recent: true));
      }
    } else if (_searchFailed) {
      rows.add(ListTile(
        dense: true,
        leading: const Icon(Icons.wifi_off, color: Colors.orange),
        title: const Text("Couldn't search right now"),
        subtitle: const Text('Check your internet connection, or move the pin on the map.'),
        trailing: TextButton(onPressed: () => _search(_searchCtrl.text.trim()), child: const Text('Retry')),
      ));
    } else if (_searching && _results.isEmpty) {
      rows.add(const ListTile(
        dense: true,
        leading: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        title: Text('Searching...'),
      ));
    } else if (_searchDone && _results.isEmpty) {
      rows.add(const ListTile(
        dense: true,
        leading: Icon(Icons.search_off),
        title: Text('No places found'),
        subtitle: Text('Try a nearby estate, road or landmark - or drop the pin on the map.'),
      ));
    } else {
      for (final PlaceSuggestion r in _results) {
        rows.add(_suggestionTile(r));
      }
    }

    return Container(
      margin: const EdgeInsets.only(top: 6),
      constraints: const BoxConstraints(maxHeight: 320),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const <BoxShadow>[BoxShadow(blurRadius: 6, color: Colors.black26)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: rows),
      ),
    );
  }

  Widget _suggestionTile(PlaceSuggestion p, {bool recent = false}) {
    return ListTile(
      dense: true,
      leading: Icon(recent ? Icons.history : Icons.place_outlined),
      title: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: p.subtitle.isEmpty ? null : Text(p.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () => _pickResult(p),
    );
  }

  Widget _gpsBanner(_GpsIssue issue) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Row(children: <Widget>[
        Icon(Icons.location_off, size: 20, color: Colors.orange.shade800),
        const SizedBox(width: 8),
        Expanded(
          child: Text(_issueMessage(issue), style: TextStyle(fontSize: 13, color: Colors.orange.shade900)),
        ),
        TextButton(onPressed: () => _fixIssue(issue), child: Text(_issueButton(issue))),
      ]),
    );
  }

  Widget _addressCard() {
    final bool ready = !_resolving && _address.isNotEmpty;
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
                  ready ? _address : 'Finding address...',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.black87),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_detailedAddress.isNotEmpty && ready)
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
              onPressed: (_center == null || !ready) ? null : _confirm,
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
