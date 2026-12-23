// lib/widgets/errand_shop_picker.dart
//
// "Shop for me": a map of shops near the delivery place and a swipeable strip of
// cards with the estimated price of the customer's list, nearest first.
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import 'package:aquagas/services/errand_service.dart';
import 'package:aquagas/services/parcel_service.dart';
import 'package:aquagas/theme/app_colors.dart';
import 'package:aquagas/widgets/osm_map.dart';

class ErrandShopPicker extends StatefulWidget {
  final ParcelPoint dropoff;
  final List<ErrandShop> shops;
  final bool loading;
  final String? error;
  final String? selectedId;
  final VoidCallback onRetry;
  final ValueChanged<ErrandShop> onChoose;

  const ErrandShopPicker({
    super.key,
    required this.dropoff,
    required this.shops,
    required this.loading,
    required this.error,
    required this.selectedId,
    required this.onRetry,
    required this.onChoose,
  });

  @override
  State<ErrandShopPicker> createState() => _ErrandShopPickerState();
}

class _ErrandShopPickerState extends State<ErrandShopPicker> {
  final OsmMapController _map = OsmMapController();
  final PageController _pages = PageController(viewportFraction: 0.86);
  int _page = 0;

  @override
  void didUpdateWidget(ErrandShopPicker old) {
    super.didUpdateWidget(old);
    if (_page >= widget.shops.length) _page = 0;
  }

  @override
  void dispose() {
    _map.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _show(int i) {
    setState(() => _page = i);
    final ErrandShop s = widget.shops[i];
    _map.move(LatLng(s.lat, s.lng));
  }

  String _kes(double v) => 'KES ${v.toStringAsFixed(0)}';

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: SizedBox(
          height: 220,
          child: OsmMap(
            controller: _map,
            center: LatLng(widget.dropoff.lat, widget.dropoff.lng),
            zoom: 14,
            markers: <OsmMapMarker>[
              for (int i = 0; i < widget.shops.length; i++)
                OsmMapMarker(
                  position: LatLng(widget.shops[i].lat, widget.shops[i].lng),
                  icon: widget.shops[i].isFuel ? Icons.local_gas_station_rounded : Icons.storefront_rounded,
                  color: i == _page ? AppColors.brandDark : AppColors.slate500,
                  label: widget.shops[i].name,
                ),
              OsmMapMarker(
                position: LatLng(widget.dropoff.lat, widget.dropoff.lng),
                color: AppColors.danger,
                label: 'Deliver here',
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: AppSpacing.xs),
      if (widget.loading)
        const LinearProgressIndicator(color: AppColors.brand)
      else if (widget.error != null)
        Row(children: <Widget>[
          Expanded(child: Text(widget.error!, style: const TextStyle(color: AppColors.danger))),
          TextButton(onPressed: widget.onRetry, child: const Text('Retry')),
        ])
      else if (widget.shops.isEmpty)
        const Text('No shops found nearby. Search for one below.',
            style: TextStyle(fontSize: 12.5, color: AppColors.slate500))
      else ...<Widget>[
        SizedBox(
          // Grows with the phone's text size so the card never overflows.
          height: MediaQuery.textScalerOf(context).scale(190),
          child: PageView.builder(
            controller: _pages,
            padEnds: false,
            itemCount: widget.shops.length,
            onPageChanged: _show,
            itemBuilder: (BuildContext c, int i) => _card(widget.shops[i]),
          ),
        ),
        const Text('Swipe for more shops. Prices are estimates; unspent budget comes back to your wallet.',
            style: TextStyle(fontSize: 11.5, color: AppColors.slate500)),
      ],
    ]);
  }

  Widget _card(ErrandShop s) {
    final bool selected = s.id == widget.selectedId;
    return Container(
      margin: const EdgeInsets.only(right: AppSpacing.xs),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: selected ? AppColors.green50 : Colors.white,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: selected ? AppColors.brand : AppColors.slate200, width: selected ? 2 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Row(children: <Widget>[
          Expanded(
            child: Text(s.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          Text('${s.distanceKm.toStringAsFixed(1)} km', style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
        ]),
        const SizedBox(height: 4),
        Expanded(
          child: ListView(padding: EdgeInsets.zero, children: <Widget>[
            if (s.estimateTotal == null)
              const Text('No prices online. The rider sends the receipt.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.slate500))
            else ...<Widget>[
              for (final ErrandShopLine l in s.matched)
                Row(children: <Widget>[
                  Expanded(child: Text('${l.qty} x ${l.item}', style: const TextStyle(fontSize: 12.5))),
                  Text(_kes(l.lineTotal), style: const TextStyle(fontSize: 12.5)),
                ]),
              if (s.missing.isNotEmpty)
                Text('Not listed: ${s.missing.join(', ')}',
                    style: const TextStyle(fontSize: 12, color: AppColors.danger)),
              if (s.isFuel)
                Text('Refill price (${s.priceSource}). Give the rider your empty cylinder.',
                    style: const TextStyle(fontSize: 11.5, color: AppColors.slate500)),
            ],
          ]),
        ),
        Row(children: <Widget>[
          Expanded(
            child: Text(s.estimateTotal == null ? '' : 'About ${_kes(s.estimateTotal!)}',
                style: const TextStyle(fontWeight: FontWeight.w900)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
            onPressed: () => widget.onChoose(s),
            child: Text(selected ? 'Chosen' : 'Buy from here'),
          ),
        ]),
      ]),
    );
  }
}
