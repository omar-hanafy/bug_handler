import 'dart:async';

import 'package:battery_plus_platform_interface/battery_plus_platform_interface.dart';
import 'package:bug_handler/context/provider.dart';
import 'package:bug_handler/src/context/data.dart';
import 'package:bug_handler/src/context/readers_native.dart'
    if (dart.library.js_interop) 'package:bug_handler/src/context/readers_web.dart'
    as platform;
import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter/foundation.dart';

Future<List<String>> _interfaces() async =>
    (await ConnectivityPlatform.instance.checkConnectivity())
        .map((interface) => interface.name)
        .toList(growable: false);

Future<T> _readOr<T>(FutureOr<T> Function() read, T fallback) async {
  try {
    return await read();
  } catch (_) {
    return fallback;
  }
}

/// Package metadata, connectivity and battery level for application diagnostics.
class AppContextProvider extends ContextProvider with CachedContextProvider {
  /// Collects platform data and merges [additional] fields last.
  AppContextProvider({Map<String, dynamic> Function()? additional})
      : this.withReaders(additional: additional);

  /// Replaces individual platform reads on any target.
  ///
  /// Interfaces default to an empty list on failure and battery level to -1.
  /// A failed package or [additional] read yields an empty app context.
  AppContextProvider.withReaders({
    FutureOr<AppPackageData> Function()? readPackage,
    FutureOr<List<String>> Function()? readInterfaces,
    FutureOr<int> Function()? readBatteryLevel,
    Map<String, dynamic> Function()? additional,
  })  : _readPackage = readPackage ?? platform.readPackage,
        _readInterfaces = readInterfaces ?? _interfaces,
        _readBatteryLevel = readBatteryLevel ?? _batteryLevel,
        _additional = additional;

  final FutureOr<AppPackageData> Function() _readPackage;
  final FutureOr<List<String>> Function() _readInterfaces;
  final FutureOr<int> Function() _readBatteryLevel;
  final Map<String, dynamic> Function()? _additional;

  static Future<int> _batteryLevel() => BatteryPlatform.instance.batteryLevel;

  @override
  String get name => 'app';

  @override
  Duration get cacheDuration => const Duration(minutes: 2);

  @override
  Future<Map<String, dynamic>> collect() async {
    final pkg = await _readPackage();
    final interfaces = await _readOr(_readInterfaces, const <String>[]);
    final level = await _readOr(_readBatteryLevel, -1);
    return {
      'appName': pkg.appName,
      'packageName': pkg.packageName,
      'version': pkg.version,
      'buildNumber': pkg.buildNumber,
      'buildSignature': pkg.buildSignature,
      'installerStore': pkg.installerStore,
      'network': {'interfaces': interfaces},
      'battery': {'level': level},
      if (_additional != null) ..._additional(),
    };
  }
}

/// Device and OS diagnostics selected for the current platform.
class DeviceContextProvider extends ContextProvider with CachedContextProvider {
  /// Reads the current device or browser using its registered implementation.
  DeviceContextProvider() : this.withReader(platform.deviceReader());

  /// Uses [readDevice] to supply the complete device context on any platform.
  ///
  /// If the read fails, the report retains the current platform name.
  DeviceContextProvider.withReader(
    FutureOr<Map<String, Object?>> Function() readDevice,
  ) : _readDevice = readDevice;

  final FutureOr<Map<String, Object?>> Function() _readDevice;

  @override
  String get name => 'device';

  @override
  Duration get cacheDuration => const Duration(hours: 1);

  @override
  Future<Map<String, dynamic>> collect() async {
    try {
      return await _readDevice();
    } catch (_) {
      return {'platform': kIsWeb ? 'web' : defaultTargetPlatform.name};
    }
  }
}

/// Active network interfaces and any available Wi-Fi details.
class NetworkContextProvider extends ContextProvider
    with CachedContextProvider {
  /// Reads the current transport and any permitted Wi-Fi details.
  NetworkContextProvider() : this.withReaders();

  /// Replaces individual platform reads on any target.
  ///
  /// [readWifi] runs only when [readInterfaces] includes `wifi`.
  /// Browsers supply connectivity without SSID, BSSID or IP addresses.
  NetworkContextProvider.withReaders({
    FutureOr<List<String>> Function()? readInterfaces,
    FutureOr<WifiContextData?> Function()? readWifi,
  })  : _readInterfaces = readInterfaces ?? _interfaces,
        _readWifi = readWifi ?? platform.readWifi;

  final FutureOr<List<String>> Function() _readInterfaces;
  final FutureOr<WifiContextData?> Function() _readWifi;

  @override
  String get name => 'network';

  @override
  Duration get cacheDuration => const Duration(minutes: 1);

  @override
  Future<Map<String, dynamic>> collect() async {
    final interfaces = await _readOr(_readInterfaces, const <String>[]);
    final wifi =
        interfaces.contains('wifi') ? await _readOr(_readWifi, null) : null;
    final details = {
      if (wifi?.ssid?.isNotEmpty == true) 'ssid': wifi!.ssid,
      if (wifi?.bssid?.isNotEmpty == true) 'bssid': wifi!.bssid,
      if (wifi?.ipv4?.isNotEmpty == true) 'ipv4': wifi!.ipv4,
      if (wifi?.ipv6?.isNotEmpty == true) 'ipv6': wifi!.ipv6,
    };
    return {'interfaces': interfaces, if (details.isNotEmpty) 'wifi': details};
  }
}
