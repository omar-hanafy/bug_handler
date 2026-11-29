import 'package:bug_handler/bug_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('portable readers retain the reporting field names and cache', () async {
    var packageReads = 0;
    final app = AppContextProvider.withReaders(
      readPackage: () {
        packageReads++;
        return (
          appName: 'Sample',
          packageName: 'app.sample',
          version: '1.2.3',
          buildNumber: '47',
          buildSignature: '',
          installerStore: null,
        );
      },
      readInterfaces: () => ['wifi'],
      readBatteryLevel: () async => 62,
      additional: () => {'channel': 'test'},
    );
    final data = await app.getData();
    expect(data, {
      'appName': 'Sample',
      'packageName': 'app.sample',
      'version': '1.2.3',
      'buildNumber': '47',
      'buildSignature': '',
      'installerStore': null,
      'network': {
        'interfaces': ['wifi']
      },
      'battery': {'level': 62},
      'channel': 'test',
    });
    expect(await app.getData(), same(data));
    expect(packageReads, 1);

    final device = DeviceContextProvider.withReader(
      () async => {'platform': 'test', 'model': 'Reader'},
    );
    expect(await device.getData(), {'platform': 'test', 'model': 'Reader'});

    final network = NetworkContextProvider.withReaders(
      readInterfaces: () => ['wifi', 'vpn'],
      readWifi: () => (ssid: 'Guest', bssid: '', ipv4: '192.0.2.1', ipv6: null),
    );
    expect(await network.getData(), {
      'interfaces': ['wifi', 'vpn'],
      'wifi': {'ssid': 'Guest', 'ipv4': '192.0.2.1'},
    });
  });

  test('unavailable capability readers preserve partial context', () async {
    final app = AppContextProvider.withReaders(
      readPackage: () => (
        appName: 'A',
        packageName: 'a',
        version: '1',
        buildNumber: '1',
        buildSignature: '',
        installerStore: null,
      ),
      readInterfaces: () => throw UnsupportedError('network'),
      readBatteryLevel: () async => throw UnsupportedError('battery'),
    );
    expect(await app.getData(),
        containsPair('network', {'interfaces': <String>[]}));
    expect(await app.getData(), containsPair('battery', {'level': -1}));
    final brokenDevice = DeviceContextProvider.withReader(
      () => throw StateError('device'),
    );
    expect(await brokenDevice.getData(), {
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
    });
    var wifiReads = 0;
    final offline = NetworkContextProvider.withReaders(
      readInterfaces: () => ['none'],
      readWifi: () {
        wifiReads++;
        throw StateError('wifi');
      },
    );
    expect(await offline.getData(), {
      'interfaces': ['none']
    });
    expect(wifiReads, 0);
    final denied = NetworkContextProvider.withReaders(
      readInterfaces: () => ['wifi'],
      readWifi: () async => throw UnsupportedError('wifi'),
    );
    expect(await denied.getData(), {
      'interfaces': ['wifi']
    });
  });
}
