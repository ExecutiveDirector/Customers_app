// lib/services/delivery_location_service.dart
//
// One place for everything about "where am I delivering to":
//   * the customer's chosen delivery spot (saved on the device)
//   * reverse geocoding (lat/lng -> readable address)
//   * place search / suggestions (OpenStreetMap Nominatim, no API key)
//   * a short "recent places" list for suggestions
//
// Both the Home header and the location picker read/write through here, so
// they can never disagree.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// The spot the customer wants their order delivered to.
class DeliveryLocation {
  final double lat;
  final double lng;
  final String address;
  final String detailedAddress;

  /// true  = the customer picked this spot by hand (stay here, ignore GPS drift)
  /// false = "use my current location" (keep following the phone's GPS)
  final bool isManual;

  const DeliveryLocation({
    required this.lat,
    required this.lng,
    required this.address,
    required this.detailedAddress,
    required this.isManual,
  });

  /// Short text for the "Deliver to" header.
  String get label => ResolvedAddress.shortLabel(address, detailedAddress);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'lat': lat,
        'lng': lng,
        'address': address,
        'detailedAddress': detailedAddress,
        'isManual': isManual,
      };

  static DeliveryLocation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final num? lat = raw['lat'] as num?;
    final num? lng = raw['lng'] as num?;
    if (lat == null || lng == null) return null;
    return DeliveryLocation(
      lat: lat.toDouble(),
      lng: lng.toDouble(),
      address: (raw['address'] ?? '').toString(),
      detailedAddress: (raw['detailedAddress'] ?? '').toString(),
      isManual: raw['isManual'] != false,
    );
  }
}

/// Result of a reverse-geocode lookup.
class ResolvedAddress {
  final String address;
  final String detailed;
  const ResolvedAddress(this.address, this.detailed);

  String get label => shortLabel(address, detailed);

  static String shortLabel(String address, String detailed) {
    final String a = address.trim();
    if (a.isNotEmpty && a != 'Dropped pin') return a;
    return detailed.trim();
  }
}

/// One search suggestion.
class PlaceSuggestion {
  final String title;
  final String subtitle;
  final double lat;
  final double lng;
  const PlaceSuggestion({
    required this.title,
    required this.subtitle,
    required this.lat,
    required this.lng,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'subtitle': subtitle,
        'lat': lat,
        'lng': lng,
      };

  static PlaceSuggestion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final num? lat = raw['lat'] as num?;
    final num? lng = raw['lng'] as num?;
    if (lat == null || lng == null) return null;
    return PlaceSuggestion(
      title: (raw['title'] ?? '').toString(),
      subtitle: (raw['subtitle'] ?? '').toString(),
      lat: lat.toDouble(),
      lng: lng.toDouble(),
    );
  }
}

class DeliveryLocationService {
  DeliveryLocationService._();

  static const String _userAgent = 'AquaGas-Customer/1.0 (com.Aquagas.customer)';
  static const String _kLocation = 'delivery_location_v1';
  static const String _kRecents = 'recent_places_v1';
  static const Duration _timeout = Duration(seconds: 8);

