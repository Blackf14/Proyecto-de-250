import 'package:flutter/material.dart';
import 'screens/nfc_screen.dart';
import 'screens/offline_sync_screen.dart';
import 'screens/online_payment_screen.dart';

void main() {
  runApp(const NfcPayApp());
}

class NfcPayApp extends StatelessWidget {
  const NfcPayApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'NFC Pay',
      theme: ThemeData(
        scaffoldBackgroundColor: const Color(0xFF080B10),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF00E5BE),
          surface: Color(0xFF111820),
        ),
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: CupertinoPageTransitionsBuilder(),
            TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          },
        ),
      ),
      initialRoute: '/',
      routes: {
        '/': (_) => const NfcPayScreen(),
        '/sync': (_) => const OfflineSyncScreen(),
        '/online': (_) => const OnlinePaymentScreen(),
      },
    );
  }
}
