// Platform helpers and RFC1918 LAN address discovery used by QR sync.
//
// The host binds its HTTP server to every IPv4 interface, but the QR payload
// should advertise the address a phone on the same Wi-Fi/hotspot can reach.
// Physical Wi-Fi/hotspot adapters therefore outrank WSL/Hyper-V/VirtualBox
// virtual switches that also expose private addresses.

import 'dart:io';

/// Chosen LAN address plus any secondary addresses for the Host UI fallback.
class LanEndpoint {
  const LanEndpoint({
    required this.primary,
    this.secondary = const [],
  });

  static const LanEndpoint empty = LanEndpoint(primary: '');

  /// Highest-ranked private IPv4 address, or an empty string when offline.
  final String primary;

  /// Other usable private addresses, ordered by preference.
  final List<String> secondary;

  bool get hasAddress => primary.isNotEmpty;

  /// Address shown in the UI when no LAN interface is available.
  String get displayAddress => primary.isEmpty ? '127.0.0.1' : primary;

  List<String> get all => [if (primary.isNotEmpty) primary, ...secondary];

  @override
  String toString() =>
      'LanEndpoint(primary: $primary, secondary: $secondary)';
}

class PlatformUtils {
  PlatformUtils._();

  static String get platformName {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return 'unknown';
  }

  static String get deviceName {
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {
      // Platform.localHostname can throw on restricted platforms.
    }
    switch (platformName) {
      case 'android':
        return 'Android Device';
      case 'windows':
        return 'Windows-PC';
      default:
        return 'SnapSort Device';
    }
  }

  /// True for the three RFC1918 IPv4 ranges (10/8, 172.16/12, 192.168/16).
  static bool isPrivateIpv4(String address) {
    final octets = _octets(address);
    if (octets == null) return false;
    final a = octets[0];
    final b = octets[1];
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  /// Returns private IPv4 addresses with the best LAN candidate first.
  static Future<LanEndpoint> resolveLanEndpoint({
    List<NetworkInterface>? interfaces,
  }) async {
    final List<NetworkInterface> adapters;
    try {
      adapters = interfaces ??
          await NetworkInterface.list(
            type: InternetAddressType.IPv4,
            includeLoopback: false,
          );
    } catch (_) {
      return LanEndpoint.empty;
    }

    final candidates = <_LanCandidate>[];
    final seen = <String>{};

    for (final adapter in adapters) {
      for (final address in adapter.addresses) {
        if (address.type != InternetAddressType.IPv4) continue;
        final raw = address.address;
        if (!isPrivateIpv4(raw)) continue;
        if (!seen.add(raw)) continue;
        candidates.add(
          _LanCandidate(
            address: raw,
            score: _scoreAddress(adapter.name, raw),
          ),
        );
      }
    }

    candidates.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.address.compareTo(b.address);
    });

    if (candidates.isEmpty) return LanEndpoint.empty;
    return LanEndpoint(
      primary: candidates.first.address,
      secondary:
          candidates.skip(1).map((candidate) => candidate.address).toList(),
    );
  }

  /// Backwards-compatible helper returning just the primary address.
  static Future<String> resolveLanAddress() async {
    final endpoint = await resolveLanEndpoint();
    return endpoint.primary;
  }

  static int _scoreAddress(String interfaceName, String address) {
    final name = interfaceName.toLowerCase();
    var score = 0;

    final octets = _octets(address)!;
    if (octets[0] == 192 && octets[1] == 168) {
      score += 100;
    } else if (octets[0] == 10) {
      score += 90;
    } else if (octets[0] == 172) {
      score += 50;
    }

    // Physical Wi-Fi / hotspot interfaces are the common pairing path.
    if (name.contains('wlan') ||
        name.contains('wifi') ||
        name.contains('wi-fi') ||
        name.contains('ap0') ||
        name.contains('swlan') ||
        name.contains('hotspot') ||
        name == 'en0' ||
        name.startsWith('wl')) {
      score += 40;
    }

    // Virtual adapters often expose 172.x addresses and are usually not
    // reachable from the other device, so demote them when a real adapter
    // is available.
    if (name.contains('vbox') ||
        name.contains('vmnet') ||
        name.contains('virtual') ||
        name.contains('vethernet') ||
        name.contains('hyper-v') ||
        name.contains('wsl') ||
        name.contains('docker') ||
        name.contains('virbr') ||
        name.contains('br-') ||
        name.contains('tun') ||
        name.contains('tap') ||
        name.contains('tailscale') ||
        name.contains('zerotier') ||
        name.contains('loopback')) {
      score -= 80;
    }

    return score;
  }

  static List<int>? _octets(String address) {
    final parts = address.split('.');
    if (parts.length != 4) return null;
    final result = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      result.add(value);
    }
    return result;
  }
}

class _LanCandidate {
  const _LanCandidate({required this.address, required this.score});
  final String address;
  final int score;
}
