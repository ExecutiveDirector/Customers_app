// lib/services/parcel_service.dart
//
// Parcel delivery: models + API client for /api/v1/parcels.
// The server is the source of truth for the fare. The app asks for a quote
// (distance-based), shows it, then books with the signed `quote_id` so the
// price the customer saw is the price they pay.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:aquagas/services/auth_service.dart';

double _d(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
String? _s(dynamic v) => v == null ? null : v.toString();

class ParcelException implements Exception {
  final String message;
  final int? statusCode;
  final String? code; // QUOTE_EXPIRED | QUOTE_MISMATCH | ...
  const ParcelException(this.message, {this.statusCode, this.code});
  bool get quoteStale => code == 'QUOTE_EXPIRED' || code == 'QUOTE_MISMATCH';
  @override
  String toString() => message;
}

class ParcelSize {
  final String id; // small | medium | large
  final String label;
  final String hint;
  final double surcharge;
  const ParcelSize({required this.id, required this.label, required this.hint, required this.surcharge});

  factory ParcelSize.fromJson(Map<String, dynamic> j) => ParcelSize(
        id: j['id'].toString(),
        label: (j['label'] ?? j['id']).toString(),
        hint: (j['hint'] ?? '').toString(),
        surcharge: _d(j['surcharge']),
      );
}

class ParcelConfig {
  final double baseFare;
  final double perKm;
  final double minFare;
  final double maxKm;
  final List<ParcelSize> sizes;
  final bool mpesa;
  final bool cash;
  final double cashMax;
  final String prohibited;

  const ParcelConfig({
    required this.baseFare,
    required this.perKm,
    required this.minFare,
    required this.maxKm,
    required this.sizes,
    required this.mpesa,
    required this.cash,
    required this.cashMax,
    required this.prohibited,
  });

  /// Used when the config call fails so the screen still works.
  static const ParcelConfig fallback = ParcelConfig(
    baseFare: 60,
    perKm: 25,
    minFare: 120,
    maxKm: 40,
    sizes: <ParcelSize>[
      ParcelSize(id: 'small', label: 'Small', hint: 'Documents, envelopes, phones (up to 2 kg)', surcharge: 0),
      ParcelSize(id: 'medium', label: 'Medium', hint: 'Shoebox to backpack size (up to 10 kg)', surcharge: 30),
      ParcelSize(id: 'large', label: 'Large', hint: 'Big box or bulky item (up to 30 kg)', surcharge: 80),
    ],
    mpesa: true,
    cash: true,
    cashMax: 10000,
    prohibited: 'No illegal, dangerous, flammable or perishable items, cash, or live animals.',
  );

  factory ParcelConfig.fromJson(Map<String, dynamic> j) {
    final Map<String, dynamic> rates = (j['rates'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> pm = (j['payment_methods'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    return ParcelConfig(
      baseFare: _d(rates['base_fare']),
      perKm: _d(rates['per_km']),
      minFare: _d(rates['min_fare']),
      maxKm: _d(j['max_km']),
      sizes: ((j['sizes'] as List<dynamic>?) ?? const <dynamic>[])
          .map((dynamic e) => ParcelSize.fromJson(e as Map<String, dynamic>))
          .toList(),
      mpesa: pm['mpesa'] == true,
      cash: pm['cash'] == true,
      cashMax: _d(pm['cash_max_amount']),
      prohibited: (j['prohibited'] ?? '').toString(),
    );
  }
}

class ParcelFare {
  final double baseFare;
  final double distanceFare;
  final double timeFare;
  final double sizeSurcharge;
  final double surgeMultiplier;
  final double surgeAmount;
  final double minimumAdjustment;
  final double total;

  const ParcelFare({
    required this.baseFare,
    required this.distanceFare,
    required this.timeFare,
    required this.sizeSurcharge,
    required this.surgeMultiplier,
    required this.surgeAmount,
    required this.minimumAdjustment,
    required this.total,
  });

  factory ParcelFare.fromJson(Map<String, dynamic> j) => ParcelFare(
        baseFare: _d(j['base_fare']),
        distanceFare: _d(j['distance_fare']),
        timeFare: _d(j['time_fare']),
        sizeSurcharge: _d(j['size_surcharge']),
        surgeMultiplier: j['surge_multiplier'] == null ? 1 : _d(j['surge_multiplier']),
        surgeAmount: _d(j['surge_amount']),
        minimumAdjustment: _d(j['minimum_fare_adjustment']),
        total: _d(j['total']),
      );
}

class ParcelQuote {
  final String quoteId;
  final DateTime expiresAt;
  final double distanceKm;
  final int durationMin;
  final String size;
  final ParcelFare fare;

  const ParcelQuote({
    required this.quoteId,
    required this.expiresAt,
    required this.distanceKm,
    required this.durationMin,
    required this.size,
    required this.fare,
  });

  bool get expired => DateTime.now().isAfter(expiresAt);

  factory ParcelQuote.fromJson(Map<String, dynamic> j) => ParcelQuote(
        quoteId: j['quote_id'].toString(),
        expiresAt: DateTime.tryParse('${j['expires_at']}') ?? DateTime.now().add(const Duration(minutes: 10)),
        distanceKm: _d(j['distance_km']),
        durationMin: _i(j['duration_min']),
        size: (j['size'] ?? 'small').toString(),
        fare: ParcelFare.fromJson((j['fare'] as Map<String, dynamic>?) ?? const <String, dynamic>{}),
      );
}

/// One trip end (pickup or drop-off) as picked by the customer.
class ParcelPoint {
  final double lat;
  final double lng;
  final String address;
  const ParcelPoint({required this.lat, required this.lng, required this.address});
}

/// One line of a "Shop for me" shopping list.
class ErrandItem {
  final String name;
  final int qty;
  final String note;
  const ErrandItem({required this.name, this.qty = 1, this.note = ''});

  factory ErrandItem.fromJson(Map<String, dynamic> j) => ErrandItem(
        name: (j['name'] ?? '').toString(),
        qty: j['qty'] == null ? 1 : _i(j['qty']),
        note: (j['note'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{'name': name, 'qty': qty, 'note': note};
}

/// Errand-only details of a parcel row (job_kind = errand).
class ErrandInfo {
  final String? store; // null = the rider picks the shop
  final List<ErrandItem> items;
  final double budget;
  final double deliveryFee;
  final double? itemCost; // what the shopping actually came to
  final double? refund; // unspent budget returned to the wallet
  final String? receiptUrl;
  const ErrandInfo({
    required this.store,
    required this.items,
    required this.budget,
    required this.deliveryFee,
    required this.itemCost,
    required this.refund,
    required this.receiptUrl,
  });

  factory ErrandInfo.fromJson(Map<String, dynamic> j) => ErrandInfo(
        store: _s(j['store']),
        items: ((j['items'] as List<dynamic>?) ?? const <dynamic>[])
            .map((dynamic e) => ErrandItem.fromJson(e as Map<String, dynamic>))
            .toList(),
        budget: _d(j['budget']),
        deliveryFee: _d(j['delivery_fee']),
        itemCost: j['item_cost'] == null ? null : _d(j['item_cost']),
        refund: j['refund'] == null ? null : _d(j['refund']),
        receiptUrl: _s(j['receipt_url']),
      );
}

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
        'and any money left from the budget goes back to your wallet.',
    prohibited: 'No alcohol, tobacco, prescription medicine, weapons or anything illegal.',
  );

  factory ErrandConfig.fromJson(Map<String, dynamic> j) => ErrandConfig(
        serviceFee: _d(j['service_fee']),
        minBudget: _d(j['min_budget']),
        maxBudget: _d(j['max_budget']),
        maxItems: _i(j['max_items']),
        mpesa: (j['payment_methods'] as Map<String, dynamic>?)?['mpesa'] == true,
        howItWorks: (j['how_it_works'] ?? fallback.howItWorks).toString(),
        prohibited: (j['prohibited'] ?? fallback.prohibited).toString(),
      );
}

class ErrandQuote {
  final String quoteId;
  final DateTime expiresAt;
  final double distanceKm;
  final bool riderPicksStore;
  final double deliveryFee;
  final double budget;
  final double total;

  const ErrandQuote({
    required this.quoteId,
    required this.expiresAt,
    required this.distanceKm,
    required this.riderPicksStore,
    required this.deliveryFee,
    required this.budget,
    required this.total,
  });

  bool get expired => DateTime.now().isAfter(expiresAt);

  factory ErrandQuote.fromJson(Map<String, dynamic> j) => ErrandQuote(
        quoteId: j['quote_id'].toString(),
        expiresAt: DateTime.tryParse('${j['expires_at']}') ?? DateTime.now().add(const Duration(minutes: 10)),
        distanceKm: _d(j['distance_km']),
        riderPicksStore: j['rider_picks_store'] == true,
        deliveryFee: _d(j['delivery_fee']),
        budget: _d(j['budget']),
        total: _d(j['total']),
      );
}

class ParcelRiderInfo {
  final String name;
  final String? vehicleType;
  final String? vehicleRegistration;
  final double? rating;
  final double? lat;
  final double? lng;
  const ParcelRiderInfo({required this.name, this.vehicleType, this.vehicleRegistration, this.rating, this.lat, this.lng});
}

class Parcel {
  final String id;
  final String number;
  final String status; // awaiting_payment|searching|offered|accepted|picked_up|delivered|canceled|failed
  final String paymentMethod;
  final String paymentStatus;
  final String? cashCollectAt;
  final String pickupAddress;
  final String dropoffAddress;
  final String receiverName;
  final String receiverPhone;
  final String size;
  final String description;
  final bool fragile;
  final double distanceKm;
  final int durationMin;
  final double total;
  final String? deliveryCode;
  final bool canCancel;
  final String? cancelReason;
  final DateTime? createdAt;
  final ParcelRiderInfo? rider;
  final String? pickupPhotoUrl; // taken by the rider at pickup
  final String? deliveryPhotoUrl; // taken by the rider at hand-over
  final ErrandInfo? errand; // null for ordinary parcels

  const Parcel({
    required this.id,
    required this.number,
    required this.status,
    required this.paymentMethod,
    required this.paymentStatus,
    required this.cashCollectAt,
    required this.pickupAddress,
    required this.dropoffAddress,
    required this.receiverName,
    required this.receiverPhone,
    required this.size,
    required this.description,
    required this.fragile,
    required this.distanceKm,
    required this.durationMin,
    required this.total,
    required this.deliveryCode,
    required this.canCancel,
    required this.cancelReason,
    required this.createdAt,
    required this.rider,
    this.pickupPhotoUrl,
    this.deliveryPhotoUrl,
    this.errand,
  });

  bool get isErrand => errand != null;

  bool get isActive =>
      const <String>['awaiting_payment', 'searching', 'offered', 'accepted', 'picked_up'].contains(status);
  bool get isTerminal => !isActive;
  bool get awaitingMpesa => status == 'awaiting_payment' && paymentMethod == 'mpesa';

  /// Customer-friendly one-liner.
  String get statusLabel {
    switch (status) {
      case 'awaiting_payment':
        return paymentMethod == 'mpesa' ? 'Waiting for M-Pesa payment' : 'Confirming payment';
      case 'searching':
      case 'offered':
        return 'Finding a rider';
      case 'accepted':
        return isErrand ? 'Rider is shopping for you' : 'Rider on the way to pickup';
      case 'picked_up':
        return isErrand ? 'Your shopping is on the way' : 'On the way to the receiver';
      case 'delivered':
        return 'Delivered';
      case 'canceled':
        return 'Canceled';
      case 'failed':
        return 'Delivery unsuccessful';
      default:
        return status;
    }
  }

  factory Parcel.fromJson(Map<String, dynamic> j) {
    final Map<String, dynamic> pickup = (j['pickup'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> drop = (j['dropoff'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> parcel = (j['parcel'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> fare = (j['fare'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic>? r = j['rider'] as Map<String, dynamic>?;
    final Map<String, dynamic>? rl = j['rider_location'] as Map<String, dynamic>?;
    return Parcel(
      id: j['parcel_id'].toString(),
      number: (j['parcel_number'] ?? '').toString(),
      status: (j['status'] ?? '').toString(),
      paymentMethod: (j['payment_method'] ?? '').toString(),
      paymentStatus: (j['payment_status'] ?? '').toString(),
      cashCollectAt: _s(j['cash_collect_at']),
      pickupAddress: (pickup['address'] ?? '').toString(),
      dropoffAddress: (drop['address'] ?? '').toString(),
      receiverName: (drop['receiver_name'] ?? '').toString(),
      receiverPhone: (drop['receiver_phone'] ?? '').toString(),
      size: (parcel['size'] ?? 'small').toString(),
      description: (parcel['description'] ?? '').toString(),
      fragile: parcel['fragile'] == true,
      distanceKm: _d(j['distance_km']),
      durationMin: _i(j['duration_min']),
      total: _d(fare['total']),
      deliveryCode: _s(j['delivery_code']),
      canCancel: j['can_cancel'] == true,
      cancelReason: _s(j['cancel_reason']),
      pickupPhotoUrl: _s((j['proof'] as Map<String, dynamic>?)?['pickup_photo_url']),
      deliveryPhotoUrl: _s((j['proof'] as Map<String, dynamic>?)?['delivery_photo_url']),
      errand: j['job_kind'] == 'errand' && j['errand'] is Map<String, dynamic>
          ? ErrandInfo.fromJson(j['errand'] as Map<String, dynamic>)
          : null,
      createdAt: DateTime.tryParse('${(j['timeline'] as Map<String, dynamic>?)?['created_at']}')?.toLocal(),
      rider: r == null
          ? null
          : ParcelRiderInfo(
              name: (r['name'] ?? 'Your rider').toString(),
              vehicleType: _s(r['vehicle_type']),
              vehicleRegistration: _s(r['vehicle_registration']),
              rating: r['rating'] == null ? null : _d(r['rating']),
              lat: rl == null ? null : _d(rl['lat']),
              lng: rl == null ? null : _d(rl['lng']),
            ),
    );
  }
}

class ParcelService {
  static const String _baseUrl = 'https://aquagas-backend.onrender.com/api/v1/parcels';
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

  // ── "Shop for me" errands. Reading, canceling and retrying use the parcel calls. ──
  static const String _errandUrl = 'https://aquagas-backend.onrender.com/api/v1/errands';

  Map<String, dynamic> _errandBody({
    required ParcelPoint dropoff,
    required ParcelPoint? store,
    required List<ErrandItem> items,
    required double budget,
    required String size,
  }) =>
      <String, dynamic>{
        'dropoff': <String, dynamic>{'lat': dropoff.lat, 'lng': dropoff.lng, 'address': dropoff.address},
        if (store != null)
          'store': <String, dynamic>{'lat': store.lat, 'lng': store.lng, 'address': store.address, 'name': store.address},
        'items': items.map((ErrandItem i) => i.toJson()).toList(),
        'budget': budget,
        'size': size,
      };

  Future<ErrandConfig> getErrandConfig() async {
    try {
      final http.Response r = await http
          .get(Uri.parse('$_errandUrl/config'), headers: await _headers())
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return ErrandConfig.fallback;
      return ErrandConfig.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    } catch (_) {
      return ErrandConfig.fallback;
    }
  }

  Future<ErrandQuote> quoteErrand({
    required ParcelPoint dropoff,
    required ParcelPoint? store,
    required List<ErrandItem> items,
    required double budget,
    required String size,
  }) {
    return _guard(() async {
      final http.Response r = await http
          .post(Uri.parse('$_errandUrl/quote'),
              headers: await _headers(),
              body: jsonEncode(_errandBody(dropoff: dropoff, store: store, items: items, budget: budget, size: size)))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw _error(r);
      return ErrandQuote.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  /// [paymentMethod]: wallet | mpesa (errands are always paid up front).
  Future<Parcel> createErrand({
    required ErrandQuote quote,
    required ParcelPoint dropoff,
    required ParcelPoint? store,
    required List<ErrandItem> items,
    required String size,
    required String name,
    required String phone,
    required String note,
    required String paymentMethod,
    String? mpesaPhone,
  }) {
    return _guard(() async {
      final Map<String, dynamic> body =
          _errandBody(dropoff: dropoff, store: store, items: items, budget: quote.budget, size: size);
      body['quote_id'] = quote.quoteId;
      body['customer'] = <String, dynamic>{'name': name, 'phone': phone};
      if (note.isNotEmpty) (body['dropoff'] as Map<String, dynamic>)['instructions'] = note;
      body['payment_method'] = paymentMethod;
      if (mpesaPhone != null) body['mpesa_phone'] = mpesaPhone;
      final http.Response r = await http
          .post(Uri.parse(_errandUrl), headers: await _headers(), body: jsonEncode(body))
          .timeout(const Duration(seconds: 45));
      if (r.statusCode != 200 && r.statusCode != 201) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  Future<ParcelConfig> getConfig() async {
    try {
      final http.Response r = await http
          .get(Uri.parse('$_baseUrl/config'), headers: await _headers())
          .timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return ParcelConfig.fallback;
      final Map<String, dynamic> b = jsonDecode(r.body) as Map<String, dynamic>;
      final ParcelConfig c = ParcelConfig.fromJson((b['data'] as Map<String, dynamic>?) ?? b);
      return c.sizes.isEmpty ? ParcelConfig.fallback : c;
    } catch (_) {
      return ParcelConfig.fallback;
    }
  }

  Future<ParcelQuote> quote({required ParcelPoint pickup, required ParcelPoint dropoff, required String size}) {
    return _guard(() async {
      final http.Response r = await http
          .post(
            Uri.parse('$_baseUrl/quote'),
            headers: await _headers(),
            body: jsonEncode(<String, dynamic>{
              'pickup': <String, dynamic>{'lat': pickup.lat, 'lng': pickup.lng, 'address': pickup.address},
              'dropoff': <String, dynamic>{'lat': dropoff.lat, 'lng': dropoff.lng, 'address': dropoff.address},
              'size': size,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw _error(r);
      return ParcelQuote.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  /// [paymentMethod]: wallet | mpesa | cash. For cash, [cashCollectAt] is pickup | dropoff.
  Future<Parcel> create({
    required ParcelQuote quote,
    required ParcelPoint pickup,
    required ParcelPoint dropoff,
    required String senderName,
    required String senderPhone,
    required String receiverName,
    required String receiverPhone,
    required String description,
    required bool fragile,
    required String paymentMethod,
    String? mpesaPhone,
    String? cashCollectAt,
    String? pickupNote,
    String? dropoffNote,
  }) {
    return _guard(() async {
      final http.Response r = await http
          .post(
            Uri.parse(_baseUrl),
            headers: await _headers(),
            body: jsonEncode(<String, dynamic>{
              'quote_id': quote.quoteId,
              'pickup': <String, dynamic>{
                'lat': pickup.lat,
                'lng': pickup.lng,
                'address': pickup.address,
                'contact_name': senderName,
                'contact_phone': senderPhone,
                if (pickupNote != null && pickupNote.isNotEmpty) 'instructions': pickupNote,
              },
              'dropoff': <String, dynamic>{
                'lat': dropoff.lat,
                'lng': dropoff.lng,
                'address': dropoff.address,
                'receiver_name': receiverName,
                'receiver_phone': receiverPhone,
                if (dropoffNote != null && dropoffNote.isNotEmpty) 'instructions': dropoffNote,
              },
              'parcel': <String, dynamic>{'size': quote.size, 'description': description, 'fragile': fragile},
              'payment_method': paymentMethod,
              if (mpesaPhone != null) 'mpesa_phone': mpesaPhone,
              if (cashCollectAt != null) 'cash_collect_at': cashCollectAt,
            }),
          )
          .timeout(const Duration(seconds: 45));
      if (r.statusCode != 200 && r.statusCode != 201) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  Future<Parcel> get(String id) {
    return _guard(() async {
      final http.Response r = await http
          .get(Uri.parse('$_baseUrl/$id'), headers: await _headers())
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  Future<List<Parcel>> list({bool activeOnly = false}) {
    return _guard(() async {
      final http.Response r = await http
          .get(Uri.parse('$_baseUrl?limit=50${activeOnly ? '&active=true' : ''}'), headers: await _headers())
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw _error(r);
      final List<dynamic> data = (jsonDecode(r.body) as Map<String, dynamic>)['data'] as List<dynamic>;
      return data.map((dynamic e) => Parcel.fromJson(e as Map<String, dynamic>)).toList();
    });
  }

  Future<Parcel> cancel(String id, {String? reason}) {
    return _guard(() async {
      final http.Response r = await http
          .post(Uri.parse('$_baseUrl/$id/cancel'), headers: await _headers(), body: jsonEncode(<String, dynamic>{'reason': reason ?? 'Canceled by sender'}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }

  Future<Parcel> retryMpesa(String id, {String? phone}) {
    return _guard(() async {
      final http.Response r = await http
          .post(Uri.parse('$_baseUrl/$id/retry-payment'),
              headers: await _headers(), body: jsonEncode(<String, dynamic>{if (phone != null) 'mpesa_phone': phone}))
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) throw _error(r);
      return Parcel.fromJson((jsonDecode(r.body) as Map<String, dynamic>)['data'] as Map<String, dynamic>);
    });
  }
}
