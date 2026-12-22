// lib/screens/parcel/parcel_tracking_screen.dart
//
// Live status of one parcel: polls the backend, shows the rider, the 4-digit
// hand-over code for the receiver, and lets the sender cancel / retry M-Pesa.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';
import 'package:aquagas/utils/image_url.dart';

class ParcelTrackingScreen extends StatefulWidget {
  final String parcelId;
  final Parcel? initial;
  const ParcelTrackingScreen({super.key, required this.parcelId, this.initial});

  @override
  State<ParcelTrackingScreen> createState() => _ParcelTrackingScreenState();
}

class _ParcelTrackingScreenState extends State<ParcelTrackingScreen> with WidgetsBindingObserver {
  final ParcelService _service = ParcelService();
  Parcel? _parcel;
  String? _error;
  Timer? _timer;
  bool _busy = false;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _parcel = widget.initial;
    _refresh();
    _startPolling();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _startPolling();
    } else {
      _timer?.cancel(); // no background polling
    }
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      final Parcel? p = _parcel;
      if (p != null && p.isTerminal) {
        _timer?.cancel();
        return;
      }
      _refresh();
    });
  }

  Future<void> _refresh() async {
    if (_fetching) return;
    _fetching = true;
    try {
      final Parcel p = await _service.get(widget.parcelId);
      if (!mounted) return;
      setState(() {
        _parcel = p;
        _error = null;
      });
    } on ParcelException catch (e) {
      if (!mounted) return;
      // keep showing the last good state if we have one
      if (_parcel == null) setState(() => _error = e.message);
    } finally {
      _fetching = false;
    }
  }

  void _toast(String m, {bool error = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(m),
        backgroundColor: error ? AppColors.danger : AppColors.slate800,
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<void> _cancel() async {
    final Parcel p = _parcel!;
    final bool refundNote = p.paymentStatus == 'paid' && p.paymentMethod != 'cash';
    final bool? yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext c) => AlertDialog(
        title: Text(p.isErrand ? 'Cancel this errand?' : 'Cancel this parcel?'),
        content: Text(refundNote
            ? p.paymentMethod == 'wallet'
                ? 'Your payment will be refunded to your wallet.'
                : 'You already paid by M-Pesa. Our team will refund you after cancellation.'
            : 'The rider search will stop.'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            child: Text(p.isErrand ? 'Cancel errand' : 'Cancel parcel'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    setState(() => _busy = true);
    try {
      final Parcel u = await _service.cancel(p.id, reason: 'Canceled by sender');
      if (!mounted) return;
      setState(() => _parcel = u);
      _toast('Parcel canceled');
    } on ParcelException catch (e) {
      if (mounted) _toast(e.message, error: true);
      _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryMpesa() async {
    final Parcel p = _parcel!;
    setState(() => _busy = true);
    try {
      final Parcel u = await _service.retryMpesa(p.id);
      if (!mounted) return;
      setState(() => _parcel = u);
      _toast('Check your phone for the M-Pesa prompt');
    } on ParcelException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openRiderOnMap(ParcelRiderInfo r) async {
    if (r.lat == null || r.lng == null) return;
    final Uri uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=${r.lat},${r.lng}');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
      _toast('Could not open maps', error: true);
    }
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final Parcel? p = _parcel;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(p == null ? 'Order' : p.number),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.slate900,
        elevation: 0,
      ),
      body: p == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator(color: AppColors.brand)
                  : Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                      Text(_error!, style: const TextStyle(color: AppColors.danger)),
                      TextButton(onPressed: _refresh, child: const Text('Retry')),
                    ]),
            )
          : RefreshIndicator(
              onRefresh: _refresh,
              color: AppColors.brand,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(AppSpacing.md),
                children: <Widget>[
                  _statusCard(p),
                  if (p.awaitingMpesa) _mpesaCard(),
                  if (p.rider != null && p.isActive) _riderCard(p.rider!),
                  if (p.deliveryCode != null && p.isActive) _codeCard(p),
                  if (p.isErrand) _errandCard(p),
                  if (p.pickupPhotoUrl != null || p.deliveryPhotoUrl != null) _proofCard(p),
                  _routeCard(p),
                  _detailsCard(p),
                  if (p.canCancel) _cancelButton(),
                  const SizedBox(height: AppSpacing.xl),
                ],
              ),
            ),
    );
  }

  Widget _card({required Widget child, Color? color, Color? border}) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: color ?? Colors.white,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: border ?? AppColors.slate200),
        ),
        child: child,
      );

  ({Color fg, Color bg, IconData icon}) _tone(Parcel p) {
    switch (p.status) {
      case 'delivered':
        return (fg: AppColors.success, bg: AppColors.successSoft, icon: Icons.check_circle_rounded);
      case 'canceled':
      case 'failed':
        return (fg: AppColors.danger, bg: AppColors.dangerSoft, icon: Icons.cancel_rounded);
      case 'awaiting_payment':
        return (fg: AppColors.warning, bg: AppColors.warningSoft, icon: Icons.hourglass_bottom_rounded);
      case 'picked_up':
        return (fg: AppColors.info, bg: AppColors.infoSoft, icon: Icons.local_shipping_rounded);
      default:
        return (fg: AppColors.brandDark, bg: AppColors.green50, icon: Icons.two_wheeler_rounded);
    }
  }

  Widget _statusCard(Parcel p) {
    final t = _tone(p);
    final bool searching = p.status == 'searching' || p.status == 'offered';
    return _card(
      color: t.bg,
      border: t.bg,
      child: Row(children: <Widget>[
        searching
            ? SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3, color: t.fg))
            : Icon(t.icon, color: t.fg, size: 30),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text(p.statusLabel, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.fg)),
            if (p.status == 'canceled' && (p.cancelReason ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(p.cancelReason!, style: const TextStyle(fontSize: 12.5, color: AppColors.slate600)),
              ),
          ]),
        ),
        Text('KES ${p.total.toStringAsFixed(0)}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppColors.slate900)),
      ]),
    );
  }

  Widget _mpesaCard() {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        const Text('Complete the M-Pesa payment',
            style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.slate900)),
        const SizedBox(height: 4),
        const Text('Enter your PIN on the prompt sent to your phone. We start looking for a rider as soon as it is paid.',
            style: TextStyle(fontSize: 12.5, color: AppColors.slate500)),
        const SizedBox(height: AppSpacing.xs),
        OutlinedButton.icon(
          onPressed: _busy ? null : _retryMpesa,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Send prompt again'),
        ),
      ]),
    );
  }

  Widget _riderCard(ParcelRiderInfo r) {
    final String vehicle = <String?>[r.vehicleType, r.vehicleRegistration]
        .where((String? s) => s != null && s.isNotEmpty)
        .join(' · ');
    return _card(
      child: Row(children: <Widget>[
        const CircleAvatar(
          backgroundColor: AppColors.green100,
          child: Icon(Icons.person_rounded, color: AppColors.brandDark),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text(r.name, style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.slate900)),
            if (vehicle.isNotEmpty) Text(vehicle, style: const TextStyle(fontSize: 12.5, color: AppColors.slate500)),
            if (r.rating != null)
              Text('★ ${r.rating!.toStringAsFixed(1)}', style: const TextStyle(fontSize: 12.5, color: AppColors.slate500)),
          ]),
        ),
        if (r.lat != null && r.lng != null)
          TextButton.icon(
            onPressed: () => _openRiderOnMap(r),
            icon: const Icon(Icons.my_location_rounded, size: 18),
            label: const Text('Locate'),
          ),
      ]),
    );
  }

  Widget _codeCard(Parcel p) {
    return _card(
      color: AppColors.green50,
      border: AppColors.green100,
      child: Column(children: <Widget>[
        const Text('DELIVERY CODE',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.brandDark, letterSpacing: 0.6)),
        const SizedBox(height: 6),
        GestureDetector(
          onLongPress: () {
            Clipboard.setData(ClipboardData(text: p.deliveryCode!));
            _toast('Code copied');
          },
          child: Text(
            p.deliveryCode!.split('').join('  '),
            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900, color: AppColors.slate900, letterSpacing: 2),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '${p.isErrand ? 'Give this code to the rider when your items arrive.' : 'Give this code to ${p.receiverName}.'} The rider needs it to complete the delivery - never share it with anyone else.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12, color: AppColors.slate600),
        ),
      ]),
    );
  }

  /// Photos the rider took of the parcel at pickup and at hand-over.
  Widget _proofCard(Parcel p) {
    Widget photo(String label, String? raw) {
      final String url = normalizeImageUrl(raw);
      if (url.isEmpty) return const SizedBox.shrink();
      return Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.slate600)),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: () => showDialog<void>(
              context: context,
              builder: (BuildContext c) => Dialog(
                child: InteractiveViewer(child: Image.network(url, fit: BoxFit.contain)),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.network(
                url,
                height: 110,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (BuildContext c, Object e, StackTrace? s) =>
                    const SizedBox(height: 110, child: Center(child: Icon(Icons.broken_image_outlined))),
              ),
            ),
          ),
        ]),
      );
    }

    return _card(
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        photo('AT PICKUP', p.pickupPhotoUrl),
        if (p.pickupPhotoUrl != null && p.deliveryPhotoUrl != null) const SizedBox(width: 10),
        photo('AT DELIVERY', p.deliveryPhotoUrl),
      ]),
    );
  }

  /// Shopping list, budget, and (after shopping) what the rider paid and the receipt.
  Widget _errandCard(Parcel p) {
    final ErrandInfo e = p.errand!;
    String kes(double v) => 'KES ${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}';
    Widget row(String k, String v, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: <Widget>[
            Expanded(child: Text(k, style: const TextStyle(fontSize: 12.5, color: AppColors.slate500))),
            Text(v,
                style: TextStyle(
                    fontSize: 13, fontWeight: bold ? FontWeight.w900 : FontWeight.w600, color: AppColors.slate800)),
          ]),
        );
    final String receipt = normalizeImageUrl(e.receiptUrl);
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        const Text('SHOPPING LIST',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.slate600, letterSpacing: 0.5)),
        const SizedBox(height: 6),
        for (final ErrandItem i in e.items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text('${i.qty} x ${i.name}', style: const TextStyle(fontWeight: FontWeight.w600, color: AppColors.slate900)),
          ),
        const Divider(),
        row('Shop', e.riderPicksStore ? 'Rider picks the nearest' : (e.store ?? '-')),
        row('Delivery fee', kes(e.deliveryFee)),
        row('Budget held', kes(e.budget)),
        if (e.itemCost != null) row('Items cost', kes(e.itemCost!), bold: true),
        if (p.status == 'delivered' && e.refund != null && e.refund! > 0) row('Refunded to wallet', kes(e.refund!), bold: true),
        if (e.itemCost != null && p.status == 'picked_up' && e.budget - e.itemCost! > 0)
          row('Goes back to wallet after delivery', kes(e.budget - e.itemCost!)),
        if (receipt.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          const Text('RECEIPT',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.slate600, letterSpacing: 0.5)),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: () => showDialog<void>(
              context: context,
              builder: (BuildContext c) => Dialog(child: InteractiveViewer(child: Image.network(receipt, fit: BoxFit.contain))),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.network(
                receipt,
                height: 120,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (BuildContext c, Object err, StackTrace? s) =>
                    const SizedBox(height: 120, child: Center(child: Icon(Icons.broken_image_outlined))),
              ),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _routeCard(Parcel p) {
    Widget row(Color c, bool square, String label, String addr) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                    color: c, shape: square ? BoxShape.rectangle : BoxShape.circle, borderRadius: square ? BorderRadius.circular(2) : null),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500, fontWeight: FontWeight.w700)),
                Text(addr, style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.slate900)),
              ]),
            ),
          ]),
        );
    return _card(
      child: Column(children: <Widget>[
        row(AppColors.brand, false, p.isErrand ? 'Shop' : 'Pickup', p.pickupAddress),
        row(AppColors.danger, true, p.isErrand ? 'Deliver to · ${p.receiverName}' : 'Drop-off · ${p.receiverName}', p.dropoffAddress),
        const Divider(),
        Row(children: <Widget>[
          const Icon(Icons.route_rounded, size: 16, color: AppColors.slate500),
          const SizedBox(width: 6),
          Text('${p.distanceKm.toStringAsFixed(1)} km  ·  ~${p.durationMin} min',
              style: const TextStyle(color: AppColors.slate600, fontWeight: FontWeight.w600)),
        ]),
      ]),
    );
  }

  Widget _detailsCard(Parcel p) {
    String payLabel() {
      switch (p.paymentMethod) {
        case 'wallet':
          return 'Wallet · ${p.paymentStatus}';
        case 'mpesa':
          return 'M-Pesa · ${p.paymentStatus}';
        default:
          return p.cashCollectAt == 'dropoff' ? 'Cash · receiver pays' : 'Cash · you pay at pickup';
      }
    }

    Widget line(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            SizedBox(width: 90, child: Text(k, style: const TextStyle(fontSize: 12.5, color: AppColors.slate500))),
            Expanded(child: Text(v, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.slate800))),
          ]),
        );
    return _card(
      child: Column(children: <Widget>[
        if (!p.isErrand) ...<Widget>[
          line('Parcel', '${p.description}${p.fragile ? ' (fragile)' : ''}'),
          line('Size', p.size),
          line('Receiver', '${p.receiverName} · ${p.receiverPhone}'),
        ],
        line('Payment', payLabel()),
        if (p.createdAt != null) line('Booked', p.createdAt!.toLocal().toString().substring(0, 16)),
      ]),
    );
  }

  Widget _cancelButton() {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: OutlinedButton(
        onPressed: _busy ? null : _cancel,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.danger,
          side: const BorderSide(color: AppColors.danger),
          minimumSize: const Size.fromHeight(48),
        ),
        child: _busy
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
            : const Text('Cancel parcel'),
      ),
    );
  }
}
