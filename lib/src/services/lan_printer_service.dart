import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/printer_protocol.dart';

class PrintDispatchOutcome {
  const PrintDispatchOutcome({
    required this.ok,
    this.resolvedBy,
    this.resolvedIp,
    this.error,
  });

  final bool ok;
  final String? resolvedBy;
  final String? resolvedIp;
  final String? error;

  Map<String, dynamic> toAckJson() => {
        'ok': ok,
        if (resolvedBy != null) 'resolved_by': resolvedBy,
        if (resolvedIp != null) 'resolved_ip': resolvedIp,
        if (error != null) 'error': error,
      };
}

class LanPrinterService {
  static const Duration _scanConnectTimeout = Duration(milliseconds: 320);
  static const Duration _printConnectTimeout = Duration(milliseconds: 1200);
  static const int _scanBatchSize = 90;

  /// Returns the most likely local Wi-Fi/LAN IPv4 address (preferring RFC1918 192.168/10/172.16-31).
  Future<String?> getLocalIpv4Address() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );

      String? fallbackIp;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!isValidIpv4(ip)) continue;
          if (_isPrivateLanIpv4(ip)) {
            if (ip.startsWith('192.168.')) return ip;
            fallbackIp ??= ip;
          }
          fallbackIp ??= ip;
        }
      }
      return fallbackIp;
    } catch (_) {
      return null;
    }
  }

  /// Scans the phone's current /24 LAN subnet for thermal printers listening on TCP port 9100.
  /// Designed to finish well under printBridge.ts's 2200ms timeout.
  Future<List<DiscoveredLanPrinter>> scanSubnet9100({
    String? overrideLocalIp,
    int port = 9100,
  }) async {
    final localIp = overrideLocalIp ?? await getLocalIpv4Address();
    if (localIp == null) return const [];

    final parts = localIp.split('.');
    if (parts.length != 4) return const [];
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';

    final candidates = <String>[
      for (var i = 1; i <= 254; i++)
        if ('$prefix.$i' != localIp) '$prefix.$i',
    ];

    final found = <DiscoveredLanPrinter>[];
    for (var offset = 0; offset < candidates.length; offset += _scanBatchSize) {
      final end = (offset + _scanBatchSize).clamp(0, candidates.length);
      final batch = candidates.sublist(offset, end);

      final results = await Future.wait(
        batch.map((ip) => _probeTcpPort(ip, port)),
      );
      for (final ip in results) {
        if (ip != null) {
          found.add(
            DiscoveredLanPrinter(
              name: 'LAN Printer ($ip)',
              ip: ip,
              port: port,
              transport: 'LAN',
              role: 'BILL',
            ),
          );
        }
      }
    }

    found.sort((a, b) => _ipv4SortKey(a.ip).compareTo(_ipv4SortKey(b.ip)));
    return found;
  }

  /// Decodes Base64 ESC/POS or TSPL frames and sends them directly over TCP to [targetIp]:[port].
  Future<PrintDispatchOutcome> sendRawBatch({
    required RawPrintBatchRequest request,
    String? fallbackBillIp,
    String? fallbackLabelIp,
  }) async {
    if (request.framesBase64.isEmpty) {
      return const PrintDispatchOutcome(
        ok: false,
        error: 'Không có dữ liệu lệnh in để gửi tới máy in.',
      );
    }

    var targetIp = request.targetIp.trim();
    var resolvedBy = 'IP';

    if (!isValidIpv4(targetIp)) {
      final isLabel = request.protocol.toUpperCase() == 'TSPL' ||
          request.protocol.toUpperCase() == 'CPCL';
      final fallback = (isLabel ? fallbackLabelIp : fallbackBillIp)?.trim() ?? '';
      if (isValidIpv4(fallback)) {
        targetIp = fallback;
        resolvedBy = 'IP';
      } else {
        final macHint = request.targetMac.isNotEmpty
            ? ' (MAC ${request.targetMac})'
            : '';
        return PrintDispatchOutcome(
          ok: false,
          error:
              'Máy in$macHint chưa có địa chỉ IP LAN. Trên iPhone/Android cần nhập IP (ví dụ 192.168.0.120) trong Máy In -> Sửa mạng hoặc Cài đặt App.',
        );
      }
    }

    final decodedFrames = <List<int>>[];
    try {
      for (final b64 in request.framesBase64) {
        decodedFrames.add(base64Decode(b64));
      }
    } catch (_) {
      return const PrintDispatchOutcome(
        ok: false,
        error: 'Dữ liệu lệnh in Base64 không hợp lệ.',
      );
    }

    Socket? socket;
    try {
      socket = await Socket.connect(
        targetIp,
        request.targetPort,
        timeout: _printConnectTimeout,
      );
      socket.setOption(SocketOption.tcpNoDelay, true);

      for (var i = 0; i < decodedFrames.length; i++) {
        socket.add(decodedFrames[i]);
        if (i + 1 < decodedFrames.length) {
          await socket.flush();
          await Future<void>.delayed(const Duration(milliseconds: 35));
        }
      }
      await socket.flush();
      await socket.close();

      return PrintDispatchOutcome(
        ok: true,
        resolvedBy: resolvedBy,
        resolvedIp: targetIp,
      );
    } on SocketException catch (e) {
      return PrintDispatchOutcome(
        ok: false,
        error:
            'Không kết nối được $targetIp:${request.targetPort} (${e.message}). Kiểm tra máy in đã bật, chung Wi-Fi và đã cấp quyền Mạng cục bộ.',
      );
    } on TimeoutException {
      return PrintDispatchOutcome(
        ok: false,
        error:
            'Hết thời gian kết nối tới $targetIp:${request.targetPort}. Kiểm tra lại IP máy in trong LAN.',
      );
    } catch (e) {
      return PrintDispatchOutcome(
        ok: false,
        error: 'Lỗi gửi lệnh in tới $targetIp:${request.targetPort}: $e',
      );
    } finally {
      socket?.destroy();
    }
  }

  /// Sends a harmless TCP handshake test to verify printer reachability without printing paper.
  Future<bool> testReachable(String ip, {int port = 9100}) async {
    if (!isValidIpv4(ip)) return false;
    final found = await _probeTcpPort(ip.trim(), port);
    return found != null;
  }

  Future<String?> _probeTcpPort(String ip, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(ip, port, timeout: _scanConnectTimeout);
      return ip;
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }

  static bool _isPrivateLanIpv4(String ip) {
    if (ip.startsWith('192.168.') || ip.startsWith('10.')) return true;
    final parts = ip.split('.');
    if (parts.length == 4 && parts[0] == '172') {
      final second = int.tryParse(parts[1]) ?? -1;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  static int _ipv4SortKey(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return 0;
    return (int.parse(parts[0]) << 24) |
        (int.parse(parts[1]) << 16) |
        (int.parse(parts[2]) << 8) |
        int.parse(parts[3]);
  }
}
