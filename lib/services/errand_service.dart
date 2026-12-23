// lib/services/errand_service.dart
//
// "Shop for me": the customer lists what they need, a rider buys it and brings it over.
// Pricing and booking go through /api/v1/errands; reading, canceling and retrying the M-Pesa
// prompt reuse ParcelService (errands are parcels on the server, `Parcel.errand` is set).
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:aquagas/services/auth_service.dart';
import 'package:aquagas/services/parcel_service.dart';

double _d(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

class ErrandConfig {
  final double serviceFee;
  final double minBudget;
  final double maxBudget;
  final int maxItems;
  final bool mpesa;
  final String howItWorks;
  final String prohibited;

  const ErrandConfig({
    required this.serviceFee,
    required this.minBudget,
    required this.maxBudget,
    required this.maxItems,
    required this.mpesa,
    required this.howItWorks,
    required this.prohibited,
  });

  /// Used when the config call fails so the screen still works.
  static const ErrandConfig fallback = ErrandConfig(
    serviceFee: 50,
    minBudget: 50,
    maxBudget: 20000,
    maxItems: 30,
    mpesa: true,
    howItWorks: 'You pay the delivery fee and your shopping budget up front. The rider buys your items, '
        'sends you the receipt, and any money left from the budget goes back to your wallet.',
    prohibited: 'No alcohol, tobacco, prescription medicine, weapons or anything illegal.',
  );

  factory ErrandConfig.fromJson(Map<String, dynamic> j) {
    final Map<String, dynamic> pm = (j['payment_methods'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    return ErrandConfig(
      serviceFee: _d(j['service_fee']),
      minBudget: _d(j['min_budget']) <= 0 ? 50 : _d(j['min_budget']),
      maxBudget: _d(j['max_budget']) <= 0 ? 20000 : _d(j['max_budget']),
      maxItems: _i(j['max_items']) <= 0 ? 30 : _i(j['max_items']),
      mpesa: pm['mpesa'] == true,
      howItWorks: (j['how_it_works'] ?? fallback.howItWorks).toString(),
      prohibited: (j['prohibited'] ?? fallback.prohibited).toString(),
    );
  }
}

class ErrandQuote {
  final String quoteId;
  final DateTime expiresAt;
  final double distanceKm;
  final int durationMin;
  final bool riderPicksStore;
  final double deliveryFee;
  final double serviceFee;
  final double budget;
  final double total;

  const ErrandQuote({
    required this.quoteId,
    required this.expiresAt,
    required this.distanceKm,
    required this.durationMin,
    required this.riderPicksStore,
    required this.deliveryFee,
    required this.serviceFee,
    required this.budget,
    required this.total,
  });

  bool get expired => DateTime.now().isAfter(expiresAt);

  factory ErrandQuote.fromJson(Map<String, dynamic> j) => ErrandQuote(
        quoteId: j['quote_id'].toString(),
        expiresAt: DateTime.tryParse('${j['expires_at']}') ?? DateTime.now().add(const Duration(minutes: 10)),
        distanceKm: _d(j['distance_km']),
        durationMin: _i(j['duration_min']),
        riderPicksStore: j['rider_picks_store'] == true,
        deliveryFee: _d(j['delivery_fee']),
        serviceFee: _d(j['service_fee']),
        budget: _d(j['budget']),
        total: _d(j['total']),
      );
}

/// A shop near the delivery place, with an estimated price for the list when one is known.
class ErrandShop {
  final String id;
  final String name;
  final String address;
  final double lat;
  final double lng;
  final double distanceKm;
  final List<ErrandShopLine> matched;
  final List<String> missing;
  final double? estimateTotal; // null = no prices for this shop
  final double? suggestedBudget;
  final bool isFuel; // petrol station, listed for cooking gas
  final String? priceSource;

  const ErrandShop({
    required this.id,
    required this.name,
    required this.address,
    required this.lat,
    required this.lng,
    required this.distanceKm,
    required this.matched,
    required this.missing,
    required this.estimateTotal,
    required this.suggestedBudget,
    this.isFuel = false,
    this.priceSource,
  });

  factory ErrandShop.fromJson(Map<String, dynamic> j) => ErrandShop(
        id: j['id'].toString(),
        name: (j['name'] ?? 'Shop').toString(),
        address: (j['address'] ?? '').toString(),
        lat: _d(j['lat']),
        lng: _d(j['lng']),
        distanceKm: _d(j['distance_km']),
        matched: <ErrandShopLine>[
          for (final dynamic e in (j['matched'] as List<dynamic>?) ?? const <dynamic>[])
            ErrandShopLine(
              item: (e['item'] ?? '').toString(),
              qty: _i(e['qty']),
              lineTotal: _d(e['line_total']),
            ),
        ],
        missing: <String>[for (final dynamic e in (j['missing'] as List<dynamic>?) ?? const <dynamic>[]) e.toString()],
        estimateTotal: j['estimate_total'] == null ? null : _d(j['estimate_total']),
        isFuel: j['source'] == 'fuel',
        priceSource: j['price_source']?.toString(),
        suggestedBudget: j['suggested_budget'] == null ? null : _d(j['suggested_budget']),
      );
}

class ErrandShopLine {
  final String item;
  final int qty;
  final double lineTotal;
  const ErrandShopLine({required this.item, required this.qty, required this.lineTotal});
}

class ErrandService {
  static const String _baseUrl = 'https://aquagas-backend.onrender.com/api/v1/errands';
  final AuthService _auth = AuthService();

  Future<Map<String, String>> _headers() async {
    final String? token = await _auth.getToken();
    return <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  ParcelException _error(http.Response r) {
    String msg = 'Something went wrong. Please try again.';
    String? code;
    try {
      final dynamic b = jsonDecode(r.body);
      if (b is Map<String, dynamic>) {
        msg = (b['error'] ?? b['message'] ?? msg).toString();
        code = b['code']?.toString();
      }
    } catch (_) {}
    if (r.statusCode == 401) msg = 'Please sign in again to continue.';
    if (r.statusCode == 404) msg = 'Shop for me is not available yet. Please try again soon.';
    return ParcelException(msg, statusCode: r.statusCode, code: code);
  }

  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on ParcelException {
      rethrow;
    } on TimeoutException {
      throw const ParcelException('Connection timed out. Please try again.');
    } catch (_) {
      throw const ParcelException('No connection. Check your internet and try again.');
    }
  }

  Map<String, dynamic> _point(ParcelPoint p, {String? name}) => <String, dynamic>{
        'lat': p.lat,
        'lng': p.lng,
        'address': p.address,
        if (name != null) 'name': name,
      };

  Future<ErrandConfig> getConfig() async {
    try {
      final http.Response r = await http
          .get(Uri.parse('$_baseUrl/config'), headers: await _headers())
          .timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return ErrandConfig.fallback;
      final Map<String, dynamic> b = jsonDecode(r.body) as Map<String, dynamic>;
      return ErrandConfig.fromJson((b['data'] as Map<String, dynamic>?) ?? b);
    } catch (_) {
      return ErrandConfig.fallback;
    }
  }

  /// Shops near the delivery place, nearest first.
  Future<List<ErrandShop>> nearbyShops({required ParcelPoint dropoff, required List<ErrandItem> items}) {
    return _guard(() async {
      final http.Response r = await http
          .post(
            Uri.parse('$_baseUrl/shops'),
            headers: await _headers(),
            body: jsonEncode(<String, dynamic>{
              'lat': dropoff.lat,
              'lng': dropoff.lng,
              'items': items.map((ErrandItem e) => e.toJson()).toList(),
            }),
          )
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) throw _error(r);
      final Map<String, dynamic> data = (jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>;
      return <ErrandShop>[
        for (final dynamic e in (data['shops'] as List<dynamic>?) ?? const <dynamic>[])
          ErrandShop.fromJson(e as Map<String, dynamic>),
      ];
    });
  }

  /// [store] null = the rider chooses the nearest shop.
  Future<ErrandQuote> quote({
    required ParcelPoint? store,
    required ParcelPoint dropoff,
    required List<ErrandItem> items,
    required double budget,
    required String size,
  }) {
    return _guard(() async {
      final http.Response r = await http
          .post(
            Uri.parse('$_baseUrl/quote'),
            headers: await _headers(),
            body: jsonEncode(<String, dynamic>{
              if (store != null) 'store': _point(store),
              'dropoff': _point(dropoff),
              'items': items.map((ErrandItem e) => e.toJson()).toList(),
              'budget': budget.round(),
              'size': size,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw _error(r);
      return ErrandQuote.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  /// [paymentMethod]: wallet | mpesa (errands are paid up front).
  Future<Parcel> create({
    required ErrandQuote quote,
    required ParcelPoint? store,
    required String? storeName,
    required ParcelPoint dropoff,
    required List<ErrandItem> items,
    required String size,
    required String customerName,
    required String customerPhone,
    required String paymentMethod,
    String? mpesaPhone,
    String? dropoffNote,
    String? notes,
  }) {
    return _guard(() async {
      final http.Response r = await http
          .post(
            Uri.parse(_baseUrl),
            headers: await _headers(),
            body: jsonEncode(<String, dynamic>{
              'quote_id': quote.quoteId,
              if (store != null) 'store': _point(store, name: storeName),
              'dropoff': <String, dynamic>{
                ..._point(dropoff),
                if (dropoffNote != null && dropoffNote.isNotEmpty) 'instructions': dropoffNote,
              },
              'items': items.map((ErrandItem e) => e.toJson()).toList(),
              'budget': quote.budget.round(),
              'size': size,
              'customer': <String, dynamic>{'name': customerName, 'phone': customerPhone},
              'payment_method': paymentMethod,
              if (mpesaPhone != null) 'mpesa_phone': mpesaPhone,
              if (notes != null && notes.isNotEmpty) 'notes': notes,
            }),
          )
          .timeout(const Duration(seconds: 45));
      if (r.statusCode != 200 && r.statusCode != 201) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }
}
