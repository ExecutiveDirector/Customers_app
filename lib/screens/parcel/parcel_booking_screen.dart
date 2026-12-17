// lib/screens/parcel/parcel_booking_screen.dart
//
// "Send a parcel" - Bolt/Uber style booking:
//   1. pick pickup + drop-off on the map
//   2. choose parcel size
//   3. see the distance-based fare update live (server quote)
//   4. pay by wallet / M-Pesa / cash and request a rider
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
import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';

class ParcelBookingScreen extends StatefulWidget {
  const ParcelBookingScreen({super.key});

  @override
  State<ParcelBookingScreen> createState() => _ParcelBookingScreenState();
}

class _ParcelBookingScreenState extends State<ParcelBookingScreen> {
  final ParcelService _service = ParcelService();
  final AuthService _auth = AuthService();

  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _senderNameCtrl = TextEditingController();
  final TextEditingController _senderPhoneCtrl = TextEditingController();
  final TextEditingController _receiverNameCtrl = TextEditingController();
  final TextEditingController _receiverPhoneCtrl = TextEditingController();
  final TextEditingController _pickupNoteCtrl = TextEditingController();
  final TextEditingController _dropNoteCtrl = TextEditingController();
  final TextEditingController _mpesaPhoneCtrl = TextEditingController();

  ParcelConfig _config = ParcelConfig.fallback;
  ParcelPoint? _pickup;
  ParcelPoint? _dropoff;
  String _size = 'small';
  bool _fragile = false;

  // payment
  String _payment = 'mpesa'; // wallet | mpesa | cash
  String _cashAt = 'pickup'; // pickup | dropoff
  double? _walletBalance;

  // quote
  ParcelQuote? _quote;
  bool _quoting = false;
  String? _quoteError;
  Timer? _quoteDebounce;
  int _quoteSeq = 0; // ignore answers to outdated requests

