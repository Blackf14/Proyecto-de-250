import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

class ApiService {
  // Cambia esto por la IP de tu servidor local
  static const String baseUrl = 'http://192.168.1.X:8080';
  static const String wsUrl = 'ws://192.168.1.X:8080';

  final String panHash;
  WebSocketChannel? _channel;

  ApiService({required this.panHash});

  // 1. Obtener saldo de la wallet
  Future<double> getWalletBalance() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/wallet/$panHash'));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        // Ajusta la key 'balance' según lo que devuelva tu API en Rust
        return (data['balance'] as num).toDouble();
      }
    } catch (e) {
      print('Error al obtener balance: $e');
    }
    return 0.0; // Valor por defecto en caso de error
  }

  // 2. Simular el tap (Autorización ISO8583)
  // En un caso real, esto lo hace el terminal del bus, pero para pruebas lo enviamos desde la app
  Future<bool> authorizePayment(double amount) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/iso8583/authorize'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'pan_hash': panHash,
          'amount': amount,
          // Agrega los campos que tu parser ISO8583 requiera
        }),
      );
      // Retorna true si Axum lo encoló en Kafka correctamente
      return response.statusCode == 200 || response.statusCode == 202;
    } catch (e) {
      print('Error en autorización: $e');
      return false;
    }
  }

  // 3. Conectar al WebSocket para escuchar la decisión del Processor (Kafka worker)
  Stream<dynamic>? connectWebSocket() {
    try {
      _channel = WebSocketChannel.connect(Uri.parse('$wsUrl/ws/$panHash'));
      return _channel!.stream;
    } catch (e) {
      print('Error conectando WS: $e');
      return null;
    }
  }

  void dispose() {
    _channel?.sink.close();
  }
}
