import 'dart:convert';

/// Incoming message sent by the DT-POS WebApp over the hooked WebSocket.
sealed class RelayRequest {
  const RelayRequest();

  static RelayRequest? tryParse(String rawJson) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;

    final type = decoded['type']?.toString().trim();
    if (type == 'SCAN_PRINTERS') {
      return const ScanPrintersRequest();
    }
    if (type == 'RAW_PRINT_BATCH') {
      final rawFrames = decoded['frames_base64'];
      final frames = <String>[];
      if (rawFrames is List) {
        for (final item in rawFrames) {
          if (item is String && item.isNotEmpty) {
            frames.add(item);
          }
        }
      }
      final portRaw = decoded['target_port'];
      final port = portRaw is int
          ? portRaw
          : int.tryParse(portRaw?.toString() ?? '') ?? 9100;

      return RawPrintBatchRequest(
        targetMac: (decoded['target_mac']?.toString() ?? '').trim(),
        targetIp: (decoded['target_ip']?.toString() ?? '').trim(),
        targetName: (decoded['target_name']?.toString() ?? '').trim(),
        targetPort: port > 0 && port <= 65535 ? port : 9100,
        protocol: (decoded['protocol']?.toString() ?? 'ESC_POS').trim(),
        framesBase64: frames,
      );
    }
    return null;
  }
}

class ScanPrintersRequest extends RelayRequest {
  const ScanPrintersRequest();
}

class RawPrintBatchRequest extends RelayRequest {
  const RawPrintBatchRequest({
    required this.targetMac,
    required this.targetIp,
    required this.targetName,
    required this.targetPort,
    required this.protocol,
    required this.framesBase64,
  });

  final String targetMac;
  final String targetIp;
  final String targetName;
  final int targetPort;
  final String protocol;
  final List<String> framesBase64;
}

class DiscoveredLanPrinter {
  const DiscoveredLanPrinter({
    required this.name,
    required this.ip,
    this.mac = '',
    this.port = 9100,
    this.transport = 'LAN',
    this.role = 'BILL',
  });

  final String name;
  final String ip;
  final String mac;
  final int port;
  final String transport;
  final String role;

  Map<String, dynamic> toJson() => {
        'name': name,
        'mac': mac,
        'ip': ip,
        'port': port,
        'transport': transport,
        'role': role,
      };
}

bool isValidIpv4(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return false;
  final parts = trimmed.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    final n = int.tryParse(part);
    if (n == null || n < 0 || n > 255) return false;
  }
  return true;
}
