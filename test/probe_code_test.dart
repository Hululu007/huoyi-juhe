import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';

void main() {
  test('probe codes', () {
    expect(actressCanonicalCode('003T28-276'), 'T28-276');
    expect(extractAvId(title: '003T28-276'), 'T28-276');
    expect(extractAvId(title: 'T28-276'), 'T28-276');
    expect(extractAvId(title: '001HMNF-071'), '001HMNF-071');
    expect(avCodesMatch('001HMNF-071', 'HMNF-071'), isTrue);
    expect(extractAvId(title: '016DHT-0282'), '016DHT-0282');
    expect(extractAvId(title: 'SSIS-123'), 'SSIS-123');
    expect(extractAvId(title: 'some x264-1080p rip'), isNull);
  });
}
