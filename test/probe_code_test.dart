import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';

void main() {
  test('probe 003T28-276', () {
    expect(actressCanonicalCode('003T28-276'), 'T28-276');
    expect(extractAvId(title: '003T28-276', id: '', sourceId: ''), 'T28-276');
    expect(avCodeMatchKeys('003T28-276'), contains('T28-276'));
  });
}
