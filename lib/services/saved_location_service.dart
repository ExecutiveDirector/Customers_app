// lib/services/saved_location_service.dart
//
// The customer's chosen "Deliver to" location, kept on the device. The backend's
// users table has no address/location column, so this is what the Home header
// ("Deliver to ...") reads. Picking a location goes through [pickAndSave] so the
// header and the side menu behave the same.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:shared_preferences/shared_preferences.dart';

import '../screens/change_location_screen.dart';

class SavedLocation {
  final double lat;
  final double lng;
  final String address;
  final String detailedAddress;
  const SavedLocation({
    required this.lat,
    required this.lng,
    required this.address,
    this.detailedAddress = '',
  });

  LatLng get latLng => LatLng(lat, lng);

  /// Short text for the header: street + area, or whichever exists.
  String get label {
    final String a = address.trim();
    final String d = detailedAddress.trim();
    if (a.isEmpty || a == 'Dropped pin') return d.isNotEmpty ? d : a;
    if (d.isEmpty) return a;
    final String area = d.split(',').first.trim();
    return area.isEmpty || a.contains(area) ? a : '$a, $area';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'lat': lat,
        'lng': lng,
        'address': address,
        'detailedAddress': detailedAddress,
      };

  static SavedLocation? fromJson(Object? j) {
    if (j is! Map) return null;
    final num? lat = j['lat'] as num?;
    final num? lng = j['lng'] as num?;
    if (lat == null || lng == null) return null;
    return SavedLocation(
      lat: lat.toDouble(),
      lng: lng.toDouble(),
      address: (j['address'] ?? '').toString(),
      detailedAddress: (j['detailedAddress'] ?? '').toString(),
    );
  }
}

class SavedLocationService {
  static const String _key = 'delivery_location_v1';

  /// Lets the Home header update the moment a location is saved (from the header or the side menu).
  static final ValueNotifier<SavedLocation?> notifier = ValueNotifier<SavedLocation?>(null);

  static Future<SavedLocation?> load() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? raw = p.getString(_key);
      final SavedLocation? s = raw == null ? null : SavedLocation.fromJson(jsonDecode(raw));
      notifier.value = s;
      return s;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(SavedLocation loc) async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode(loc.toJson()));
    } catch (_) {/* the label just won't persist */}
    notifier.value = loc;
  }

  static Future<void> clear() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.remove(_key);
    } catch (_) {}
  }

  /// Opens the picker, saves what the person chose, and returns it (null if they backed out).
  static Future<SavedLocation?> pickAndSave(BuildContext context) async {
    final dynamic result = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute<dynamic>(builder: (_) => const ChangeLocationScreen()),
    );
    if (result is! Map || result['location'] is! LatLng) return null;
    final LatLng p = result['location'] as LatLng;
    final SavedLocation loc = SavedLocation(
      lat: p.latitude,
      lng: p.longitude,
      address: (result['address'] ?? '').toString(),
      detailedAddress: (result['detailedAddress'] ?? '').toString(),
    );
    await save(loc);
    return loc;
  }
}
