import 'package:bug_handler/src/context/data.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Adapts an existing native package snapshot to the portable read contract.
AppPackageData packageData(PackageInfo value) => (
      appName: value.appName,
      packageName: value.packageName,
      version: value.version,
      buildNumber: value.buildNumber,
      buildSignature: value.buildSignature,
      installerStore: value.installerStore,
    );

/// Reads native package metadata using the plugin's cached snapshot.
Future<AppPackageData> readPackage() async =>
    packageData(await PackageInfo.fromPlatform());

/// Queries permitted local Wi-Fi details.
Future<WifiContextData> readWifi([NetworkInfo? info]) async {
  final network = info ?? NetworkInfo();
  return (
    ssid: await network.getWifiName(),
    bssid: await network.getWifiBSSID(),
    ipv4: await network.getWifiIP(),
    ipv6: await network.getWifiIPv6(),
  );
}

/// Creates a reader that shares the same native plugin across collections.
Future<Map<String, Object?>> Function() deviceReader(
    [DeviceInfoPlugin? device]) {
  final plugin = device ?? DeviceInfoPlugin();
  return () async {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        final a = await plugin.androidInfo;
        return {
          'platform': 'android',
          'brand': a.brand,
          'manufacturer': a.manufacturer,
          'model': a.model,
          'device': a.device,
          'product': a.product,
          'hardware': a.hardware,
          'isPhysicalDevice': a.isPhysicalDevice,
          'id': a.id,
          'board': a.board,
          'bootloader': a.bootloader,
          'display': a.display,
          'fingerprint': a.fingerprint,
          'tags': a.tags,
          'type': a.type,
          'version': {
            'release': a.version.release,
            'sdkInt': a.version.sdkInt,
            'codename': a.version.codename,
            'baseOS': a.version.baseOS,
            'incremental': a.version.incremental,
            'securityPatch': a.version.securityPatch,
            'previewSdkInt': a.version.previewSdkInt,
          },
        };
      case TargetPlatform.iOS:
        final i = await plugin.iosInfo;
        return {
          'platform': 'ios',
          'name': i.name,
          'systemName': i.systemName,
          'systemVersion': i.systemVersion,
          'model': i.model,
          'localizedModel': i.localizedModel,
          'identifierForVendor': '${i.identifierForVendor}',
          'isPhysicalDevice': i.isPhysicalDevice,
          'utsname': {
            'sysname': i.utsname.sysname,
            'nodename': i.utsname.nodename,
            'release': i.utsname.release,
            'version': i.utsname.version,
            'machine': i.utsname.machine,
          },
        };
      case TargetPlatform.macOS:
        final m = await plugin.macOsInfo;
        return {
          'platform': 'macos',
          'computerName': m.computerName,
          'model': m.model,
          'kernelVersion': m.kernelVersion,
          'osRelease': m.osRelease,
          'arch': m.arch,
          'activeCPUs': m.activeCPUs,
          'memorySize': m.memorySize,
          'hostName': m.hostName,
          'systemGUID': m.systemGUID,
          'majorVersion': m.majorVersion,
          'minorVersion': m.minorVersion,
          'patchVersion': m.patchVersion,
        };
      case TargetPlatform.windows:
        final w = await plugin.windowsInfo;
        return {
          'platform': 'windows',
          'computerName': w.computerName,
          'numberOfCores': w.numberOfCores,
          'systemMemoryInMegabytes': w.systemMemoryInMegabytes,
          'userName': w.userName,
          'buildLab': w.buildLab,
          'buildLabEx': w.buildLabEx,
          'displayVersion': w.displayVersion,
          'productName': w.productName,
          'releaseId': w.releaseId,
          'majorVersion': w.majorVersion,
          'minorVersion': w.minorVersion,
          'buildNumber': w.buildNumber,
        };
      case TargetPlatform.linux:
        final l = await plugin.linuxInfo;
        return {
          'platform': 'linux',
          'name': l.name,
          'version': l.version,
          'id': l.id,
          'idLike': l.idLike,
          'versionCodename': l.versionCodename,
          'versionId': l.versionId,
          'prettyName': l.prettyName,
          'variant': l.variant,
          'variantId': l.variantId,
          'machineId': l.machineId,
        };
      case TargetPlatform.fuchsia:
        final f = await plugin.deviceInfo;
        return {
          'platform': 'fuchsia',
          'data': f.data,
        };
    }
  };
}
