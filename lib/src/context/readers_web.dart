import 'dart:js_interop';

import 'package:bug_handler/src/context/data.dart';
import 'package:device_info_plus_platform_interface/device_info_plus_platform_interface.dart';
import 'package:package_info_plus_platform_interface/package_info_platform_interface.dart';
import 'package:web/web.dart' as web;

AppPackageData? _packageData;

/// Reads Flutter's version.json through the registered web package plugin.
Future<AppPackageData> readPackage() async {
  final cached = _packageData;
  if (cached != null) return cached;
  final data = await PackageInfoPlatform.instance.getAll();
  return _packageData = (
    appName: data.appName,
    packageName: data.packageName,
    version: data.version,
    buildNumber: data.buildNumber,
    buildSignature: data.buildSignature,
    installerStore: data.installerStore,
  );
}

/// Browsers do not expose SSID, BSSID or interface addresses to web apps.
WifiContextData? readWifi() => null;

/// Reads the browser plugin's diagnostics using the report's existing field names.
Future<Map<String, Object?>> Function() deviceReader() => () async {
      final data = (await DeviceInfoPlatform.instance.deviceInfo()).data;
      return {
        'platform': 'web',
        'browserName': (data['browserName'] as Enum).name,
        'appVersion': data['appVersion'],
        'platformVersion': data['platform'],
        'userAgent': data['userAgent'],
        'hardwareConcurrency': data['hardwareConcurrency'],
        'language': data['language'],
        // The plugin's List contains JS strings on Wasm. Reports need Dart strings.
        'languages': web.window.navigator.languages.toDart
            .map((language) => language.toDart)
            .toList(growable: false),
        'vendor': data['vendor'],
        'vendorSub': data['vendorSub'],
        'product': data['product'],
        'productSub': data['productSub'],
        'maxTouchPoints': data['maxTouchPoints'],
        'deviceMemoryGb': data['deviceMemory'],
      };
    };
