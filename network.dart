/// Local IP detection and optional UDP discovery.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Declaration order is priority order.
enum LinkType {
  usb('USB'),
  hotspot('Hotspot'),
  wifi('Wi-Fi'),
  ethernet('Ethernet'),
  other('Other');

  const LinkType(this.label);
  final String label;
}

class LocalAddress {
  const LocalAddress(this.ip, this.interfaceName, this.type);
  final String ip;
  final String interfaceName;
  final LinkType type;
}

class NetworkScanner {
  Set<String> _windowsUsb = {};
  DateTime? _windowsUsbChecked;

  Future<List<LocalAddress>> scan() async {
    if (Platform.isWindows) await _findWindowsUsbAdapters();
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    final result = <LocalAddress>[
      for (final nic in interfaces)
        for (final address in nic.addresses)
          if (!address.address.startsWith('169.254.'))
            LocalAddress(
              address.address,
              nic.name,
              _classify(nic.name, address.address),
            ),
    ];
    result.sort((a, b) => a.type.index.compareTo(b.type.index));
    return result;
  }

  /// Windows calls a tethered phone "Ethernet 3", so the name alone is not
  /// enough. The adapter description reveals RNDIS/NCM devices.
  Future<void> _findWindowsUsbAdapters() async {
    final last = _windowsUsbChecked;
    if (last != null && DateTime.now().difference(last).inSeconds < 20) return;
    _windowsUsbChecked = DateTime.now();
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"Get-NetAdapter | Where-Object { $_.InterfaceDescription -match "
            r"'Remote NDIS|UsbNcm|NCM' } | ForEach-Object { $_.Name }",
      ]).timeout(const Duration(seconds: 8));
      _windowsUsb = LineSplitter.split(result.stdout.toString())
          .map((line) => line.trim().toLowerCase())
          .where((line) => line.isNotEmpty)
          .toSet();
    } catch (_) {
      // PowerShell blocked or slow: fall back to name-based detection.
    }
  }

  LinkType _classify(String name, String ip) {
    final n = name.toLowerCase();

    const virtualPrefixes = ['tun', 'tap', 'rmnet', 'ccmni', 'dummy', 'v4-'];
    const virtualWords = [
      'vethernet', 'virtualbox', 'vmware', 'vpn', 'docker', 'wsl', 'bluetooth',
    ];
    if (virtualPrefixes.any(n.startsWith) || virtualWords.any(n.contains)) {
      return LinkType.other;
    }

    if (_windowsUsb.contains(n) ||
        n.contains('rndis') ||
        n.contains('usb') ||
        n.startsWith('ncm')) {
      return LinkType.usb;
    }

    if (Platform.isAndroid) {
      if (n.startsWith('ap') ||
          n.startsWith('swlan') ||
          n.startsWith('softap')) {
        return LinkType.hotspot;
      }
      if (n.startsWith('wlan')) {
        // Many phones host the hotspot on wlanN and take the .1 address.
        return ip.endsWith('.1') || ip.startsWith('192.168.43.')
            ? LinkType.hotspot
            : LinkType.wifi;
      }
    }

    // Windows Mobile Hotspot, or a laptop joined to a classic Android one.
    if (n.startsWith('local area connection*') ||
        ip.startsWith('192.168.137.') ||
        ip.startsWith('192.168.43.')) {
      return LinkType.hotspot;
    }
    if (n.contains('wi-fi') || n.contains('wlan') || n.contains('wireless')) {
      return LinkType.wifi;
    }
    if (n.startsWith('eth')) return LinkType.ethernet;
    return LinkType.other;
  }
}

/// UDP discovery on port 8081. Best effort; manual IP entry always works.
class Discovery {
  static const port = 8081;
  static const _probe = 'LOSSLESS_DISCOVER_V1';
  static const _reply = 'LOSSLESS_HERE_V1|';

  RawDatagramSocket? _socket;

  Future<void> startResponding(String deviceName) async {
    stopResponding();
    final socket =
        await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
    _socket = socket;
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive();
      if (packet == null) return;
      if (utf8.decode(packet.data, allowMalformed: true) != _probe) return;
      socket.send(
          utf8.encode('$_reply$deviceName'), packet.address, packet.port);
    }, onError: (_) {});
  }

  void stopResponding() {
    _socket?.close();
    _socket = null;
  }

  /// Returns IP -> device name for every receiver that answers within 2 s.
  Future<Map<String, String>> find(List<String> localIps) async {
    final found = <String, String>{};
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive();
      if (packet == null) return;
      final text = utf8.decode(packet.data, allowMalformed: true);
      final ip = packet.address.address;
      if (text.startsWith(_reply) && !localIps.contains(ip)) {
        found[ip] = text.substring(_reply.length);
      }
    }, onError: (_) {});

    // Global broadcast plus each subnet (assumes /24) for multi-NIC PCs.
    final targets = <String>{
      '255.255.255.255',
      for (final ip in localIps)
        '${ip.substring(0, ip.lastIndexOf('.'))}.255',
    };
    for (final target in targets) {
      try {
        socket.send(utf8.encode(_probe), InternetAddress(target), port);
      } catch (_) {}
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    socket.close();
    return found;
  }
}
