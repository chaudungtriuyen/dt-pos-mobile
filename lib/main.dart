import 'package:flutter/material.dart';

import 'src/ui/pos_webview_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DtPosMobileApp());
}

class DtPosMobileApp extends StatelessWidget {
  const DtPosMobileApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DT-POS Mobile',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
        useMaterial3: true,
      ),
      home: const PosWebViewScreen(),
    );
  }
}
