// lib/screens/parcel/errand_booking_screen.dart
//
// "Shop for me": list what you need, set a budget, a rider buys it and brings it over.
//   1. shopping list  2. delivery place  3. shop (from a map, or the rider picks)
//   4. budget  5. live price (delivery fee + budget held)  6. pay by M-Pesa / wallet
// Unspent budget returns to the wallet after delivery.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import 'package:aquagas/app.dart' show Routes;
import 'package:aquagas/screens/change_location_screen.dart';
import 'package:aquagas/screens/parcel/parcel_list_screen.dart';
import 'package:aquagas/screens/parcel/parcel_tracking_screen.dart';
import 'package:aquagas/services/account_service.dart';
import 'package:aquagas/services/auth_service.dart';
import 'package:aquagas/services/errand_service.dart';
import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';
import 'package:aquagas/widgets/errand_shop_picker.dart';

class _Line {
  String name;
  int qty;
  _Line(this.name, [this.qty = 1]);
}

class ErrandBookingScreen extends StatefulWidget {
  const ErrandBookingScreen({super.key});

  @override
  State<ErrandBookingScreen> createState() => _ErrandBookingScreenState();
}

class _ErrandBookingScreenState extends State<ErrandBookingScreen> {
  final ErrandService _service = ErrandService();
  final AuthService _auth = AuthService();

  final TextEditingController _itemCtrl = TextEditingController();
  final TextEditingController _budgetCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _mpesaCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();

  ErrandConfig _config = ErrandConfig.fallback;
  final List<_Line> _items = <_Line>[];
  bool _riderPicksStore = true;
  ParcelPoint? _store;
  String? _storeName;
  String? _shopId; // chosen from the nearby shops
  List<ErrandShop> _shops = const <ErrandShop>[];
  bool _loadingShops = false;
  String? _shopsError;
  Timer? _shopsDebounce;
  int _shopsSeq = 0;
  ParcelPoint? _dropoff;
  String _size = 'small';
  String _payment = 'mpesa'; // wallet | mpesa
  double? _walletBalance;

  ErrandQuote? _quote;
  bool _quoting = false;
  String? _quoteError;
  Timer? _debounce;
  int _seq = 0;

