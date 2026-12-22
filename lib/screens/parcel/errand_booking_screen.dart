// lib/screens/parcel/errand_booking_screen.dart
//
// "Shop for me": the customer lists items and a budget, a rider buys and delivers them.
// The delivery fee and the budget are paid up front; unspent budget returns to the wallet.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import 'package:aquagas/app.dart' show Routes;
import 'package:aquagas/screens/change_location_screen.dart';
import 'package:aquagas/screens/parcel/parcel_list_screen.dart';
import 'package:aquagas/screens/parcel/parcel_tracking_screen.dart';
import 'package:aquagas/services/auth_service.dart';
import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';

class ErrandBookingScreen extends StatefulWidget {
  const ErrandBookingScreen({super.key});

  @override
  State<ErrandBookingScreen> createState() => _ErrandBookingScreenState();
}

class _ItemRow {
  final TextEditingController name = TextEditingController();
  int qty = 1;
}

class _ErrandBookingScreenState extends State<ErrandBookingScreen> {
  final ParcelService _service = ParcelService();
  final AuthService _auth = AuthService();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  final TextEditingController _budgetCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();
  final TextEditingController _mpesaCtrl = TextEditingController();
  final List<_ItemRow> _rows = <_ItemRow>[_ItemRow()];

  ErrandConfig _config = ErrandConfig.fallback;
  ParcelPoint? _store; // null = rider picks
  ParcelPoint? _dropoff;
  String _size = 'small';
  String _payment = 'mpesa';
  ErrandQuote? _quote;
  bool _busy = false;
  bool? _loggedIn;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _budgetCtrl, _nameCtrl, _phoneCtrl, _noteCtrl, _mpesaCtrl,
      for (final _ItemRow r in _rows) r.name,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final bool ok = await _auth.isAuthenticated();
    if (!mounted) return;
    setState(() => _loggedIn = ok);
    if (!ok) return;
    try {
      final Map<String, dynamic>? raw = await _auth.getCurrentUser();
      final List<Map<dynamic, dynamic>> maps = <Map<dynamic, dynamic>>[
        for (final String k in <String>['profile', 'account', 'user'])
          if (raw?[k] is Map) raw![k] as Map<dynamic, dynamic>,
        if (raw != null) raw,
      ];
      String pick(List<String> keys) {
        for (final Map<dynamic, dynamic> m in maps) {
          for (final String k in keys) {
            final String v = (m[k] ?? '').toString().trim();
            if (v.isNotEmpty && v != 'null') return v;
          }
        }
        return '';
      }

      if (!mounted) return;
      final String phone = pick(<String>['phone_number', 'phone', 'mobile']);
      if (_nameCtrl.text.isEmpty) _nameCtrl.text = pick(<String>['full_name', 'name', 'first_name']);
      if (_phoneCtrl.text.isEmpty) _phoneCtrl.text = phone;
      if (_mpesaCtrl.text.isEmpty) _mpesaCtrl.text = phone;
    } catch (_) {/* the customer types the details */}
    final ErrandConfig cfg = await _service.getErrandConfig();
    if (!mounted) return;
    setState(() {
      _config = cfg;
      if (!cfg.mpesa) _payment = 'wallet';
    });
  }

  /// Any change to what is priced drops the old price.
  void _stale() {
    if (_quote != null) setState(() => _quote = null);
  }

  Future<void> _pick({required bool store}) async {
    final dynamic result = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute<dynamic>(builder: (_) => const ChangeLocationScreen(saveAsDeliveryLocation: false)),
    );
    if (!mounted || result is! Map || result['location'] is! LatLng) return;
    final LatLng p = result['location'] as LatLng;
    String addr = (result['address'] ?? '').toString().trim();
    if (addr.isEmpty) addr = (result['detailedAddress'] ?? '').toString().trim();
    if (addr.isEmpty) addr = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
    final ParcelPoint point = ParcelPoint(lat: p.latitude, lng: p.longitude, address: addr);
    setState(() {
      if (store) {
        _store = point;
      } else {
        _dropoff = point;
      }
      _quote = null;
    });
  }

  List<ErrandItem> get _items => <ErrandItem>[
        for (final _ItemRow r in _rows)
          if (r.name.text.trim().isNotEmpty) ErrandItem(name: r.name.text.trim(), qty: r.qty),
      ];

  String? _phone(String? v) {
    final String d = (v ?? '').replaceAll(RegExp(r'\D'), '');
    final bool ok = (d.startsWith('254') && d.length == 12) || (d.startsWith('0') && d.length == 10) || d.length == 9;
    return ok ? null : 'Enter a valid Kenyan phone number';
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

  /// First tap prices the errand, second tap pays and books it.
  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final ParcelPoint? drop = _dropoff;
    if (drop == null) return _toast('Choose where to deliver', error: true);
    if (_items.isEmpty) return _toast('Add at least one item to buy', error: true);
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final double budget = double.parse(_budgetCtrl.text);
    final ErrandQuote? q = _quote;
    setState(() => _busy = true);
    try {
      if (q == null || q.expired) {
        final ErrandQuote fresh =
            await _service.quoteErrand(dropoff: drop, store: _store, items: _items, budget: budget, size: _size);
        if (mounted) setState(() => _quote = fresh);
      } else {
        final Parcel parcel = await _service.createErrand(
          quote: q,
          dropoff: drop,
          store: _store,
          items: _items,
          size: _size,
          name: _nameCtrl.text.trim(),
          phone: _phoneCtrl.text.trim(),
          note: _noteCtrl.text.trim(),
          paymentMethod: _payment,
          mpesaPhone: _payment == 'mpesa' ? _mpesaCtrl.text.trim() : null,
        );
        if (!mounted) return;
        Navigator.pushReplacement<void, void>(
          context,
          MaterialPageRoute<void>(builder: (_) => ParcelTrackingScreen(parcelId: parcel.id, initial: parcel)),
        );
        return;
      }
    } on ParcelException catch (e) {
      if (!mounted) return;
      if (e.quoteStale) _quote = null;
      _toast(e.message, error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  String _kes(double v) => 'KES ${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}';

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.xs),
        child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.slate700)),
      );

  Widget _place(String label, String value, VoidCallback onTap, {Widget? trailing}) => Card(
        color: Colors.white,
        elevation: 0,
        child: ListTile(
          onTap: onTap,
          title: Text(label, style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
          subtitle: Text(value, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: trailing ?? const Icon(Icons.chevron_right_rounded),
        ),
      );

  Widget _itemRow(int i) {
    final _ItemRow r = _rows[i];
    return Row(children: <Widget>[
      Expanded(
        child: TextFormField(
          key: ObjectKey(r),
          controller: r.name,
          maxLength: 80,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Item ${i + 1}', hintText: 'e.g. 2 kg sugar', counterText: ''),
          onChanged: (_) => _stale(),
        ),
      ),
      IconButton(
        tooltip: 'Fewer',
        onPressed: r.qty > 1 ? () => setState(() { r.qty--; _quote = null; }) : null,
        icon: const Icon(Icons.remove_circle_outline_rounded),
      ),
      Text('${r.qty}'),
      IconButton(
        tooltip: 'More',
        onPressed: r.qty < 99 ? () => setState(() { r.qty++; _quote = null; }) : null,
        icon: const Icon(Icons.add_circle_outline_rounded),
      ),
      if (_rows.length > 1)
        IconButton(
          tooltip: 'Remove',
          onPressed: () {
            setState(() {
              _rows.removeAt(i);
              _quote = null;
            });
            // Dispose after the field has left the tree.
            WidgetsBinding.instance.addPostFrameCallback((_) => r.name.dispose());
          },
          icon: const Icon(Icons.close_rounded),
        ),
    ]);
  }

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
          TextButton(
            onPressed: () => Navigator.push<void>(
                context, MaterialPageRoute<void>(builder: (_) => const ParcelHistoryScreen())),
            child: const Text('My deliveries'),
          ),
        ],
      ),
      body: _loggedIn == null
          ? const Center(child: CircularProgressIndicator(color: AppColors.brand))
          : _loggedIn!
              ? _form()
              : Center(
                  child: FilledButton(
                    onPressed: () => Navigator.pushNamed(context, Routes.signIn).then((_) => _bootstrap()),
                    child: const Text('Sign in to order'),
                  ),
                ),
      bottomNavigationBar: _loggedIn == true ? _bar() : null,
    );
  }

  Widget _form() {
    return Form(
      key: _formKey,
      // A Column (not a lazy ListView) so every field stays mounted for validation.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
          Text(_config.howItWorks, style: const TextStyle(color: AppColors.slate600)),
          _title('WHAT SHOULD WE BUY?'),
          for (int i = 0; i < _rows.length; i++) _itemRow(i),
          if (_rows.length < _config.maxItems)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _rows.add(_ItemRow())),
                icon: const Icon(Icons.add_rounded),
                label: const Text('Add item'),
              ),
            ),
          Text(_config.prohibited, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500)),
          _title('SHOPPING BUDGET'),
          TextFormField(
            controller: _budgetCtrl,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Most the items can cost (KES)'),
            onChanged: (_) => _stale(),
            validator: (String? v) {
              final double? n = double.tryParse(v ?? '');
              if (n == null || n < _config.minBudget) return 'At least ${_kes(_config.minBudget)}';
              if (n > _config.maxBudget) return 'At most ${_kes(_config.maxBudget)}';
              return null;
            },
          ),
          _title('WHERE'),
          _place(
            'Shop (optional)',
            _store?.address ?? 'Rider picks the nearest shop',
            () => _pick(store: true),
            trailing: _store == null
                ? null
                : IconButton(
                    tooltip: 'Let the rider pick',
                    onPressed: () => setState(() {
                      _store = null;
                      _quote = null;
                    }),
                    icon: const Icon(Icons.close_rounded),
                  ),
          ),
          _place('Deliver to', _dropoff?.address ?? 'Choose a location', () => _pick(store: false)),
          _title('BAG SIZE'),
          SegmentedButton<String>(
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(value: 'small', label: Text('Small')),
              ButtonSegment<String>(value: 'medium', label: Text('Medium')),
            ],
            selected: <String>{_size},
            onSelectionChanged: (Set<String> s) => setState(() {
              _size = s.first;
              _quote = null;
            }),
          ),
          _title('YOUR DETAILS'),
          TextFormField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: 'Your name'),
            validator: (String? v) => (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
          ),
          TextFormField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Your phone'),
            validator: _phone,
          ),
          TextFormField(
            controller: _noteCtrl,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Note for the rider (optional)', counterText: ''),
          ),
          _title('PAYMENT'),
          SegmentedButton<String>(
            segments: <ButtonSegment<String>>[
              if (_config.mpesa) const ButtonSegment<String>(value: 'mpesa', label: Text('M-Pesa')),
              const ButtonSegment<String>(value: 'wallet', label: Text('Wallet')),
            ],
            selected: <String>{_payment},
            onSelectionChanged: (Set<String> s) => setState(() => _payment = s.first),
          ),
          if (_payment == 'mpesa')
            TextFormField(
              controller: _mpesaCtrl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'M-Pesa number'),
              validator: _phone,
            ),
          const SizedBox(height: AppSpacing.xl),
        ]),
      ),
    );
  }

  Widget _bar() {
    final ErrandQuote? q = _quote;
    return SafeArea(
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          if (q != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text('Delivery ${_kes(q.deliveryFee)} + budget ${_kes(q.budget)}',
                  style: const TextStyle(color: AppColors.slate600)),
            ),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                  : Text(q == null ? 'See price' : 'Pay ${_kes(q.total)} & find a rider'),
            ),
          ),
        ]),
      ),
    );
  }
}