  /// Bumps every time the saved delivery location changes. Screens listen to
  /// this so Home refreshes no matter which screen the change came from.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  // ── saved delivery location ──────────────────────────────────────────────
  static Future<DeliveryLocation?> load() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? raw = p.getString(_kLocation);
      if (raw == null || raw.isEmpty) return null;
      return DeliveryLocation.fromJson(json.decode(raw));
    } catch (e) {
      debugPrint('DeliveryLocation load failed: $e');
      return null;
    }
  }

  static Future<void> save(DeliveryLocation loc) async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kLocation, json.encode(loc.toJson()));
    } catch (e) {
      debugPrint('DeliveryLocation save failed: $e');
    }
    changes.value++;
  }

  static Future<void> clear() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.remove(_kLocation);
    } catch (_) {}
    changes.value++;
  }

  // ── recent places ────────────────────────────────────────────────────────
  static Future<List<PlaceSuggestion>> loadRecents() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? raw = p.getString(_kRecents);
      if (raw == null || raw.isEmpty) return <PlaceSuggestion>[];
      final List<dynamic> list = json.decode(raw) as List<dynamic>;
      return <PlaceSuggestion>[
        for (final dynamic e in list)
          if (PlaceSuggestion.fromJson(e) != null) PlaceSuggestion.fromJson(e)!,
      ];
    } catch (_) {
      return <PlaceSuggestion>[];
    }
  }

  static Future<List<PlaceSuggestion>> addRecent(PlaceSuggestion place) async {
    final List<PlaceSuggestion> all = await loadRecents();
    all.removeWhere((PlaceSuggestion r) =>
        r.title == place.title &&
        (r.lat - place.lat).abs() < 0.0005 &&
        (r.lng - place.lng).abs() < 0.0005);
    all.insert(0, place);
    final List<PlaceSuggestion> trimmed = all.take(5).toList();
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(
          _kRecents, json.encode(trimmed.map((PlaceSuggestion e) => e.toJson()).toList()));
    } catch (_) {}
    return trimmed;
  }

  // ── reverse geocoding ────────────────────────────────────────────────────
  /// lat/lng -> address using OpenStreetMap Nominatim.
  /// Returns null on failure so callers can fall back to coordinates.
  static Future<ResolvedAddress?> reverseGeocode(double lat, double lng) async {
    // Three free OpenStreetMap-based providers; the first that answers wins, so one
    // slow/blocked service doesn't leave the person with a bare "Dropped pin".
    final List<Future<ResolvedAddress?> Function()> providers = <Future<ResolvedAddress?> Function()>[
      () => _geoapifyReverse(lat, lng),
      () => _photonReverse(lat, lng),
      () => _nominatimReverse(lat, lng),
    ];
    for (final Future<ResolvedAddress?> Function() call in providers) {
      try {
        final ResolvedAddress? r = await call();
        if (r != null) return r;
      } catch (e) {
        debugPrint('Reverse geocode provider failed: $e');
      }
    }
    return null;
  }

  // Free Geoapify key (also used for the map tiles). Override with --dart-define=GEOAPIFY_KEY=...
  static const String _geoapifyKey = String.fromEnvironment(
    'GEOAPIFY_KEY',
    defaultValue: '46d6b25bcfb743a290349dbe55f79528',
  );

  static Future<ResolvedAddress?> _geoapifyReverse(double lat, double lng) async {
    final Uri url = Uri.https('api.geoapify.com', '/v1/geocode/reverse', <String, String>{
      'lat': '$lat',
      'lon': '$lng',
      'lang': 'en',
      'apiKey': _geoapifyKey,
    });
    final http.Response res = await http.get(url).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final List<dynamic> feats =
        ((json.decode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>?) ?? <dynamic>[];
    if (feats.isEmpty) return null;
    final Map<String, dynamic> p =
        ((feats.first as Map<String, dynamic>)['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final String address = _firstNonEmpty(<Object?>[p['street'], p['address_line1'], p['suburb'], p['name']]);
    final String detailed = _join(<Object?>[p['suburb'], p['city'] ?? p['county'], p['state']]);
    if (address.isEmpty && detailed.isEmpty) return null;
    return ResolvedAddress(address.isEmpty ? 'Dropped pin' : address, detailed);
  }

  static Future<ResolvedAddress?> _photonReverse(double lat, double lng) async {
    final Uri url = Uri.https('photon.komoot.io', '/reverse', <String, String>{
      'lat': '$lat',
      'lon': '$lng',
      'lang': 'en',
    });
    final http.Response res =
        await http.get(url, headers: <String, String>{'User-Agent': _userAgent}).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final List<dynamic> feats =
        ((json.decode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>?) ?? <dynamic>[];
    if (feats.isEmpty) return null;
    final Map<String, dynamic> p =
        ((feats.first as Map<String, dynamic>)['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final String address = _firstNonEmpty(<Object?>[p['street'], p['name'], p['district']]);
    final String detailed = _join(<Object?>[p['district'], p['city'], p['state']]);
    if (address.isEmpty && detailed.isEmpty) return null;
    return ResolvedAddress(address.isEmpty ? 'Dropped pin' : address, detailed);
  }

  static Future<ResolvedAddress?> _nominatimReverse(double lat, double lng) async {
    final Uri url = Uri.https('nominatim.openstreetmap.org', '/reverse', <String, String>{
      'format': 'jsonv2',
      'lat': '$lat',
      'lon': '$lng',
      'zoom': '18',
      'addressdetails': '1',
      'accept-language': 'en',
    });
    final http.Response res =
        await http.get(url, headers: <String, String>{'User-Agent': _userAgent}).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
    final Map<String, dynamic> a =
        (data['address'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final String address = _firstNonEmpty(<Object?>[
      data['name'],
      a['road'],
      a['neighbourhood'],
      a['suburb'],
      (data['display_name'] ?? '').toString().split(',').first,
    ]);
    final String detailed = _join(<Object?>[
      a['suburb'] ?? a['neighbourhood'],
      a['city'] ?? a['town'] ?? a['county'],
      a['state'],
    ]);
    if (address.isEmpty && detailed.isEmpty) return null;
    return ResolvedAddress(address.isEmpty ? 'Dropped pin' : address, detailed);
  }

  // ── place search ─────────────────────────────────────────────────────────
  /// Suggestions for what the customer typed (OpenStreetMap Nominatim).
  /// Returns an empty list when nothing matches; THROWS if the request fails
  /// (so the UI can show "check your connection").
  static Future<List<PlaceSuggestion>> searchPlaces(
    String query, {
    double? biasLat,
    double? biasLng,
  }) async {
    // Geoapify (made for type-as-you-go suggestions) -> Photon -> Nominatim. The first
    // provider with results wins. Only if EVERY provider fails do we throw, so the UI
    // can say "check your connection"; if some answered with nothing, that is just "no matches".
    final List<Future<List<PlaceSuggestion>> Function()> providers = <Future<List<PlaceSuggestion>> Function()>[
      () => _geoapifySearch(query, biasLat, biasLng),
      () => _photonSearch(query, biasLat, biasLng),
      () => _nominatimSearch(query, biasLat, biasLng),
    ];
    Object? lastError;
    bool anyAnswered = false;
    for (final Future<List<PlaceSuggestion>> Function() call in providers) {
      try {
        final List<PlaceSuggestion> r = await call();
        anyAnswered = true;
        if (r.isNotEmpty) return r;
      } catch (e) {
        lastError = e;
        debugPrint('Place search provider failed: $e');
      }
    }
    if (!anyAnswered && lastError != null) throw lastError;
    return <PlaceSuggestion>[];
  }

  static Future<List<PlaceSuggestion>> _geoapifySearch(String q, double? biasLat, double? biasLng) async {
    final Map<String, String> params = <String, String>{
      'text': q,
      'filter': 'countrycode:ke',
      'limit': '8',
      'lang': 'en',
      'apiKey': _geoapifyKey,
    };
    if (biasLat != null && biasLng != null) params['bias'] = 'proximity:$biasLng,$biasLat';
    final http.Response res =
        await http.get(Uri.https('api.geoapify.com', '/v1/geocode/autocomplete', params)).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final List<dynamic> feats =
        ((json.decode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>?) ?? <dynamic>[];
    final List<PlaceSuggestion> out = <PlaceSuggestion>[];
    for (final dynamic f in feats) {
      final Map<String, dynamic> p = ((f as Map<String, dynamic>)['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      final num? lat = p['lat'] as num?;
      final num? lon = p['lon'] as num?;
      final String title = _firstNonEmpty(<Object?>[p['address_line1'], p['name'], p['formatted']]);
      if (lat == null || lon == null || title.isEmpty) continue;
      out.add(PlaceSuggestion(
        title: title,
        subtitle: (p['address_line2'] ?? '').toString(),
        lat: lat.toDouble(),
        lng: lon.toDouble(),
      ));
    }
    return out;
  }

  static Future<List<PlaceSuggestion>> _photonSearch(String q, double? biasLat, double? biasLng) async {
    final Map<String, String> params = <String, String>{
      'q': q,
      'limit': '8',
      'lang': 'en',
      'bbox': '33.9,-4.8,41.9,5.1', // Kenya
    };
    if (biasLat != null && biasLng != null) {
      params['lat'] = '$biasLat';
      params['lon'] = '$biasLng';
    }
    final http.Response res = await http
        .get(Uri.https('photon.komoot.io', '/api/', params), headers: <String, String>{'User-Agent': _userAgent})
        .timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final List<dynamic> feats =
        ((json.decode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>?) ?? <dynamic>[];
    final List<PlaceSuggestion> out = <PlaceSuggestion>[];
    for (final dynamic f in feats) {
      final Map<String, dynamic> feat = f as Map<String, dynamic>;
      final List<dynamic>? c = (feat['geometry'] as Map<String, dynamic>?)?['coordinates'] as List<dynamic>?;
      if (c == null || c.length < 2) continue;
      final Map<String, dynamic> p = (feat['properties'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      final String name = _firstNonEmpty(<Object?>[p['name'], p['street']]);
      final String sub = _join(<Object?>[p['street'] != name ? p['street'] : null, p['district'], p['city'], p['state']]);
      if (name.isEmpty && sub.isEmpty) continue;
      out.add(PlaceSuggestion(
        title: name.isEmpty ? sub : name,
        subtitle: name.isEmpty ? '' : sub,
        lat: (c[1] as num).toDouble(),
        lng: (c[0] as num).toDouble(),
      ));
    }
    return out;
  }

  static Future<List<PlaceSuggestion>> _nominatimSearch(
      String q, double? biasLat, double? biasLng) async {
    final Map<String, String> params = <String, String>{
      'q': q,
      'format': 'jsonv2',
      'countrycodes': 'ke',
      'limit': '8',
      'addressdetails': '1',
      'accept-language': 'en',
    };
    if (biasLat != null && biasLng != null) {
      // Prefer (not require) results around the customer: left,top,right,bottom.
      params['viewbox'] =
          '${biasLng - 0.5},${biasLat + 0.5},${biasLng + 0.5},${biasLat - 0.5}';
    }
    final Uri url = Uri.https('nominatim.openstreetmap.org', '/search', params);
    final http.Response res =
        await http.get(url, headers: <String, String>{'User-Agent': _userAgent}).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final List<dynamic> data = json.decode(res.body) as List<dynamic>;
    final List<PlaceSuggestion> out = <PlaceSuggestion>[];
    for (final dynamic item in data) {
      final Map<String, dynamic> m = item as Map<String, dynamic>;
      final double? lat = double.tryParse((m['lat'] ?? '').toString());
      final double? lon = double.tryParse((m['lon'] ?? '').toString());
      if (lat == null || lon == null) continue;
      final String display = (m['display_name'] ?? '').toString();
      final List<String> parts = display.split(',').map((String s) => s.trim()).toList();
      final String name = (m['name'] ?? '').toString().trim();
      final String title = name.isNotEmpty ? name : (parts.isNotEmpty ? parts.first : display);
      if (title.isEmpty) continue;
      out.add(PlaceSuggestion(
        title: title,
        subtitle: parts.length > 1 ? parts.skip(1).take(3).join(', ') : '',
        lat: lat,
        lng: lon,
      ));
    }
    return out;
  }

  // ── helpers ──────────────────────────────────────────────────────────────
  static String _firstNonEmpty(List<Object?> values) {
    for (final Object? v in values) {
      final String s = (v ?? '').toString().trim();
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  static String _join(List<Object?> values) {
    final List<String> parts = <String>[];
    for (final Object? v in values) {
      final String s = (v ?? '').toString().trim();
      if (s.isNotEmpty && !parts.contains(s)) parts.add(s);
    }
    return parts.join(', ');
  }
}