  bool _loggedIn = true;
  bool _submitting = false;
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  static const List<String> _suggestions = <String>['Bread', 'Milk', 'Eggs', 'Sugar', 'Cooking oil', 'Maize flour', 'Tissue'];
  static const List<int> _budgetChips = <int>[500, 1000, 2000, 3000];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _shopsDebounce?.cancel();
    for (final TextEditingController c in <TextEditingController>[
      _itemCtrl, _budgetCtrl, _nameCtrl, _phoneCtrl, _mpesaCtrl, _noteCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  // ── start-up ──────────────────────────────────────────────────────────────
  Future<void> _prefill() async {
    String pick(List<Map<String, dynamic>> maps, List<String> keys) {
      for (final Map<String, dynamic> m in maps) {
        for (final String k in keys) {
          final String v = (m[k] ?? '').toString().trim();
          if (v.isNotEmpty && v != 'null') return v;
        }
      }
      return '';
    }

    List<Map<String, dynamic>> flatten(Map<String, dynamic>? raw) {
      final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
      if (raw == null) return out;
      for (final String k in <String>['profile', 'account', 'user']) {
        final Object? v = raw[k];
        if (v is Map<String, dynamic>) out.add(v);
      }
      out.add(raw);
      return out;
    }

    Future<bool> apply(Map<String, dynamic>? raw) async {
      final List<Map<String, dynamic>> maps = flatten(raw);
      String name = pick(maps, <String>['full_name', 'name']);
      if (name.isEmpty) {
        name = '${pick(maps, <String>['first_name'])} ${pick(maps, <String>['last_name'])}'.trim();
      }
      final String phone = pick(maps, <String>['phone_number', 'phone', 'mobile']);
      if (!mounted) return true;
      setState(() {
        if (_nameCtrl.text.isEmpty && name.isNotEmpty) _nameCtrl.text = name;
        if (_phoneCtrl.text.isEmpty && phone.isNotEmpty) _phoneCtrl.text = phone;
        if (_mpesaCtrl.text.isEmpty && phone.isNotEmpty) _mpesaCtrl.text = phone;
      });
      return name.isNotEmpty && phone.isNotEmpty;
    }

    try {
      if (await apply(await _auth.getCurrentUser())) return;
    } catch (_) {}
    try {
      await apply(await _auth.getProfile());
    } catch (_) {}
  }

  Future<void> _bootstrap() async {
    final bool ok = await _auth.isAuthenticated();
    if (!mounted) return;
    if (!ok) {
      setState(() => _loggedIn = false);
      return;
    }
    await _prefill();
    final ErrandConfig cfg = await _service.getConfig();
    if (!mounted) return;
    setState(() {
      _config = cfg;
      if (!cfg.mpesa && _payment == 'mpesa') _payment = 'wallet';
    });
    _loadWallet();
  }

  Future<void> _loadWallet() async {
    try {
      final AccountSummary s = await AccountService().getAccountSummary();
      if (mounted) setState(() => _walletBalance = s.walletBalance);
    } catch (_) {/* the wallet row just shows no balance */}
  }

  // ── list / places ─────────────────────────────────────────────────────────
  void _addItem([String? preset]) {
    final String name = (preset ?? _itemCtrl.text).trim();
    if (name.isEmpty) return;
    if (_items.length >= _config.maxItems) {
      _toast('You can add up to ${_config.maxItems} items', error: true);
      return;
    }
    setState(() {
      final int i = _items.indexWhere((_Line l) => l.name.toLowerCase() == name.toLowerCase());
      if (i >= 0) {
        if (_items[i].qty < 99) _items[i].qty++;
      } else {
        _items.add(_Line(name.length > 80 ? name.substring(0, 80) : name));
      }
      if (preset == null) _itemCtrl.clear();
    });
    _loadShops();
  }

  Future<ParcelPoint?> _pickPlace() async {
    final dynamic result = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute<dynamic>(builder: (_) => const ChangeLocationScreen(saveAsDeliveryLocation: false)),
    );
    if (result is! Map || result['location'] is! LatLng) return null;
    final LatLng p = result['location'] as LatLng;
    String addr = (result['address'] ?? '').toString().trim();
    if (addr.isEmpty) addr = (result['detailedAddress'] ?? '').toString().trim();
    if (addr.isEmpty) addr = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
    return ParcelPoint(lat: p.latitude, lng: p.longitude, address: addr);
  }

  Future<void> _pickStore() async {
    final ParcelPoint? p = await _pickPlace();
    if (p == null) return;
    setState(() {
      _store = p;
      _storeName = p.address.split(',').first.trim();
      _shopId = null;
      _riderPicksStore = false;
    });
    _requestQuote();
  }

  Future<void> _pickDropoff() async {
    final ParcelPoint? p = await _pickPlace();
    if (p == null) return;
    setState(() {
      _dropoff = p;
      _shops = const <ErrandShop>[];
      // A shop picked from the old neighbourhood no longer applies.
      if (_shopId != null) {
        _shopId = null;
        _store = null;
        _storeName = null;
      }
    });
    _loadShops();
    _requestQuote();
  }

  // ── shops near the delivery place ─────────────────────────────────────────
  void _loadShops() {
    _shopsDebounce?.cancel();
    final int seq = ++_shopsSeq; // drop answers to older requests
    if (_riderPicksStore || _dropoff == null || _items.isEmpty) {
      setState(() {
        _shops = const <ErrandShop>[];
        _shopsError = null;
        _loadingShops = false;
      });
      return;
    }
    setState(() {
      _loadingShops = true;
      _shopsError = null;
    });
    _shopsDebounce = Timer(const Duration(milliseconds: 700), () async {
      try {
        final List<ErrandShop> found =
            await _service.nearbyShops(dropoff: _dropoff!, items: _items.map(_toItem).toList());
        if (!mounted || seq != _shopsSeq) return;
        setState(() {
          _shops = found;
          _loadingShops = false;
        });
      } on ParcelException catch (e) {
        if (!mounted || seq != _shopsSeq) return;
        setState(() {
          _shops = const <ErrandShop>[];
          _shopsError = e.message;
          _loadingShops = false;
        });
      }
    });
  }

  void _chooseShop(ErrandShop s) {
    setState(() {
      _shopId = s.id;
      _storeName = s.name;
      _store = ParcelPoint(lat: s.lat, lng: s.lng, address: s.address.isEmpty ? s.name : '${s.name}, ${s.address}');
      final double? b = s.suggestedBudget;
      if (b != null) _budgetCtrl.text = b.clamp(_config.minBudget, _config.maxBudget).round().toString();
    });
    _requestQuote(immediate: true);
  }

  // ── live price ────────────────────────────────────────────────────────────
  double? get _budget {
    final double? v = double.tryParse(_budgetCtrl.text.trim());
    if (v == null || v < _config.minBudget || v > _config.maxBudget) return null;
    return v;
  }

  void _requestQuote({bool immediate = false}) {
    _debounce?.cancel();
    final bool ready = _dropoff != null && _budget != null && (_riderPicksStore || _store != null);
    if (!ready) {
      setState(() {
        _quote = null;
        _quoteError = null;
        _quoting = false;
      });
      return;
    }
    setState(() {
      _quote = null; // never show a stale price
      _quoteError = null;
      _quoting = true;
    });
    _debounce = Timer(immediate ? Duration.zero : const Duration(milliseconds: 500), _fetchQuote);
  }

  Future<void> _fetchQuote() async {
    final ParcelPoint? drop = _dropoff;
    final double? budget = _budget;
    if (drop == null || budget == null) return;
    final int seq = ++_seq;
    try {
      final ErrandQuote q = await _service.quote(
        store: _riderPicksStore ? null : _store,
        dropoff: drop,
        // The price does not depend on the list; the server only needs a valid one.
        items: _items.isEmpty ? const <ErrandItem>[ErrandItem(name: 'Items')] : _items.map(_toItem).toList(),
        budget: budget,
        size: _size,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _quote = q;
        _quoting = false;
      });
    } on ParcelException catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _quoteError = e.message;
        _quoting = false;
      });
    }
  }

  ErrandItem _toItem(_Line l) => ErrandItem(name: l.name, qty: l.qty);

  // ── booking ───────────────────────────────────────────────────────────────
  double get _total => _quote?.total ?? 0;
  bool get _walletShort => _walletBalance != null && _walletBalance! + 0.001 < _total;
  bool get _canBook => !_submitting && _quote != null && !_quote!.expired && !_quoting && !(_payment == 'wallet' && _walletShort);

  String? _validatePhone(String? v) {
    final String d = (v ?? '').replaceAll(RegExp(r'\D'), '');
    final bool ok = (d.startsWith('254') && d.length == 12) || (d.startsWith('0') && d.length == 10) || d.length == 9;
    return ok ? null : 'Enter a valid Kenyan phone number';
  }

  Future<void> _book() async {
    FocusScope.of(context).unfocus();
    if (_items.isEmpty) {
      _toast('Add at least one item to buy', error: true);
      return;
    }
    if (_budget == null) {
      _toast('Set a budget between KES ${_config.minBudget.toStringAsFixed(0)} and ${_config.maxBudget.toStringAsFixed(0)}', error: true);
      return;
    }
    if (_dropoff == null) {
      _toast('Choose where to deliver', error: true);
      return;
    }
    if (!_riderPicksStore && _store == null) {
      _toast('Choose a shop, or let the rider pick one', error: true);
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final ErrandQuote? q = _quote;
    if (q == null || q.expired) {
      _toast('Updating your price...');
      _requestQuote(immediate: true);
      return;
    }
    setState(() => _submitting = true);
    try {
      final Parcel errand = await _service.create(
        quote: q,
        store: _riderPicksStore ? null : _store,
        storeName: _riderPicksStore ? null : _storeName,
        dropoff: _dropoff!,
        items: _items.map(_toItem).toList(),
        size: _size,
        customerName: _nameCtrl.text.trim(),
        customerPhone: _phoneCtrl.text.trim(),
        paymentMethod: _payment,
        mpesaPhone: _payment == 'mpesa' ? _mpesaCtrl.text.trim() : null,
        dropoffNote: _noteCtrl.text.trim(),
      );
      if (!mounted) return;
      Navigator.pushReplacement<void, void>(
        context,
        MaterialPageRoute<void>(builder: (_) => ParcelTrackingScreen(parcelId: errand.id, initial: errand)),
      );
    } on ParcelException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      if (e.quoteStale) _requestQuote(immediate: true);
      if (e.statusCode == 402) _loadWallet();
      _toast(e.message, error: true);
    }
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.danger : AppColors.slate800,
        behavior: SnackBarBehavior.floating,
      ));
  }

  String _kes(double v) => 'KES ${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}';

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Shop for me'),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.slate900,
        elevation: 0,
        actions: <Widget>[
          TextButton.icon(
            onPressed: () =>
                Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => const ParcelHistoryScreen())),
            icon: const Icon(Icons.history_rounded, size: 18),
            label: const Text('My orders'),
          ),
        ],
      ),
      body: _loggedIn ? _buildForm() : _buildSignInPrompt(),
      bottomNavigationBar: _loggedIn ? _buildBookBar() : null,
    );
  }

  Widget _buildSignInPrompt() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          const Icon(Icons.shopping_bag_rounded, size: 64, color: AppColors.brand),
          const SizedBox(height: AppSpacing.md),
          const Text('Sign in to use Shop for me',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.slate900)),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
            onPressed: () => Navigator.pushNamed(context, Routes.signIn).then((_) => _bootstrap().then((_) {
                  if (mounted) setState(() => _loggedIn = true);
                })),
            child: const Text('Sign in'),
          ),
        ]),
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? padding, Color? color}) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: padding ?? const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: color ?? Colors.white,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: color ?? AppColors.slate200),
        ),
        child: child,
      );

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.xs, top: AppSpacing.xs),
        child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.slate700, letterSpacing: 0.3)),
      );

  Widget _buildForm() {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: <Widget>[
          _card(
            color: AppColors.green50,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              const Icon(Icons.shopping_bag_rounded, color: AppColors.brandDark),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(_config.howItWorks, style: const TextStyle(fontSize: 12.5, color: AppColors.slate700, height: 1.35)),
              ),
            ]),
          ),
          _title('WHAT SHOULD WE BUY?'),
          _buildList(),
          _title('DELIVER TO'),
          _card(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.xs),
            child: Column(children: <Widget>[
              InkWell(
                onTap: _pickDropoff,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Row(children: <Widget>[
                    const Icon(Icons.location_on_rounded, color: AppColors.danger),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        _dropoff?.address ?? 'Where should we bring it?',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: _dropoff == null ? FontWeight.w500 : FontWeight.w700,
                          color: _dropoff == null ? AppColors.slate400 : AppColors.slate900,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: AppColors.slate400),
                  ]),
                ),
              ),
              const Divider(height: 1),
              TextFormField(
                controller: _noteCtrl,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'Delivery note (optional)',
                  hintText: 'Gate, floor, landmark',
                  counterText: '',
                  border: InputBorder.none,
                ),
              ),
            ]),
          ),
          _title('WHERE FROM?'),
          _buildShop(),
          _title('YOUR BUDGET FOR THE ITEMS'),
          _buildBudget(),
          _title('BAG SIZE'),
          _buildSize(),
          _title('YOUR CONTACT'),
          _card(
            child: Column(children: <Widget>[
              TextFormField(
                controller: _nameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Your name'),
                validator: (String? v) => (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
              ),
              const SizedBox(height: AppSpacing.xs),
              TextFormField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                decoration: const InputDecoration(labelText: 'Your phone', hintText: '0712 345 678'),
                validator: _validatePhone,
              ),
            ]),
          ),
          _buildPriceCard(),
          _title('PAYMENT (UP FRONT)'),
          _buildPayment(),
          const SizedBox(height: AppSpacing.xs),
          Text(_config.prohibited, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500)),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _buildList() {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        for (int i = 0; i < _items.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: <Widget>[
              Expanded(
                child: Text(_items[i].name, style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.slate900)),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: _items[i].qty > 1
                    ? () {
                        setState(() => _items[i].qty--);
                        _loadShops();
                      }
                    : null,
                icon: const Icon(Icons.remove_circle_outline_rounded),
              ),
              Text('${_items[i].qty}', style: const TextStyle(fontWeight: FontWeight.w800)),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: _items[i].qty < 99
                    ? () {
                        setState(() => _items[i].qty++);
                        _loadShops();
                      }
                    : null,
                icon: const Icon(Icons.add_circle_outline_rounded),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() => _items.removeAt(i));
                  _loadShops();
                },
                icon: const Icon(Icons.close_rounded, color: AppColors.danger),
              ),
            ]),
          ),
        Row(children: <Widget>[
          Expanded(
            child: TextField(
              controller: _itemCtrl,
              maxLength: 80,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _addItem(),
              decoration: const InputDecoration(
                labelText: 'Add an item',
                hintText: 'e.g. 2 x Brookside milk 500ml',
                counterText: '',
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
            onPressed: _addItem,
            child: const Text('Add'),
          ),
        ]),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: 6,
          runSpacing: 0,
          children: <Widget>[
            for (final String s in _suggestions)
              ActionChip(label: Text(s, style: const TextStyle(fontSize: 12)), onPressed: () => _addItem(s)),
          ],
        ),
      ]),
    );
  }

  Widget _buildShop() {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        SegmentedButton<bool>(
          segments: const <ButtonSegment<bool>>[
            ButtonSegment<bool>(value: true, label: Text('Rider picks a shop')),
            ButtonSegment<bool>(value: false, label: Text('I choose the shop')),
          ],
          selected: <bool>{_riderPicksStore},
          onSelectionChanged: (Set<bool> s) {
            setState(() => _riderPicksStore = s.first);
            _loadShops();
            _requestQuote();
          },
        ),
        const SizedBox(height: AppSpacing.xs),
        if (_riderPicksStore)
          const Text('The rider buys from the nearest shop that has your items and tells you which one.',
              style: TextStyle(fontSize: 12.5, color: AppColors.slate500))
        else ...<Widget>[
          if (_dropoff == null || _items.isEmpty)
            const Text('Add your items and a delivery place to see shops near you.',
                style: TextStyle(fontSize: 12.5, color: AppColors.slate500))
          else
            ErrandShopPicker(
              key: ValueKey<String>('${_dropoff!.lat},${_dropoff!.lng}'),
              dropoff: _dropoff!,
              shops: _shops,
              loading: _loadingShops,
              error: _shopsError,
              selectedId: _shopId,
              onRetry: _loadShops,
              onChoose: _chooseShop,
            ),
          InkWell(
            onTap: _pickStore,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Row(children: <Widget>[
                const Icon(Icons.storefront_rounded, color: AppColors.brandDark),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    _store?.address ?? 'Or search for another shop',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: _store == null ? FontWeight.w500 : FontWeight.w700,
                      color: _store == null ? AppColors.slate400 : AppColors.slate900,
                    ),
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: AppColors.slate400),
              ]),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _buildBudget() {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        TextFormField(
          controller: _budgetCtrl,
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          decoration: const InputDecoration(labelText: 'Most you will spend on items (KES)', prefixText: 'KES '),
          onChanged: (_) => _requestQuote(),
          validator: (String? v) {
            final double? n = double.tryParse((v ?? '').trim());
            if (n == null || n < _config.minBudget) return 'Enter at least KES ${_config.minBudget.toStringAsFixed(0)}';
            if (n > _config.maxBudget) return 'The most is KES ${_config.maxBudget.toStringAsFixed(0)}';
            return null;
          },
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: 6,
          children: <Widget>[
            for (final int b in _budgetChips)
              ActionChip(
                label: Text('$b', style: const TextStyle(fontSize: 12)),
                onPressed: () {
                  _budgetCtrl.text = '$b';
                  _requestQuote();
                },
              ),
          ],
        ),
        const SizedBox(height: 4),
        const Text('The rider never spends more than this. Whatever is left goes back to your wallet.',
            style: TextStyle(fontSize: 12, color: AppColors.slate500)),
      ]),
    );
  }

  Widget _buildSize() {
    return SegmentedButton<String>(
      segments: const <ButtonSegment<String>>[
        ButtonSegment<String>(value: 'small', label: Text('Small bag'), icon: Icon(Icons.shopping_bag_outlined)),
        ButtonSegment<String>(value: 'medium', label: Text('Big bag'), icon: Icon(Icons.shopping_basket_outlined)),
      ],
      selected: <String>{_size},
      onSelectionChanged: (Set<String> s) {
        setState(() => _size = s.first);
        _requestQuote(immediate: true);
      },
    );
  }

  Widget _line(String label, double v, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: <Widget>[
          Expanded(
            child: Text(label,
                style: TextStyle(fontSize: bold ? 14 : 12.5, color: bold ? AppColors.slate900 : AppColors.slate500, fontWeight: bold ? FontWeight.w800 : FontWeight.w400)),
          ),
          Text(_kes(v),
              style: TextStyle(fontSize: bold ? 16 : 12.5, color: bold ? AppColors.slate900 : AppColors.slate600, fontWeight: bold ? FontWeight.w900 : FontWeight.w600)),
        ]),
      );

  Widget _buildPriceCard() {
    Widget body;
    if (_dropoff == null || _budget == null || (!_riderPicksStore && _store == null)) {
      body = const Text('Add a budget and a delivery place to see your price.', style: TextStyle(color: AppColors.slate500));
    } else if (_quoting) {
      body = const Row(children: <Widget>[
        SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.4, color: AppColors.brand)),
        SizedBox(width: AppSpacing.sm),
        Text('Calculating your price...', style: TextStyle(color: AppColors.slate600)),
      ]);
    } else if (_quoteError != null) {
      body = Row(children: <Widget>[
        const Icon(Icons.error_outline_rounded, color: AppColors.danger),
        const SizedBox(width: AppSpacing.sm),
        Expanded(child: Text(_quoteError!, style: const TextStyle(color: AppColors.danger))),
        TextButton(onPressed: () => _requestQuote(immediate: true), child: const Text('Retry')),
      ]);
    } else if (_quote != null) {
      final ErrandQuote q = _quote!;
      body = Column(children: <Widget>[
        _line('Delivery fee${q.riderPicksStore ? '' : ' (${q.distanceKm.toStringAsFixed(1)} km)'}', q.deliveryFee),
        _line('Shopping budget (unused part is refunded)', q.budget),
        const Divider(),
        _line('You pay now', q.total, bold: true),
      ]);
    } else {
      body = const SizedBox.shrink();
    }
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        const Text('PRICE', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.slate500, letterSpacing: 0.3)),
        const SizedBox(height: AppSpacing.xs),
        body,
      ]),
    );
  }

  Widget _buildPayment() {
    Widget tile(String id, IconData icon, String title, String sub, {bool warn = false, Widget? extra}) {
      final bool selected = _payment == id;
      return Column(children: <Widget>[
        ListTile(
          onTap: () => setState(() => _payment = id),
          leading: Icon(icon, color: selected ? AppColors.brandDark : AppColors.slate500),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          subtitle: Text(sub, style: TextStyle(fontSize: 12, color: warn ? AppColors.danger : AppColors.slate500)),
          trailing: Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: selected ? AppColors.brand : AppColors.slate300),
        ),
        if (extra != null) extra,
      ]);
    }

    return _card(
      padding: EdgeInsets.zero,
      child: Column(children: <Widget>[
        if (_config.mpesa)
          tile(
            'mpesa',
            Icons.phone_android_rounded,
            'M-Pesa',
            'We send a prompt to your phone',
            extra: _payment == 'mpesa'
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
                    child: TextFormField(
                      controller: _mpesaCtrl,
                      keyboardType: TextInputType.phone,
                      inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                      decoration: const InputDecoration(labelText: 'M-Pesa number', isDense: true),
                      validator: (String? v) => _payment == 'mpesa' ? _validatePhone(v) : null,
                    ),
                  )
                : null,
          ),
        tile(
          'wallet',
          Icons.account_balance_wallet_rounded,
          'AquaGas wallet',
          _walletBalance == null
              ? 'Pay from your balance'
              : _walletShort
                  ? 'Balance ${_kes(_walletBalance!)} - not enough, top up first'
                  : 'Balance ${_kes(_walletBalance!)}',
          warn: _walletShort,
        ),
      ]),
    );
  }

  Widget _buildBookBar() {
    String label;
    if (_submitting) {
      label = 'Requesting...';
    } else if (_quote == null) {
      label = 'Add items, budget & delivery place';
    } else {
      label = _payment == 'mpesa' ? 'Pay ${_kes(_total)} & request rider' : 'Request rider · ${_kes(_total)}';
    }
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.sm),
        decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: AppColors.slate200))),
        child: SizedBox(
          height: 52,
          width: double.infinity,
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brand,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
            ),
            onPressed: _canBook ? _book : (_quote == null || _quoting ? null : _book),
            child: _submitting
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                : Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
        ),
      ),
    );
  }
}
