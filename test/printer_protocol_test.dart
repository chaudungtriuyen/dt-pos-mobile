import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dt_pos_mobile/src/bridge/websocket_hook_js.dart';
import 'package:dt_pos_mobile/src/models/printer_protocol.dart';
import 'package:dt_pos_mobile/src/services/lan_printer_service.dart';

void main() {
  group('RelayRequest parsing', () {
    test('parses SCAN_PRINTERS', () {
      final req = RelayRequest.tryParse(jsonEncode({'type': 'SCAN_PRINTERS'}));
      expect(req, isA<ScanPrintersRequest>());
    });

    test('parses RAW_PRINT_BATCH matching printBridge.ts schema', () {
      final payload = base64Encode(utf8.encode('SIZE 40 mm, 30 mm\r\nPRINT 1,1\r\n'));
      final req = RelayRequest.tryParse(jsonEncode({
        'type': 'RAW_PRINT_BATCH',
        'resolution_order': ['MAC', 'IP', 'NAME'],
        'target_mac': '00:F3:9D:AB:95:BC',
        'target_ip': '192.168.0.120',
        'target_name': 'XP-365B',
        'target_port': 9100,
        'protocol': 'TSPL',
        'frames_base64': [payload],
      }));

      expect(req, isA<RawPrintBatchRequest>());
      final batch = req! as RawPrintBatchRequest;
      expect(batch.targetMac, '00:F3:9D:AB:95:BC');
      expect(batch.targetIp, '192.168.0.120');
      expect(batch.targetPort, 9100);
      expect(batch.protocol, 'TSPL');
      expect(batch.framesBase64, [payload]);
    });

    test('ignores invalid JSON and unknown message types', () {
      expect(RelayRequest.tryParse('not-json'), isNull);
      expect(RelayRequest.tryParse(jsonEncode({'type': 'PING'})), isNull);
    });
  });

  group('LanPrinterService TCP delivery', () {
    test('delivers raw ESC/POS and TSPL frames over TCP socket', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final received = <int>[];
      final done = Completer<void>();

      server.listen((client) {
        client.listen(
          received.addAll,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        );
      });

      final service = LanPrinterService();
      final frame1 = utf8.encode('SIZE 40 mm, 30 mm\r\nCLS\r\n');
      final frame2 = utf8.encode('PRINT 1,1\r\n');
      final req = RawPrintBatchRequest(
        targetMac: '00:F3:9D:AB:95:BC',
        targetIp: '127.0.0.1',
        targetName: 'XP-365B',
        targetPort: server.port,
        protocol: 'TSPL',
        framesBase64: [base64Encode(frame1), base64Encode(frame2)],
      );

      final outcome = await service.sendRawBatch(request: req);
      await done.future.timeout(const Duration(seconds: 2));
      await server.close();

      expect(outcome.ok, isTrue);
      expect(outcome.resolvedBy, 'IP');
      expect(outcome.resolvedIp, '127.0.0.1');
      expect(received, [...frame1, ...frame2]);
    });

    test('uses fallback label IP when target_ip is empty', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final received = <int>[];
      final done = Completer<void>();

      server.listen((client) {
        client.listen(
          received.addAll,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        );
      });

      final service = LanPrinterService();
      final frame = utf8.encode('PRINT 1,1\r\n');
      final req = RawPrintBatchRequest(
        targetMac: '00:F3:9D:AB:95:BC',
        targetIp: '',
        targetName: 'XP-365B',
        targetPort: server.port,
        protocol: 'TSPL',
        framesBase64: [base64Encode(frame)],
      );

      final outcome = await service.sendRawBatch(
        request: req,
        fallbackLabelIp: '127.0.0.1',
      );
      await done.future.timeout(const Duration(seconds: 2));
      await server.close();

      expect(outcome.ok, isTrue);
      expect(outcome.resolvedIp, '127.0.0.1');
      expect(received, frame);
    });

    test('returns clear error when both target_ip and fallback IP are missing', () async {
      final service = LanPrinterService();
      final req = RawPrintBatchRequest(
        targetMac: '00:F3:9D:AB:95:BC',
        targetIp: '',
        targetName: 'XP-365B',
        targetPort: 9100,
        protocol: 'TSPL',
        framesBase64: [base64Encode([0x1b, 0x40])],
      );

      final outcome = await service.sendRawBatch(request: req);
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('00:F3:9D:AB:95:BC'));
    });
  });

  group('WebSocket hook script', () {
    test('contains idempotent guard, relay URL filter, and bridge delivery hook', () {
      final script = buildWebSocketHookScript();
      expect(script, contains('__dtPosBridgeInstalled'));
      expect(script, contains('DtPosPrintBridge.postMessage'));
      expect(script, contains('__dtPosBridgeDeliver'));
      expect(script, contains('9191'));
    });
  });
}
