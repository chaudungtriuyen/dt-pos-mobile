import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../bridge/websocket_hook_js.dart';
import '../models/printer_protocol.dart';
import '../services/lan_printer_service.dart';

const String kDefaultWebAppUrl = 'https://dt-pos-demo.ai.studio/';
const String _kPrefWebAppUrl = 'dtpos_webapp_url';
const String _kPrefFallbackBillIp = 'dtpos_fallback_bill_ip';
const String _kPrefFallbackLabelIp = 'dtpos_fallback_label_ip';

class PosWebViewScreen extends StatefulWidget {
  const PosWebViewScreen({super.key});

  @override
  State<PosWebViewScreen> createState() => _PosWebViewScreenState();
}

class _PosWebViewScreenState extends State<PosWebViewScreen> {
  final LanPrinterService _printerService = LanPrinterService();

  WebViewController? _controller;
  String _webAppUrl = kDefaultWebAppUrl;
  String _fallbackBillIp = '';
  String _fallbackLabelIp = '';
  String? _localIp;
  String _statusText = 'Sẵn sàng in LAN 9100';
  bool _statusIsError = false;
  bool _isLoading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_kPrefWebAppUrl)?.trim();
    final url = (savedUrl != null && savedUrl.startsWith('http'))
        ? savedUrl
        : kDefaultWebAppUrl;
    final billIp = prefs.getString(_kPrefFallbackBillIp) ?? '';
    final labelIp = prefs.getString(_kPrefFallbackLabelIp) ?? '';
    final localIp = await _printerService.getLocalIpv4Address();

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFF4F6F9))
      ..addJavaScriptChannel(
        'DtPosPrintBridge',
        onMessageReceived: _handleBridgeMessage,
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _isLoading = true;
              _loadError = null;
            });
            _injectHook();
          },
          onPageFinished: (_) {
            if (!mounted) return;
            _injectHook();
            setState(() => _isLoading = false);
          },
          onWebResourceError: (err) {
            if (!mounted || err.isForMainFrame != true) return;
            setState(() {
              _isLoading = false;
              _loadError = '${err.description} (code ${err.errorCode})';
            });
          },
          onNavigationRequest: (req) {
            if (req.url.startsWith('rawbt:')) {
              _setStatus(
                'Hãy bấm "Gửi qua Local Relay" để in trực tiếp LAN 9100.',
                isError: false,
              );
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      );

    await _registerJsDialogs(controller);
    await controller.loadRequest(Uri.parse(url));

    if (!mounted) return;
    setState(() {
      _controller = controller;
      _webAppUrl = url;
      _fallbackBillIp = billIp;
      _fallbackLabelIp = labelIp;
      _localIp = localIp;
      _statusText = localIp != null
          ? 'Wi-Fi: $localIp · In LAN 9100'
          : 'Chưa thấy Wi-Fi LAN';
    });
  }

  Future<void> _registerJsDialogs(WebViewController controller) async {
    await controller.setOnJavaScriptAlertDialog((request) async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('DT-POS'),
          content: Text(request.message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    });

    await controller.setOnJavaScriptConfirmDialog((request) async {
      if (!mounted) return false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Xác nhận'),
          content: Text(request.message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Đồng ý'),
            ),
          ],
        ),
      );
      return confirmed ?? false;
    });
  }

  Future<void> _injectHook() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.runJavaScript(buildWebSocketHookScript());
    } catch (_) {}
  }

  Future<void> _handleBridgeMessage(JavaScriptMessage msg) async {
    String socketId = '';
    String payload = '';
    try {
      final envelope = jsonDecode(msg.message) as Map<String, dynamic>;
      socketId = envelope['socketId']?.toString() ?? '';
      payload = envelope['payload']?.toString() ?? '';
    } catch (_) {
      return;
    }

    if (socketId.isEmpty || payload.isEmpty) return;

    final parsed = RelayRequest.tryParse(payload);
    if (parsed == null) return;

    if (parsed is ScanPrintersRequest) {
      _setStatus('Đang quét máy in cổng 9100 trên LAN...', isError: false);
      final localIp = await _printerService.getLocalIpv4Address();
      final devices = await _printerService.scanSubnet9100(
        overrideLocalIp: localIp,
      );
      final responseJson = jsonEncode({
        'type': 'SCAN_PRINTERS_RESULT',
        'printers': devices.map((d) => d.toJson()).toList(),
      });
      await _deliverToWebSocket(socketId, responseJson);
      _setStatus(
        devices.isNotEmpty
            ? 'Tìm thấy ${devices.length} máy in LAN (9100)'
            : 'Không thấy máy in cổng 9100 trên LAN',
        isError: devices.isEmpty,
      );
      return;
    }

    if (parsed is RawPrintBatchRequest) {
      _setStatus(
        'Đang gửi ${parsed.framesBase64.length} lệnh ${parsed.protocol}...',
        isError: false,
      );
      final outcome = await _printerService.sendRawBatch(
        request: parsed,
        fallbackBillIp: _fallbackBillIp,
        fallbackLabelIp: _fallbackLabelIp,
      );
      await _deliverToWebSocket(socketId, jsonEncode(outcome.toAckJson()));
      if (outcome.ok) {
        _setStatus(
          'Đã in tới ${outcome.resolvedIp}:${parsed.targetPort}',
          isError: false,
        );
      } else {
        _setStatus(outcome.error ?? 'In thất bại', isError: true);
      }
    }
  }

  Future<void> _deliverToWebSocket(String socketId, String jsonPayload) async {
    final controller = _controller;
    if (controller == null) return;
    final idArg = jsonEncode(socketId);
    final payloadArg = jsonEncode(jsonPayload);
    try {
      await controller.runJavaScript(
        'window.__dtPosBridgeDeliver && window.__dtPosBridgeDeliver($idArg, $payloadArg);',
      );
    } catch (_) {}
  }

  void _setStatus(String text, {required bool isError}) {
    if (!mounted) return;
    setState(() {
      _statusText = text;
      _statusIsError = isError;
    });
  }

  Future<void> _openSettingsSheet() async {
    final localIp = await _printerService.getLocalIpv4Address();
    if (mounted) {
      setState(() => _localIp = localIp);
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _PrinterSettingsSheet(
        printerService: _printerService,
        localIp: localIp,
        initialUrl: _webAppUrl,
        initialBillIp: _fallbackBillIp,
        initialLabelIp: _fallbackLabelIp,
        onSave: (newUrl, newBillIp, newLabelIp) async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_kPrefWebAppUrl, newUrl);
          await prefs.setString(_kPrefFallbackBillIp, newBillIp);
          await prefs.setString(_kPrefFallbackLabelIp, newLabelIp);

          final urlChanged = newUrl != _webAppUrl;
          if (!mounted) return;
          setState(() {
            _webAppUrl = newUrl;
            _fallbackBillIp = newBillIp;
            _fallbackLabelIp = newLabelIp;
          });
          if (urlChanged) {
            await _controller?.loadRequest(Uri.parse(newUrl));
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final controller = _controller;
        if (controller != null && await controller.canGoBack()) {
          await controller.goBack();
        } else {
          await SystemNavigator.pop();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF4F6F9),
        body: SafeArea(
          child: Column(
            children: [
              // Compact native status & LAN printer bar
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: _statusIsError
                      ? const Color(0xFFFFF1F2)
                      : const Color(0xFFFFFFFF),
                  border: const Border(
                    bottom: BorderSide(color: Color(0x14000000)),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _statusIsError ? Icons.error_outline : Icons.print,
                      size: 15,
                      color: _statusIsError
                          ? const Color(0xFFBE123C)
                          : const Color(0xFF0F766E),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _statusIsError
                              ? const Color(0xFF9F1239)
                              : const Color(0xFF1E293B),
                        ),
                      ),
                    ),
                    if (_isLoading)
                      const Padding(
                        padding: EdgeInsets.only(right: 6),
                        child: SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    IconButton(
                      onPressed: () => _controller?.reload(),
                      tooltip: 'Tải lại WebApp',
                      icon: const Icon(Icons.refresh, size: 17),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                    ),
                    IconButton(
                      onPressed: _openSettingsSheet,
                      tooltip: 'Cài đặt LAN & URL',
                      icon: const Icon(Icons.tune, size: 17),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _loadError != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.wifi_off,
                                size: 42,
                                color: Color(0xFF64748B),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Không tải được WebApp\n$_webAppUrl',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _loadError!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () => _controller?.reload(),
                                icon: const Icon(Icons.refresh),
                                label: const Text('Thử lại'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : (_controller == null
                        ? const Center(child: CircularProgressIndicator())
                        : WebViewWidget(controller: _controller!)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PrinterSettingsSheet extends StatefulWidget {
  const _PrinterSettingsSheet({
    required this.printerService,
    required this.localIp,
    required this.initialUrl,
    required this.initialBillIp,
    required this.initialLabelIp,
    required this.onSave,
  });

  final LanPrinterService printerService;
  final String? localIp;
  final String initialUrl;
  final String initialBillIp;
  final String initialLabelIp;
  final Future<void> Function(String url, String billIp, String labelIp) onSave;

  @override
  State<_PrinterSettingsSheet> createState() => _PrinterSettingsSheetState();
}

class _PrinterSettingsSheetState extends State<_PrinterSettingsSheet> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _billIpCtrl;
  late final TextEditingController _labelIpCtrl;

  bool _scanning = false;
  List<DiscoveredLanPrinter> _found = const [];
  String? _scanNote;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.initialUrl);
    _billIpCtrl = TextEditingController(text: widget.initialBillIp);
    _labelIpCtrl = TextEditingController(text: widget.initialLabelIp);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _billIpCtrl.dispose();
    _labelIpCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanLan() async {
    setState(() {
      _scanning = true;
      _scanNote = null;
    });
    final list = await widget.printerService.scanSubnet9100(
      overrideLocalIp: widget.localIp,
    );
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _found = list;
      _scanNote = list.isEmpty
          ? 'Không tìm thấy máy in mở cổng 9100 trong dải Wi-Fi hiện tại.'
          : 'Tìm thấy ${list.length} máy in mở cổng 9100:';
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Cài đặt DT-POS Mobile & Máy in LAN',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Text(
              'IP Wi-Fi hiện tại: ${widget.localIp ?? "Không xác định"}',
              style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                labelText: 'URL WebApp',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _billIpCtrl,
                    decoration: const InputDecoration(
                      labelText: 'IP Bill dự phòng (ZY303)',
                      hintText: '192.168.0.x',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _labelIpCtrl,
                    decoration: const InputDecoration(
                      labelText: 'IP Tem dự phòng (XP-365B)',
                      hintText: '192.168.0.x',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _scanning ? null : _scanLan,
              icon: _scanning
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.radar),
              label: Text(
                _scanning ? 'Đang quét cổng 9100...' : 'Quét nhanh máy in 9100 trên LAN',
              ),
            ),
            if (_scanNote != null) ...[
              const SizedBox(height: 8),
              Text(
                _scanNote!,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
            for (final d in _found)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.print, size: 18),
                title: Text('${d.ip}:${d.port}'),
                trailing: Wrap(
                  spacing: 6,
                  children: [
                    TextButton(
                      onPressed: () => _billIpCtrl.text = d.ip,
                      child: const Text('Đặt Bill'),
                    ),
                    TextButton(
                      onPressed: () => _labelIpCtrl.text = d.ip,
                      child: const Text('Đặt Tem'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () async {
                final url = _urlCtrl.text.trim().isEmpty
                    ? kDefaultWebAppUrl
                    : _urlCtrl.text.trim();
                await widget.onSave(
                  url,
                  _billIpCtrl.text.trim(),
                  _labelIpCtrl.text.trim(),
                );
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Lưu cấu hình'),
            ),
          ],
        ),
      ),
    );
  }
}
