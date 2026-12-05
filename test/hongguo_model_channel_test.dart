import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/hongguo_identity.dart';

HongguoIdentityService _service({
  required MemoryHongguoIdentityStore store,
  required String ip,
  required DateTime now,
  HongguoRealDevice? Function()? realDeviceSource,
}) {
  return HongguoIdentityService(
    store: store,
    ipProbe: () async => ip,
    clock: () => now,
    realDeviceSource: realDeviceSource,
  );
}

class _FakeSource implements HongguoDeviceModelSource {
  _FakeSource(this._fetch);

  final Future<Map<String, String?>?> Function() _fetch;

  @override
  Future<Map<String, String?>?> fetchDeviceFields() => _fetch();
}

void main() {
  setUp(() => HongguoDeviceModel.debugReset());
  tearDown(() => HongguoDeviceModel.debugReset());

  group('真机信号过滤', () {
    test('正常三字段透传，品牌/型号原样保留', () {
      final device = filterHongguoDeviceSignal(
        brand: 'HUAWEI',
        model: 'ALN-AL00',
        manufacturer: 'HUAWEI',
      );
      expect(device, isNotNull);
      expect(device!.brand, 'HUAWEI');
      expect(device.model, 'ALN-AL00');
    });

    test('品牌为空以厂商兜底', () {
      final device = filterHongguoDeviceSignal(
        brand: '',
        model: 'ALN-AL00',
        manufacturer: 'HUAWEI',
      );
      expect(device, isNotNull);
      expect(device!.brand, 'HUAWEI');
    });

    test('假值标记逐个命中被滤（大小写不敏感）', () {
      for (final marker in hongguoFakeDeviceMarkers) {
        final device = filterHongguoDeviceSignal(
          brand: 'HUAWEI',
          model: 'XX-${marker.toUpperCase()}-YY',
          manufacturer: 'HUAWEI',
        );
        expect(device, isNull, reason: 'marker=$marker 应被滤');
      }
    });

    test('厂商字段命中假值同样被滤', () {
      final device = filterHongguoDeviceSignal(
        brand: 'HUAWEI',
        model: 'ALN-AL00',
        manufacturer: 'generic-android',
      );
      expect(device, isNull);
    });

    test('过长判无信号；恰在上限内透传', () {
      final tooLong = 'A' * (hongguoDeviceFieldMaxLength + 1);
      expect(
        filterHongguoDeviceSignal(brand: 'HUAWEI', model: tooLong),
        isNull,
      );
      expect(
        filterHongguoDeviceSignal(brand: tooLong, model: 'ALN-AL00'),
        isNull,
      );
      final atLimit = 'A' * hongguoDeviceFieldMaxLength;
      expect(
        filterHongguoDeviceSignal(brand: 'HUAWEI', model: atLimit),
        isNotNull,
      );
    });

    test('空信号：型号空、品牌与厂商都空', () {
      expect(filterHongguoDeviceSignal(brand: 'HUAWEI', model: '  '), isNull);
      expect(filterHongguoDeviceSignal(brand: null, model: 'ALN-AL00'), isNull);
      expect(filterHongguoDeviceSignal(), isNull);
    });
  });

  group('送达点（HongguoDeviceModel）', () {
    test('真值收下；后来的空/假送达不冲掉已送达真值', () {
      expect(
        HongguoDeviceModel.ingest(
          brand: 'HUAWEI',
          model: 'ALN-AL00',
          manufacturer: 'HUAWEI',
        ),
        isTrue,
      );
      expect(HongguoDeviceModel.current!.model, 'ALN-AL00');
      expect(HongguoDeviceModel.ingest(), isFalse);
      expect(
        HongguoDeviceModel.ingest(brand: 'unknown', model: 'unknown'),
        isFalse,
      );
      expect(HongguoDeviceModel.current!.model, 'ALN-AL00');
      expect(HongguoDeviceModel.current!.brand, 'HUAWEI');
    });
  });

  group('真机档案生成', () {
    test('品牌/型号为真机值，UA 机型段随真机走、版本全链同源', () {
      final profile = HongguoDeviceProfile.forRealDevice(
        brand: 'HUAWEI',
        model: 'ALN-AL00',
      );
      expect(profile.brand, 'HUAWEI');
      expect(profile.model, 'ALN-AL00');
      expect(profile.versionName, HongguoDeviceProfile.current.versionName);
      expect(profile.versionCode, HongguoDeviceProfile.current.versionCode);
      expect(profile.userAgent, contains('ALN-AL00'));
      expect(profile.userAgent, contains(profile.versionCode));
      expect(
        profile.userAgent,
        isNot(contains(HongguoDeviceProfile.current.model)),
      );
    });

    test('真机档案的派生种子随型号变，与档案池种子不同', () {
      const deriver = HongguoIdentityDeriver();
      final pool = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-11-29',
        generation: 0,
      );
      final real = deriver.derive(
        ip: '1.2.3.4',
        dateStamp: '2026-11-29',
        generation: 0,
        profile: HongguoDeviceProfile.forRealDevice(
          brand: 'HUAWEI',
          model: 'ALN-AL00',
        ),
      );
      expect(real.deviceId, isNot(pool.deviceId));
      expect(real.installId, isNot(pool.installId));
      expect(real.profile.model, 'ALN-AL00');
    });

    test('身份落盘往返保住机型底', () {
      final identity = const HongguoIdentityDeriver().derive(
        ip: '1.2.3.4',
        dateStamp: '2026-11-29',
        generation: 0,
        profile: HongguoDeviceProfile.forRealDevice(
          brand: 'HUAWEI',
          model: 'ALN-AL00',
        ),
      );
      final restored = HongguoAnonIdentity.fromJson(identity.toJson());
      expect(restored.profile.brand, 'HUAWEI');
      expect(restored.profile.model, 'ALN-AL00');
      expect(restored.deviceId, identity.deviceId);
    });
  });

  group('服务生效档案', () {
    test('无真机信号：退化档案池，派生与改前逐字一致', () async {
      final store = MemoryHongguoIdentityStore();
      final service = _service(
        store: store,
        ip: '1.2.3.4',
        now: DateTime(2026, 11, 29, 10),
        realDeviceSource: () => null,
      );
      final identity = await service.ensureCurrent();
      final expected = const HongguoIdentityDeriver().derive(
        ip: '1.2.3.4',
        dateStamp: '2026-11-29',
        generation: 0,
      );
      expect(identity.deviceId, expected.deviceId);
      expect(identity.installId, expected.installId);
      expect(identity.profile.model, HongguoDeviceProfile.current.model);
    });

    test('真机注入：身份档案为真机值，种子随机型走', () async {
      final store = MemoryHongguoIdentityStore();
      final service = _service(
        store: store,
        ip: '1.2.3.4',
        now: DateTime(2026, 11, 29, 10),
        realDeviceSource: () =>
            const HongguoRealDevice(brand: 'HUAWEI', model: 'ALN-AL00'),
      );
      final identity = await service.ensureCurrent();
      expect(identity.profile.brand, 'HUAWEI');
      expect(identity.profile.model, 'ALN-AL00');
      final expected = const HongguoIdentityDeriver().derive(
        ip: '1.2.3.4',
        dateStamp: '2026-11-29',
        generation: 0,
        profile: HongguoDeviceProfile.forRealDevice(
          brand: 'HUAWEI',
          model: 'ALN-AL00',
        ),
      );
      expect(identity.deviceId, expected.deviceId);
    });

    test('默认送达源读 HongguoDeviceModel：送达后服务即以真机为底', () async {
      HongguoDeviceModel.ingest(
        brand: 'HUAWEI',
        model: 'ALN-AL00',
        manufacturer: 'HUAWEI',
      );
      final store = MemoryHongguoIdentityStore();
      final service = _service(
        store: store,
        ip: '1.2.3.4',
        now: DateTime(2026, 11, 29, 10),
      );
      final identity = await service.ensureCurrent();
      expect(identity.profile.model, 'ALN-AL00');
    });

    test('异步补达：先档案池、真机到后下一次校验换底、再校验稳定不 churn', () async {
      HongguoRealDevice? arrived;
      final store = MemoryHongguoIdentityStore();
      final service = _service(
        store: store,
        ip: '1.2.3.4',
        now: DateTime(2026, 11, 29, 10),
        realDeviceSource: () => arrived,
      );
      final poolIdentity = await service.ensureCurrent();
      expect(poolIdentity.profile.model, HongguoDeviceProfile.current.model);
      final writesAfterPool = store.writeCount;

      arrived = const HongguoRealDevice(brand: 'HUAWEI', model: 'ALN-AL00');
      final realIdentity = await service.ensureCurrent();
      expect(realIdentity.profile.model, 'ALN-AL00');
      expect(realIdentity.deviceId, isNot(poolIdentity.deviceId));
      expect(store.writeCount, writesAfterPool + 1);

      final stable = await service.ensureCurrent();
      expect(stable.deviceId, realIdentity.deviceId);
      expect(store.writeCount, writesAfterPool + 1);
    });
  });

  group('通道取数（primeHongguoDeviceModel）', () {
    test('通道回真值：送达成功', () async {
      final ok = await primeHongguoDeviceModel(
        source: _FakeSource(
          () async => {
            'brand': 'HUAWEI',
            'model': 'ALN-AL00',
            'manufacturer': 'HUAWEI',
          },
        ),
      );
      expect(ok, isTrue);
      expect(HongguoDeviceModel.current!.model, 'ALN-AL00');
    });

    test('通道抛错：吞掉回 false，身份初始化照常完成', () async {
      final ok = await primeHongguoDeviceModel(
        source: _FakeSource(() async => throw StateError('channel dead')),
      );
      expect(ok, isFalse);
      expect(HongguoDeviceModel.current, isNull);

      final store = MemoryHongguoIdentityStore();
      final service = _service(
        store: store,
        ip: '1.2.3.4',
        now: DateTime(2026, 11, 29, 10),
      );
      final identity = await service.ensureCurrent();
      expect(identity.isWellFormed, isTrue);
      expect(identity.profile.model, HongguoDeviceProfile.current.model);
    });

    test('通道超时：回 false 不挂起', () async {
      final ok = await primeHongguoDeviceModel(
        source: _FakeSource(() => Completer<Map<String, String?>?>().future),
        timeout: const Duration(milliseconds: 50),
      );
      expect(ok, isFalse);
      expect(HongguoDeviceModel.current, isNull);
    });

    test('通道回假值：过滤后不送达', () async {
      final ok = await primeHongguoDeviceModel(
        source: _FakeSource(
          () async => {
            'brand': 'unknown',
            'model': 'unknown',
            'manufacturer': 'unknown',
          },
        ),
      );
      expect(ok, isFalse);
      expect(HongguoDeviceModel.current, isNull);
    });
  });
}
