@TestOn('vm')
library;

import 'package:battery_plus/battery_plus.dart';
import 'package:bug_handler/bug_handler.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _Battery extends Fake implements Battery {
  @override
  Future<int> get batteryLevel async => 82;
}

class _Connectivity extends Fake implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [ConnectivityResult.wifi];
}

class _NetworkInfo extends Fake implements NetworkInfo {
  @override
  Future<String?> getWifiName() async => 'guest';

  @override
  Future<String?> getWifiBSSID() async => null;

  @override
  Future<String?> getWifiIP() async => '';

  @override
  Future<String?> getWifiIPv6() async => null;
}

class _DeviceInfo extends Fake implements DeviceInfoPlugin {
  @override
  Future<LinuxDeviceInfo> get linuxInfo async => LinuxDeviceInfo(
        name: 'Example',
        id: 'example',
        prettyName: 'Example Linux',
        machineId: null,
      );
}

void main() {
  test('existing native plugin arguments still supply context', () async {
    final connectivity = _Connectivity();
    final app = AppContextProvider(
      packageInfo: PackageInfo(
        appName: 'Example',
        packageName: 'package.example',
        version: '1.2.3',
        buildNumber: '3',
        buildSignature: 'abcd',
        installerStore: 'example.store',
      ),
      battery: _Battery(),
      connectivity: connectivity,
      additional: () => {'version': 'override'},
    );
    final data = await app.getData();
    expect(data['version'], 'override');
    expect(data['packageName'], 'package.example');
    expect(data['installerStore'], 'example.store');
    expect(data['buildSignature'], 'abcd');
    expect(data['battery'], {'level': 82});
    expect(data['network'], {
      'interfaces': ['wifi']
    });

    final network = NetworkContextProvider(
        connectivity: connectivity, info: _NetworkInfo());
    expect(await network.getData(), {
      'interfaces': ['wifi'],
      'wifi': {'ssid': 'guest'},
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final device = DeviceContextProvider(deviceInfo: _DeviceInfo());
    final details = await device.getData();
    expect(details['platform'], 'linux');
    expect(details['prettyName'], 'Example Linux');
    expect(details['machineId'], isNull);
  });
}
