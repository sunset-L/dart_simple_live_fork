import 'dart:convert';
import 'dart:io';

bool isPrivateIPv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final bytes = address.rawAddress;
  return bytes[0] == 10 ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 192 && bytes[1] == 168);
}

final _virtualInterface = RegExp(
  r'virtual|vmware|vbox|hyper-v|vethernet|wsl|docker|vpn|wireguard|tailscale|'
  r'zerotier|loopback|pseudo|tunnel|tap-windows|tun[0-9 ]|^tun$|^tap[0-9]*$|'
  r'^utun|^veth|^virbr|^vnet|^br[0-9-]',
  caseSensitive: false,
);
DateTime? _updated;
Future<List<String>>? _pending;
List<String> _cached = const [];

/// Physical LAN addresses for presentation, ordered like the Windows launcher.
Future<List<String>> localLanAddresses() async {
  final addresses = await _cachedLanAddresses();
  final current = <String>{
    for (final interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    ))
      for (final address in interface.addresses) address.address,
  };
  return addresses.where(current.contains).toList();
}

Future<List<String>> _cachedLanAddresses() {
  final updated = _updated;
  if (updated != null &&
      DateTime.now().difference(updated) < const Duration(seconds: 15)) {
    return Future.value(_cached);
  }
  return _pending ??= _readLanAddresses()
      .then((addresses) {
        _cached = List.unmodifiable(addresses);
        _updated = DateTime.now();
        return _cached;
      })
      .whenComplete(() => _pending = null);
}

Future<List<String>> _readLanAddresses() async {
  if (Platform.isWindows) return _windowsAddresses();
  final addresses = <String>{};
  for (final interface in await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  )) {
    if (_virtualInterface.hasMatch(interface.name)) continue;
    for (final address in interface.addresses) {
      if (isPrivateIPv4(address)) addresses.add(address.address);
    }
  }
  return addresses.toList()..sort((left, right) {
    final leftPriority = left.startsWith('192.168.') ? 0 : 1;
    final rightPriority = right.startsWith('192.168.') ? 0 : 1;
    final priority = leftPriority.compareTo(rightPriority);
    return priority != 0 ? priority : left.compareTo(right);
  });
}

Future<List<String>> _windowsAddresses() async {
  // Dart's interface API has no description, adapter type or default gateway.
  // Read those fields from Windows' built-in .NET API without installing tools.
  const script = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$virtual = 'virtual|vmware|vbox|hyper-v|vethernet|wsl|docker|vpn|wireguard|tailscale|zerotier|loopback|pseudo|tunnel|tap-windows|tun[0-9 ]'
$types = @('Ethernet', 'Wireless80211', 'GigabitEthernet', 'FastEthernetFx', 'FastEthernetT')
$candidates = foreach ($adapter in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($adapter.OperationalStatus -ne 'Up' -or $types -notcontains $adapter.NetworkInterfaceType.ToString() -or
        ($adapter.Name + ' ' + $adapter.Description) -match $virtual) { continue }
    $properties = $adapter.GetIPProperties()
    $gateway = @($properties.GatewayAddresses | Where-Object {
        $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0'
    }).Count -gt 0
    foreach ($entry in $properties.UnicastAddresses) {
        if ($entry.Address.AddressFamily -ne 'InterNetwork' -or $entry.DuplicateAddressDetectionState -ne 'Preferred') { continue }
        $bytes = $entry.Address.GetAddressBytes()
        if ($bytes[0] -ne 10 -and -not ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -and
            -not ($bytes[0] -eq 192 -and $bytes[1] -eq 168)) { continue }
        $priority = $(if ($gateway) { 0 } else { 10 }) + $(if ($bytes[0] -eq 192) { 0 } else { 1 })
        [pscustomobject]@{ address = $entry.Address.ToString(); priority = $priority }
    }
}
$addresses = @($candidates | Sort-Object priority,address | Select-Object -ExpandProperty address -Unique)
ConvertTo-Json -InputObject $addresses -Compress
''';
  final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final process = await Process.start(
    '$systemRoot/System32/WindowsPowerShell/v1.0/powershell.exe',
    [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-Command',
      script,
    ],
  );
  final output = utf8.decodeStream(process.stdout);
  final errors = process.stderr.drain<void>();
  try {
    final code = await process.exitCode.timeout(const Duration(seconds: 10));
    await errors;
    if (code != 0) throw const HttpException('无法读取局域网网卡信息，请检查系统权限');
    final decoded = jsonDecode(await output);
    if (decoded is! List) throw const FormatException('局域网网卡信息格式无效');
    return decoded.whereType<String>().where((value) {
      final address = InternetAddress.tryParse(value);
      return address != null && isPrivateIPv4(address);
    }).toList();
  } catch (_) {
    process.kill();
    rethrow;
  }
}
