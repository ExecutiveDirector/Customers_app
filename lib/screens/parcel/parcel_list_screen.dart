// lib/screens/parcel/parcel_list_screen.dart
import 'package:flutter/material.dart';

import 'package:aquagas/screens/parcel/parcel_tracking_screen.dart';
import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';

class ParcelHistoryScreen extends StatefulWidget {
  const ParcelHistoryScreen({super.key});

  @override
  State<ParcelHistoryScreen> createState() => _ParcelHistoryScreenState();
}

class _ParcelHistoryScreenState extends State<ParcelHistoryScreen> {
  final ParcelService _service = ParcelService();
  late Future<List<Parcel>> _future;

  @override
  void initState() {
    super.initState();
    _future = _service.list();
  }

  Future<void> _reload() async {
    final Future<List<Parcel>> f = _service.list();
    setState(() => _future = f);
    try {
      await f;
    } catch (_) {}
  }

  Color _color(Parcel p) {
    switch (p.status) {
      case 'delivered':
        return AppColors.success;
      case 'canceled':
      case 'failed':
        return AppColors.danger;
      case 'awaiting_payment':
        return AppColors.warning;
      default:
        return AppColors.brandDark;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('My parcels & errands'),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.slate900,
        elevation: 0,
      ),
      body: FutureBuilder<List<Parcel>>(
        future: _future,
        builder: (BuildContext context, AsyncSnapshot<List<Parcel>> snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator(color: AppColors.brand));
          }
          if (snap.hasError) {
            final Object e = snap.error!;
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                Text(e is ParcelException ? e.message : 'Could not load your parcels',
                    style: const TextStyle(color: AppColors.danger)),
                TextButton(onPressed: _reload, child: const Text('Retry')),
              ]),
            );
          }
          final List<Parcel> items = snap.data ?? <Parcel>[];
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(AppSpacing.xl),
                child: Text('No parcels yet. Your deliveries will show up here.',
                    textAlign: TextAlign.center, style: TextStyle(color: AppColors.slate500)),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: _reload,
            color: AppColors.brand,
            child: ListView.separated(
              padding: const EdgeInsets.all(AppSpacing.md),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.xs),
              itemBuilder: (BuildContext c, int i) {
                final Parcel p = items[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  onTap: () async {
                    await Navigator.push<void>(
                      c,
                      MaterialPageRoute<void>(builder: (_) => ParcelTrackingScreen(parcelId: p.id, initial: p)),
                    );
                    if (mounted) _reload();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(color: AppColors.slate200),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                      Row(children: <Widget>[
                        Icon(p.isErrand ? Icons.shopping_bag_rounded : Icons.inventory_2_rounded, size: 16, color: AppColors.slate500),
                        const SizedBox(width: 6),
                        Text(p.number, style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.slate900)),
                        const Spacer(),
                        Text('KES ${p.total.toStringAsFixed(0)}',
                            style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.slate900)),
                      ]),
                      const SizedBox(height: 4),
                      Text(p.isErrand ? p.description : '${p.pickupAddress}  →  ${p.dropoffAddress}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, color: AppColors.slate600)),
                      const SizedBox(height: 6),
                      Row(children: <Widget>[
                        Icon(Icons.circle, size: 9, color: _color(p)),
                        const SizedBox(width: 6),
                        Text(p.statusLabel,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _color(p))),
                        const Spacer(),
                        Text('${p.distanceKm.toStringAsFixed(1)} km',
                            style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
                      ]),
                    ]),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
