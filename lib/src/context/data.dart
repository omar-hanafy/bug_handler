/// The package metadata included in an app context report.
///
/// Use an empty build signature when the platform supplies none. The installer
/// store can be null.
typedef AppPackageData = ({
  String appName,
  String packageName,
  String version,
  String buildNumber,
  String buildSignature,
  String? installerStore,
});

/// Wi-Fi details visible to the caller under the current permissions.
///
/// Null and empty values are omitted from the report.
typedef WifiContextData = ({
  String? ssid,
  String? bssid,
  String? ipv4,
  String? ipv6,
});
