// lib/services/delivery_location_service.dart
//
// One place for everything about "where am I delivering to":
//   * the customer's chosen delivery spot (saved on the device)
//   * reverse geocoding (lat/lng -> readable address)
//   * place search / suggestions, with a fallback provider so search keeps
//     working if the primary one is down, rate-limited or blocked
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

  /// Free Geoapify key (OpenStreetMap data). Override with
  /// --dart-define=GEOAPIFY_KEY=... ; for heavy traffic move it behind the backend.
  static const String geoapifyKey = String.fromEnvironment(
    'GEOAPIFY_KEY',
    defaultValue: '46d6b25bcfb743a290349dbe55f79528',
  );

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
  /// lat/lng -> address. Tries Geoapify, then OpenStreetMap Nominatim.
  /// Returns null only if both fail, so callers can fall back to coordinates.
  static Future<ResolvedAddress?> reverseGeocode(double lat, double lng) async {
    try {
      final ResolvedAddress? r = await _geoapifyReverse(lat, lng);
      if (r != null) return r;
    } catch (e) {
      debugPrint('Geoapify reverse failed: $e');
    }
    try {
      return await _nominatimReverse(lat, lng);
    } catch (e) {
      debugPrint('Nominatim reverse failed: $e');
      return null;
    }
  }

  static Future<ResolvedAddress?> _geoapifyReverse(double lat, double lng) async {
    final Uri url = Uri.https('api.geoapify.com', '/v1/geocode/reverse', <String, String>{
      'lat': '$lat',
      'lon': '$lng',
      'lang': 'en',
      'apiKey': geoapifyKey,
    });
    final http.Response res = await http.get(url).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
    final List<dynamic> feats = (data['features'] as List<dynamic>?) ?? <dynamic>[];
    if (feats.isEmpty) return null;
    final Map<String, dynamic> props =
        (feats.first as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
    final String address = _firstNonEmpty(<Object?>[
      props['address_line1'],
      props['street'],
      props['formatted'],
    ]);
    final String detailed = _join(<Object?>[
      props['suburb'],
      props['city'],
      props['state'],
    ]);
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
  /// Suggestions for what the customer typed. Tries Geoapify, then Nominatim.
  /// Returns an empty list when nothing matches; THROWS only if every
  /// provider failed (so the UI can show "check your connection").
  static Future<List<PlaceSuggestion>> searchPlaces(
    String query, {
    double? biasLat,
    double? biasLng,
  }) async {
    Object? firstError;
    try {
      final List<PlaceSuggestion> r = await _geoapifySearch(query, biasLat, biasLng);
      if (r.isNotEmpty) return r;
    } catch (e) {
      firstError = e;
      debugPrint('Geoapify search failed: $e');
    }
    try {
      return await _nominatimSearch(query, biasLat, biasLng);
    } catch (e) {
      debugPrint('Nominatim search failed: $e');
      // Geoapify answered fine (just no matches) -> not an error for the user.
      if (firstError == null) return <PlaceSuggestion>[];
      rethrow;
    }
  }

  static Future<List<PlaceSuggestion>> _geoapifySearch(
      String q, double? biasLat, double? biasLng) async {
    final Map<String, String> params = <String, String>{
      'text': q,
      'filter': 'countrycode:ke',
      'limit': '8',
      'lang': 'en',
      'apiKey': geoapifyKey,
    };
    if (biasLat != null && biasLng != null) {
      params['bias'] = 'proximity:$biasLng,$biasLat';
    }
    final Uri url = Uri.https('api.geoapify.com', '/v1/geocode/autocomplete', params);
    final http.Response res = await http.get(url).timeout(_timeout);
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final Map<String, dynamic> data = json.decode(res.body) as Map<String, dynamic>;
    final List<PlaceSuggestion> out = <PlaceSuggestion>[];
    for (final dynamic f in (data['features'] as List<dynamic>?) ?? <dynamic>[]) {
      final Map<String, dynamic> p =
          (f as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
      final num? lat = p['lat'] as num?;
      final num? lon = p['lon'] as num?;
      if (lat == null || lon == null) continue;
      final String title = _firstNonEmpty(<Object?>[p['address_line1'], p['name'], p['formatted']]);
      if (title.isEmpty) continue;
      out.add(PlaceSuggestion(
        title: title,
        subtitle: (p['address_line2'] ?? '').toString(),
        lat: lat.toDouble(),
        lng: lon.toDouble(),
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
