// lib/widgets/osm_map.dart
//
// Small OpenStreetMap map (flutter_map) used by the pickup, tracking and payment
// screens. No Google Maps key needed. It takes google_maps_flutter's LatLng so those
// screens keep their existing coordinate types.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:latlong2/latlong.dart' as ll;

const String _geoapifyKey = String.fromEnvironment(
  'GEOAPIFY_KEY',
  defaultValue: '46d6b25bcfb743a290349dbe55f79528',
);
const String _tileUrl = 'https://maps.geoapify.com/v1/tile/osm-bright/{z}/{x}/{y}.png?apiKey=$_geoapifyKey';
const String _tileFallbackUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

class OsmMapMarker {
  final LatLng position;
  final Color color;
  final IconData icon;

  /// Shown when the marker is tapped.
  final String? label;
  const OsmMapMarker({
    required this.position,
    this.color = Colors.red,
    this.icon = Icons.location_on,
    this.label,
  });
}

/// Lets a screen move the map (the equivalent of GoogleMapController.animateCamera).
class OsmMapController {
  final MapController _inner = MapController();
  bool _ready = false;

  void move(LatLng p, {double? zoom}) {
    if (!_ready) return;
    try {
      _inner.move(ll.LatLng(p.latitude, p.longitude), zoom ?? _inner.camera.zoom);
    } catch (_) {/* map not attached yet / already disposed */}
  }

  void dispose() {
    _ready = false;
    try {
      _inner.dispose();
    } catch (_) {}
  }
}

class OsmMap extends StatefulWidget {
  final LatLng center;
  final double zoom;
  final List<OsmMapMarker> markers;
  final OsmMapController? controller;
  final void Function(LatLng point)? onTap;

  /// Draw the phone's position as a blue dot (only if location permission is already granted;
  /// this never prompts).
  final bool showMyLocation;

  /// Small "centre on me" button in the corner (needs [showMyLocation]).
  final bool showLocateButton;

  const OsmMap({
    super.key,
    required this.center,
    this.zoom = 15,
    this.markers = const <OsmMapMarker>[],
    this.controller,
    this.onTap,
    this.showMyLocation = false,
    this.showLocateButton = false,
  });

  @override
  State<OsmMap> createState() => _OsmMapState();
}

class _OsmMapState extends State<OsmMap> {
  late final OsmMapController _own = OsmMapController();
  OsmMapController get _ctl => widget.controller ?? _own;
  ll.LatLng? _me;

  @override
  void initState() {
    super.initState();
    if (widget.showMyLocation) _readMe();
  }

  @override
  void didUpdateWidget(OsmMap old) {
    super.didUpdateWidget(old);
    if (widget.showMyLocation && !old.showMyLocation) _readMe();
  }

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  Future<void> _readMe() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      final LocationPermission p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return;
      final Position pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 10));
      if (mounted) setState(() => _me = ll.LatLng(pos.latitude, pos.longitude));
    } catch (_) {/* the dot is optional */}
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: <Widget>[
      FlutterMap(
        mapController: _ctl._inner,
        options: MapOptions(
          initialCenter: ll.LatLng(widget.center.latitude, widget.center.longitude),
          initialZoom: widget.zoom,
          minZoom: 3,
          maxZoom: 19,
          onMapReady: () => _ctl._ready = true,
          onTap: widget.onTap == null
              ? null
              : (TapPosition _, ll.LatLng p) => widget.onTap!(LatLng(p.latitude, p.longitude)),
        ),
        children: <Widget>[
          TileLayer(
            urlTemplate: _tileUrl,
            fallbackUrl: _tileFallbackUrl,
            userAgentPackageName: 'com.Aquagas.customer',
            maxNativeZoom: 19,
            // Dropped tile downloads happen on weak networks: handled here, never reported as crashes.
            errorTileCallback: (TileImage tile, Object error, StackTrace? st) {},
          ),
          if (_me != null)
            MarkerLayer(markers: <Marker>[
              Marker(
                point: _me!,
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
          MarkerLayer(markers: <Marker>[
            for (final OsmMapMarker m in widget.markers)
              Marker(
                point: ll.LatLng(m.position.latitude, m.position.longitude),
                width: 44,
                height: 44,
                // Pin icons have their tip at the bottom: lift the icon so the tip sits on the point.
                child: Transform.translate(
                  offset: const Offset(0, -22),
                  child: Tooltip(
                    message: m.label ?? '',
                    triggerMode: m.label == null ? TooltipTriggerMode.manual : TooltipTriggerMode.tap,
                    child: Icon(m.icon, size: 44, color: m.color, shadows: const <Shadow>[
                      Shadow(blurRadius: 4, color: Colors.black38),
                    ]),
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
      if (widget.showMyLocation && widget.showLocateButton && _me != null)
        Positioned(
          right: 10,
          top: 10,
          child: FloatingActionButton.small(
            heroTag: null,
            backgroundColor: Colors.white,
            foregroundColor: Colors.black87,
            onPressed: () => _ctl.move(LatLng(_me!.latitude, _me!.longitude), zoom: 16),
            child: const Icon(Icons.my_location),
          ),
        ),
    ]);
  }
}
