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
  String toString() => 'LanEndpoint(primary: $primary, secondary: $secondary)';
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

  /// Clean, human-readable fallback for a platform whose hostname is unusable.
  static String fallbackDeviceName(String platform) {
    switch (platform.toLowerCase()) {
      case 'android':
        return 'Android Device';
      case 'windows':
        return 'Windows PC';
      case 'ios':
        return 'iPhone / iPad';
      case 'macos':
        return 'Mac';
      case 'linux':
        return 'Linux PC';
      default:
        return 'SnapSort Device';
    }
  }

  /// Normalizes a raw hostname into something worth showing in pairing UI.
  ///
  /// Android frequently reports `localhost`, an empty string, or a loopback
  /// address; advertising that would make the QR payload look broken. The same
  /// applies to desktop machines with an unconfigured hostname.
  static String deviceNameFrom({
    required String? rawHostname,
    required String platform,
  }) {
    final host = (rawHostname ?? '').trim();
    final lower = host.toLowerCase();
    final unusable = host.isEmpty ||
        lower == 'localhost' ||
        lower == 'localhost.localdomain' ||
        lower == '127.0.0.1' ||
        lower == '::1' ||
        lower == '0.0.0.0';
    if (!unusable) return host;
    return fallbackDeviceName(platform);
  }

  static String get deviceName {
    String? host;
    try {
      host = Platform.localHostname;
    } catch (_) {
      // Platform.localHostname can throw on restricted platforms.
    }
    return deviceNameFrom(rawHostname: host, platform: platformName);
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

    return resolveLanAdapters(
      adapters.map(
        (adapter) => LanAdapterInfo(
          adapter.name,
          adapter.addresses
              .where((address) => address.type == InternetAddressType.IPv4)
              .map((address) => address.address)
              .toList(growable: false),
        ),
      ),
    );
  }

  /// Pure, testable adapter selection used by [resolveLanEndpoint].
  ///
  /// Wi-Fi/hotspot adapters (`wlan*`, `ap*`, `swlan*`) always outrank mobile
  /// cellular (`rmnet*`, `ccmni*`, `pdp*`, `wwan*`) and VPN/tunnel (`tun*`,
  /// `tap*`) interfaces, which can expose a private address but are not on the
  /// same network as the phone scanning the QR code.
  static LanEndpoint resolveLanAdapters(Iterable<LanAdapterInfo> adapters) {
    final candidates = <_LanCandidate>[];
    final seen = <String>{};

    for (final adapter in adapters) {
      for (final raw in adapter.addresses) {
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

    // Physical Wi-Fi / hotspot interfaces are the common pairing path and
    // must always win over cellular/VPN adapters.
    final isWifiOrHotspot = name.contains('wlan') ||
        name.contains('wifi') ||
        name.contains('wi-fi') ||
        name.contains('ap0') ||
        name.contains('swlan') ||
        name.contains('hotspot') ||
        name == 'en0' ||
        name.startsWith('wl');
    if (isWifiOrHotspot) {
      score += 40;
    }

    // Android cellular interfaces can expose 10.x/172.x private addresses but
    // are never reachable from another device over the local hotspot link.
    final isCellular = name.startsWith('rmnet') ||
        name.startsWith('ccmni') ||
        name.startsWith('pdp') ||
        name.startsWith('wwan') ||
        name.contains('cell') ||
        name.contains('mobile');
    if (isCellular) {
      score -= 200;
    }

    // VPN/tunnel interfaces are similarly unusable for direct LAN pairing.
    final isTunnel = name.startsWith('tun') ||
        name.startsWith('tap') ||
        name.contains('tailscale') ||
        name.contains('zerotier') ||
        name.contains('wireguard') ||
        name.contains('vpn');
    if (isTunnel) {
      score -= 200;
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

/// Lightweight, injectable view of a network adapter for LAN ranking tests.
class LanAdapterInfo {
  const LanAdapterInfo(this.name, this.addresses);

  final String name;
  final List<String> addresses;
}

class _LanCandidate {
  const _LanCandidate({required this.address, required this.score});
  final String address;
  final int score;
}