  bool _loggedIn = true;
  bool _submitting = false;
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _quoteDebounce?.cancel();
    for (final TextEditingController c in <TextEditingController>[
      _descCtrl, _senderNameCtrl, _senderPhoneCtrl, _receiverNameCtrl,
      _receiverPhoneCtrl, _pickupNoteCtrl, _dropNoteCtrl, _mpesaPhoneCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The saved login data is `{account, profile, ...}` (not flat), so look in every
  /// nested map. Uses the stored copy first, then refreshes from the server if it lacks a name/phone.
  Future<void> _prefillSender() async {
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
        if (_senderNameCtrl.text.isEmpty && name.isNotEmpty) _senderNameCtrl.text = name;
        if (_senderPhoneCtrl.text.isEmpty && phone.isNotEmpty) _senderPhoneCtrl.text = phone;
        if (_mpesaPhoneCtrl.text.isEmpty && phone.isNotEmpty) _mpesaPhoneCtrl.text = phone;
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
    // Pre-fill the sender from the saved profile (still editable - this is just a starting point).
    await _prefillSender();
    final ParcelConfig cfg = await _service.getConfig();
    if (!mounted) return;
    setState(() {
      _config = cfg;
      if (!cfg.mpesa && _payment == 'mpesa') _payment = cfg.cash ? 'cash' : 'wallet';
    });
    _loadWallet();
  }

  Future<void> _loadWallet() async {
    try {
      final AccountSummary s = await AccountService().getAccountSummary();
      if (mounted) setState(() => _walletBalance = s.walletBalance);
    } catch (_) {/* wallet row just shows no balance */}
  }

  // ── location picking ──────────────────────────────────────────────────────
  Future<void> _pick({required bool pickup}) async {
    final dynamic result = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute<dynamic>(
        builder: (_) => const ChangeLocationScreen(saveAsDeliveryLocation: false),
      ),
    );
    if (result is! Map || result['location'] is! LatLng) return;
    final LatLng p = result['location'] as LatLng;
    String addr = (result['address'] ?? '').toString().trim();
    if (addr.isEmpty) addr = (result['detailedAddress'] ?? '').toString().trim();
    if (addr.isEmpty) addr = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
    final ParcelPoint point = ParcelPoint(lat: p.latitude, lng: p.longitude, address: addr);
    setState(() => pickup ? _pickup = point : _dropoff = point);
    _requestQuote();
  }

  void _swap() {
    if (_pickup == null && _dropoff == null) return;
    setState(() {
      final ParcelPoint? t = _pickup;
      _pickup = _dropoff;
      _dropoff = t;
    });
    _requestQuote();
  }

  // ── live fare ─────────────────────────────────────────────────────────────
  void _requestQuote({bool immediate = false}) {
    _quoteDebounce?.cancel();
    if (_pickup == null || _dropoff == null) {
      setState(() {
        _quote = null;
        _quoteError = null;
        _quoting = false;
      });
      return;
    }
    setState(() {
      _quote = null; // never show a stale price for a different trip
      _quoteError = null;
      _quoting = true;
    });
    _quoteDebounce = Timer(immediate ? Duration.zero : const Duration(milliseconds: 350), _fetchQuote);
  }

  Future<void> _fetchQuote() async {
    final ParcelPoint? a = _pickup;
    final ParcelPoint? b = _dropoff;
    if (a == null || b == null) return;
    final int seq = ++_quoteSeq;
    try {
      final ParcelQuote q = await _service.quote(pickup: a, dropoff: b, size: _size);
      if (!mounted || seq != _quoteSeq) return;
      setState(() {
        _quote = q;
        _quoting = false;
      });
    } on ParcelException catch (e) {
      if (!mounted || seq != _quoteSeq) return;
      setState(() {
        _quoteError = e.message;
        _quoting = false;
      });
    }
  }

  // ── booking ───────────────────────────────────────────────────────────────
  double get _total => _quote?.fare.total ?? 0;

  bool get _walletShort => _walletBalance != null && _walletBalance! + 0.001 < _total;
  bool get _cashTooBig => _payment == 'cash' && _total > _config.cashMax;

  bool get _canBook =>
      !_submitting && _quote != null && !_quote!.expired && !_quoting && !_walletBlocked && !_cashTooBig;
  bool get _walletBlocked => _payment == 'wallet' && _walletShort;

  String? _validatePhone(String? v) {
    final String d = (v ?? '').replaceAll(RegExp(r'\D'), '');
    final bool ok = (d.startsWith('254') && d.length == 12) || (d.startsWith('0') && d.length == 10) || d.length == 9;
    return ok ? null : 'Enter a valid Kenyan phone number';
  }

  Future<void> _book() async {
    FocusScope.of(context).unfocus();
    if (_pickup == null || _dropoff == null) {
      _toast('Choose a pickup and a drop-off first');
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    ParcelQuote? q = _quote;
    if (q == null || q.expired) {
      _toast('Updating your price...');
      _requestQuote(immediate: true);
      return;
    }
    setState(() => _submitting = true);
    try {
      final Parcel parcel = await _service.create(
        quote: q,
        pickup: _pickup!,
        dropoff: _dropoff!,
        senderName: _senderNameCtrl.text.trim(),
        senderPhone: _senderPhoneCtrl.text.trim(),
        receiverName: _receiverNameCtrl.text.trim(),
        receiverPhone: _receiverPhoneCtrl.text.trim(),
        description: _descCtrl.text.trim(),
        fragile: _fragile,
        paymentMethod: _payment,
        mpesaPhone: _payment == 'mpesa' ? _mpesaPhoneCtrl.text.trim() : null,
        cashCollectAt: _payment == 'cash' ? _cashAt : null,
        pickupNote: _pickupNoteCtrl.text.trim(),
        dropoffNote: _dropNoteCtrl.text.trim(),
      );
      if (!mounted) return;
      Navigator.pushReplacement<void, void>(
        context,
        MaterialPageRoute<void>(builder: (_) => ParcelTrackingScreen(parcelId: parcel.id, initial: parcel)),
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

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Send a parcel'),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.slate900,
        elevation: 0,
        actions: <Widget>[
          TextButton.icon(
            onPressed: () => Navigator.push<void>(
                context, MaterialPageRoute<void>(builder: (_) => const ParcelHistoryScreen())),
            icon: const Icon(Icons.history_rounded, size: 18),
            label: const Text('My parcels'),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.local_shipping_rounded, size: 64, color: AppColors.brand),
            const SizedBox(height: AppSpacing.md),
            const Text('Sign in to send a parcel',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.slate900)),
            const SizedBox(height: AppSpacing.xs),
            const Text('We need your account so the rider and receiver can reach you.',
                textAlign: TextAlign.center, style: TextStyle(color: AppColors.slate500)),
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
              onPressed: () => Navigator.pushNamed(context, Routes.signIn).then((_) => _bootstrap().then((_) {
                    if (mounted) setState(() => _loggedIn = true);
                  })),
              child: const Text('Sign in'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? padding}) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: padding ?? const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.slate200),
      ),
      child: child,
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.xs, top: AppSpacing.xs),
        child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.slate700, letterSpacing: 0.3)),
      );

  Widget _buildForm() {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: <Widget>[
          _buildRouteCard(),
          _sectionTitle('PARCEL SIZE'),
          _buildSizes(),
          _buildFareCard(),
          _sectionTitle('WHAT ARE YOU SENDING?'),
          _card(
            child: Column(children: <Widget>[
              TextFormField(
                controller: _descCtrl,
                maxLength: 120,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Describe the parcel', hintText: 'e.g. Documents, shoe box, phone', counterText: ''),
                validator: (String? v) => (v == null || v.trim().isEmpty) ? 'Tell the rider what they are carrying' : null,
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _fragile,
                activeColor: AppColors.brand,
                onChanged: (bool v) => setState(() => _fragile = v),
                title: const Text('Fragile - handle with care'),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_config.prohibited, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500)),
              ),
            ]),
          ),
          _sectionTitle('SENDER (PICKUP CONTACT)'),
          _card(
            child: Column(children: <Widget>[
              TextFormField(
                controller: _senderNameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Your name'),
              ),
              const SizedBox(height: AppSpacing.xs),
              TextFormField(
                controller: _senderPhoneCtrl,
                keyboardType: TextInputType.phone,
                inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                decoration: const InputDecoration(labelText: 'Your phone', hintText: '0712 345 678'),
                validator: _validatePhone,
              ),
              const SizedBox(height: AppSpacing.xs),
              TextFormField(
                controller: _pickupNoteCtrl,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Pickup note (optional)', hintText: 'Gate, floor, landmark', counterText: ''),
              ),
            ]),
          ),
          _sectionTitle('RECEIVER (DROP-OFF CONTACT)'),
          _card(
            child: Column(children: <Widget>[
              TextFormField(
                controller: _receiverNameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Receiver name'),
                validator: (String? v) => (v == null || v.trim().isEmpty) ? 'Enter the receiver\'s name' : null,
              ),
              const SizedBox(height: AppSpacing.xs),
              TextFormField(
                controller: _receiverPhoneCtrl,
                keyboardType: TextInputType.phone,
                inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                decoration: const InputDecoration(labelText: 'Receiver phone', hintText: '0712 345 678'),
                validator: _validatePhone,
              ),
              const SizedBox(height: AppSpacing.xs),
              TextFormField(
                controller: _dropNoteCtrl,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Drop-off note (optional)', hintText: 'Gate, floor, landmark', counterText: ''),
              ),
            ]),
          ),
          _sectionTitle('PAYMENT'),
          _buildPayment(),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _buildRouteCard() {
    return _card(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.xs),
      child: Column(children: <Widget>[
        _routeRow(
          dot: AppColors.brand,
          label: 'Pickup',
          value: _pickup?.address,
          hint: 'Where should we collect it?',
          onTap: () => _pick(pickup: true),
          trailing: IconButton(
            tooltip: 'Swap',
            onPressed: _swap,
            icon: const Icon(Icons.swap_vert_rounded, color: AppColors.slate500),
          ),
        ),
        const Divider(height: 1),
        _routeRow(
          dot: AppColors.danger,
          square: true,
          label: 'Drop-off',
          value: _dropoff?.address,
          hint: 'Where is it going?',
          onTap: () => _pick(pickup: false),
        ),
      ]),
    );
  }

  Widget _routeRow({
    required Color dot,
    required String label,
    required String? value,
    required String hint,
    required VoidCallback onTap,
    bool square = false,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(children: <Widget>[
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(color: dot, shape: square ? BoxShape.rectangle : BoxShape.circle, borderRadius: square ? BorderRadius.circular(2) : null),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(
                value ?? hint,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: value == null ? FontWeight.w500 : FontWeight.w700,
                  color: value == null ? AppColors.slate400 : AppColors.slate900,
                ),
              ),
            ]),
          ),
          trailing ?? const Icon(Icons.chevron_right_rounded, color: AppColors.slate400),
        ]),
      ),
    );
  }

  Widget _buildSizes() {
    return Row(
      children: <Widget>[
        for (int i = 0; i < _config.sizes.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(width: AppSpacing.xs),
          Expanded(child: _sizeTile(_config.sizes[i])),
        ],
      ],
    );
  }

  Widget _sizeTile(ParcelSize s) {
    final bool selected = _size == s.id;
    final IconData icon = s.id == 'small'
        ? Icons.mail_outline_rounded
        : s.id == 'medium'
            ? Icons.inventory_2_outlined
            : Icons.local_shipping_outlined;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () {
        if (_size == s.id) return;
        setState(() => _size = s.id);
        _requestQuote(immediate: true);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm, horizontal: AppSpacing.xs),
        decoration: BoxDecoration(
          color: selected ? AppColors.green50 : Colors.white,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: selected ? AppColors.brand : AppColors.slate200, width: selected ? 2 : 1),
        ),
        child: Column(children: <Widget>[
          Icon(icon, color: selected ? AppColors.brandDark : AppColors.slate500),
          const SizedBox(height: 4),
          Text(s.label, style: TextStyle(fontWeight: FontWeight.w800, color: selected ? AppColors.brandDark : AppColors.slate800)),
          const SizedBox(height: 2),
          Text(
            s.hint,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10.5, color: AppColors.slate500, height: 1.25),
          ),
        ]),
      ),
    );
  }

  String _kes(double v) => 'KES ${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}';

  Widget _buildFareCard() {
    Widget body;
    if (_pickup == null || _dropoff == null) {
      body = const Text('Choose pickup and drop-off to see your price.',
          style: TextStyle(color: AppColors.slate500));
    } else if (_quoting) {
      body = const Row(children: <Widget>[
        SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.4, color: AppColors.brand)),
        SizedBox(width: AppSpacing.sm),
        Text('Calculating your fare...', style: TextStyle(color: AppColors.slate600)),
      ]);
    } else if (_quoteError != null) {
      body = Row(children: <Widget>[
        const Icon(Icons.error_outline_rounded, color: AppColors.danger),
        const SizedBox(width: AppSpacing.sm),
        Expanded(child: Text(_quoteError!, style: const TextStyle(color: AppColors.danger))),
        TextButton(onPressed: () => _requestQuote(immediate: true), child: const Text('Retry')),
      ]);
    } else if (_quote != null) {
      final ParcelQuote q = _quote!;
      final ParcelFare f = q.fare;
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: <Widget>[
          Text(_kes(f.total), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: AppColors.slate900)),
          const Spacer(),
          Text('${q.distanceKm.toStringAsFixed(1)} km  ·  ~${q.durationMin} min',
              style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.slate600)),
        ]),
        const SizedBox(height: AppSpacing.xs),
        _fareLine('Base fare', f.baseFare),
        _fareLine('Distance (${q.distanceKm.toStringAsFixed(1)} km × ${_kes(_config.perKm)})', f.distanceFare),
        if (f.timeFare > 0) _fareLine('Time', f.timeFare),
        if (f.sizeSurcharge > 0) _fareLine('Size surcharge', f.sizeSurcharge),
        if (f.surgeAmount > 0) _fareLine('High demand (×${f.surgeMultiplier.toStringAsFixed(1)})', f.surgeAmount),
        if (f.minimumAdjustment > 0) _fareLine('Minimum fare adjustment', f.minimumAdjustment),
      ]);
    } else {
      body = const SizedBox.shrink();
    }
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      const Text('Estimated fare', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.slate500, letterSpacing: 0.3)),
      const SizedBox(height: AppSpacing.xs),
      body,
    ]));
  }

  Widget _fareLine(String label, double v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: <Widget>[
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5, color: AppColors.slate500))),
          Text(_kes(v), style: const TextStyle(fontSize: 12.5, color: AppColors.slate600, fontWeight: FontWeight.w600)),
        ]),
      );

  Widget _buildPayment() {
    return _card(
      padding: EdgeInsets.zero,
      child: Column(children: <Widget>[
        if (_config.mpesa)
          _payTile(
            id: 'mpesa',
            icon: Icons.phone_android_rounded,
            title: 'M-Pesa',
            subtitle: 'We send a prompt to your phone',
            extra: _payment == 'mpesa'
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
                    child: TextFormField(
                      controller: _mpesaPhoneCtrl,
                      keyboardType: TextInputType.phone,
                      inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                      decoration: const InputDecoration(labelText: 'M-Pesa number', isDense: true),
                      validator: (String? v) => _payment == 'mpesa' ? _validatePhone(v) : null,
                    ),
                  )
                : null,
          ),
        _payTile(
          id: 'wallet',
          icon: Icons.account_balance_wallet_rounded,
          title: 'AquaGas wallet',
          subtitle: _walletBalance == null
              ? 'Pay from your balance'
              : _walletShort
                  ? 'Balance ${_kes(_walletBalance!)} - not enough, top up first'
                  : 'Balance ${_kes(_walletBalance!)}',
          warn: _walletShort,
        ),
        if (_config.cash)
          _payTile(
            id: 'cash',
            icon: Icons.payments_rounded,
            title: 'Cash',
            subtitle: _cashTooBig ? 'Cash is limited to ${_kes(_config.cashMax)}' : 'Pay the rider in cash',
            warn: _cashTooBig,
            extra: _payment == 'cash'
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
                    child: SegmentedButton<String>(
                      segments: const <ButtonSegment<String>>[
                        ButtonSegment<String>(value: 'pickup', label: Text('I pay at pickup')),
                        ButtonSegment<String>(value: 'dropoff', label: Text('Receiver pays')),
                      ],
                      selected: <String>{_cashAt},
                      onSelectionChanged: (Set<String> s) => setState(() => _cashAt = s.first),
                    ),
                  )
                : null,
          ),
      ]),
    );
  }

  Widget _payTile({
    required String id,
    required IconData icon,
    required String title,
    required String subtitle,
    bool warn = false,
    Widget? extra,
  }) {
    final bool selected = _payment == id;
    return Column(children: <Widget>[
      ListTile(
        onTap: () => setState(() => _payment = id),
        leading: Icon(icon, color: selected ? AppColors.brandDark : AppColors.slate500),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(subtitle, style: TextStyle(fontSize: 12, color: warn ? AppColors.danger : AppColors.slate500)),
        trailing: Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
            color: selected ? AppColors.brand : AppColors.slate300),
      ),
      if (extra != null) extra,
    ]);
  }

  Widget _buildBookBar() {
    String label;
    if (_submitting) {
      label = 'Requesting...';
    } else if (_quote == null) {
      label = 'Enter pickup & drop-off';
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
