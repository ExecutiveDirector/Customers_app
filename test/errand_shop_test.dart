import 'package:flutter_test/flutter_test.dart';
import 'package:aquagas/services/errand_service.dart';

void main() {
  test('reads a priced shop', () {
    final ErrandShop s = ErrandShop.fromJson(<String, dynamic>{
      'id': 'aq-1',
      'name': 'Duka',
      'lat': -1.28,
      'lng': 36.81,
      'distance_km': 0.4,
      'matched': <dynamic>[
        <String, dynamic>{'item': 'Milk', 'qty': 2, 'line_total': 130},
      ],
      'missing': <dynamic>['Bread'],
      'estimate_total': 130,
      'suggested_budget': 150,
    });
    expect(s.matched.single.lineTotal, 130);
    expect(s.missing, <String>['Bread']);
    expect(s.suggestedBudget, 150);
  });

  test('a shop without prices has no estimate', () {
    final ErrandShop s = ErrandShop.fromJson(<String, dynamic>{'id': 'osm-1', 'name': 'Market'});
    expect(s.estimateTotal, isNull);
    expect(s.matched, isEmpty);
  });
}
