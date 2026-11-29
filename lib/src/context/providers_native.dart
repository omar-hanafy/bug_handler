import 'package:battery_plus/battery_plus.dart';
import 'package:bug_handler/src/context/providers.dart' as portable;
import 'package:bug_handler/src/context/readers_native.dart' as native;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';

Future<List<String>> Function()? _interfaces(Connectivity? connectivity) =>
    connectivity == null
        ? null
        : () async => (await connectivity.checkConnectivity())
            .map((item) => item.name)
            .toList(growable: false);

/// Package metadata, connectivity and battery level for application diagnostics.
class AppContextProvider extends portable.AppContextProvider {
  /// Accepts native plugins and merges [additional] fields last.
  ///
  /// Use [AppContextProvider.withReaders] for cross-platform injection.
  AppContextProvider({
    PackageInfo? packageInfo,
    Battery? battery,
    Connectivity? connectivity,
    super.additional,
  }) : super.withReaders(
          readPackage: packageInfo == null
              ? null
              : () => native.packageData(packageInfo),
          readInterfaces: _interfaces(connectivity),
          readBatteryLevel: battery == null ? null : () => battery.batteryLevel,
        );

  /// Replaces individual platform reads on any target.
  ///
  /// Failed interface and battery reads yield an empty list and -1. A failed
  /// package or [additional] read yields an empty app context.
  AppContextProvider.withReaders(
      {super.readPackage,
      super.readInterfaces,
      super.readBatteryLevel,
      super.additional})
      : super.withReaders();
}

/// Device and OS diagnostics selected for the current platform.
class DeviceContextProvider extends portable.DeviceContextProvider {
  /// Accepts a native device-info plugin for collecting device diagnostics.
  ///
  /// Use [DeviceContextProvider.withReader] for cross-platform injection.
  DeviceContextProvider({DeviceInfoPlugin? deviceInfo})
      : super.withReader(native.deviceReader(deviceInfo));

  /// Uses [readDevice] to supply the complete device context on any platform.
  ///
  /// A failed read retains only the current platform name.
  DeviceContextProvider.withReader(super.readDevice) : super.withReader();
}

/// Active network interfaces and any available Wi-Fi details.
class NetworkContextProvider extends portable.NetworkContextProvider {
  /// Accepts native plugins for transport and permitted local Wi-Fi reads.
  ///
  /// Use [NetworkContextProvider.withReaders] for cross-platform injection.
  NetworkContextProvider({Connectivity? connectivity, NetworkInfo? info})
      : super.withReaders(
          readInterfaces: _interfaces(connectivity),
          readWifi: info == null ? null : () => native.readWifi(info),
        );

  /// Replaces individual platform reads on any target.
  ///
  /// [readWifi] runs only when [readInterfaces] includes `wifi`.
  NetworkContextProvider.withReaders({super.readInterfaces, super.readWifi})
      : super.withReaders();
}
