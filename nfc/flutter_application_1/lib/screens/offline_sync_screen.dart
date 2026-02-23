import 'dart:convert';
import 'package:http/http.dart'
    as http; // Asegúrate de tener http en tu pubspec.yaml
import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// ─────────────────────────────────────────────
// MODELOS
// ─────────────────────────────────────────────

enum SyncStatus { idle, syncing, success, error }

enum TxStatus { pending, validating, confirmed, rejected }

class OfflineTx {
  final String id;
  final double monto;
  final String linea;
  final DateTime hora;
  final String tokenId;
  TxStatus status;

  OfflineTx({
    required this.id,
    required this.monto,
    required this.linea,
    required this.hora,
    required this.tokenId,
    this.status = TxStatus.pending,
  });
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'monto': monto,
      'linea': linea,
      'hora': hora.toIso8601String(),
      'tokenId': tokenId,
    };
  }
}

// ─────────────────────────────────────────────
// COLORES (Actualizados según paleta de marca)
// ─────────────────────────────────────────────

class SyncColors {
  static const bg = Color(0xFFFFFFFF); // Blanco (Fondo)
  static const card = Color(
    0xFFFFFFFF,
  ); // Blanco para tarjetas (separadas por borde)
  static const border = Color(
    0xFFCCCCCC,
  ); // Borde gris claro basado en el CSS de la imagen
  static const accent = Color(0xFF77BC1F); // Verde Principal
  static const accentDim = Color(0x1F77BC1F); // Verde Principal (Opacidad baja)
  static const warn = Color(0xFFFF6B35);
  static const warnDim = Color(0x1FFF6B35);
  static const error = Color(0xFFFF4560);
  static const errorDim = Color(0x1FFF4560);
  static const textPrimary = Color(0xFF231F20); // Negro / Carbón
  static const textMuted = Color(
    0xFF6B7280,
  ); // Gris intermedio para textos secundarios
  static const textSubtle = Color(
    0xFFE5E7EB,
  ); // Gris muy claro para elementos inactivos
}

// ─────────────────────────────────────────────
// PANTALLA
// ─────────────────────────────────────────────

class OfflineSyncScreen extends StatefulWidget {
  const OfflineSyncScreen({super.key});

  @override
  State<OfflineSyncScreen> createState() => _OfflineSyncScreenState();
}

class _OfflineSyncScreenState extends State<OfflineSyncScreen>
    with TickerProviderStateMixin {
  SyncStatus _syncStatus = SyncStatus.idle;
  int _currentStep = 0; // 0-3
  bool _newCupoRequested = false;

  // Animación del spinner de sync
  late AnimationController _spinController;
  // Animación del check final
  late AnimationController _successController;
  late Animation<double> _successScale;
  // Animación de progreso
  late AnimationController _progressController;
  late Animation<double> _progressAnim;

  final List<OfflineTx> _transactions = [
    OfflineTx(
      id: 'tx_001',
      monto: 950,
      linea: 'Línea 12 — Dir. Centro',
      hora: DateTime.now().subtract(const Duration(hours: 2, minutes: 14)),
      tokenId: '4F7A2E',
    ),
    OfflineTx(
      id: 'tx_002',
      monto: 950,
      linea: 'Línea 7 — Dir. Norte',
      hora: DateTime.now().subtract(const Duration(hours: 1, minutes: 40)),
      tokenId: 'B3C91D',
    ),
    OfflineTx(
      id: 'tx_003',
      monto: 950,
      linea: 'Línea 12 — Dir. Sur',
      hora: DateTime.now().subtract(const Duration(minutes: 22)),
      tokenId: 'A1E04F',
    ),
  ];

  @override
  void initState() {
    super.initState();

    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );

    _successController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _successScale = CurvedAnimation(
      parent: _successController,
      curve: const ElasticOutCurve(0.8),
    );

    _progressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _progressAnim = CurvedAnimation(
      parent: _progressController,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _spinController.dispose();
    _successController.dispose();
    _progressController.dispose();
    super.dispose();
  }

  // ── Lógica de sync REAL con Backend ──

  Future<void> _startSync() async {
    if (_syncStatus == SyncStatus.syncing) return;
    HapticFeedback.mediumImpact();

    // 1. Iniciamos el estado de carga visual
    setState(() {
      _syncStatus = SyncStatus.syncing;
      _currentStep = 0; // Conectando...
      _newCupoRequested = false;
      for (final tx in _transactions) {
        tx.status = TxStatus.pending;
      }
    });

    _spinController.repeat();

    try {
      // 2. Preparamos los datos a enviar
      setState(() => _currentStep = 1); // Validando / Empaquetando data
      final txListJson = _transactions.map((tx) => tx.toJson()).toList();

      // 3. Petición REAL al Backend
      setState(() => _currentStep = 2); // Contactando al banco
      final url = Uri.parse('https://tu-backend.com/api/v1/sync-offline');

      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          // 'Authorization': 'Bearer $tuTokenDeUsuario', // Descomenta si usas tokens
        },
        body: jsonEncode({
          'cobros': txListJson,
          // 'deviceId': '12345' // Puedes enviar info extra del dispositivo
        }),
      );

      // 4. Evaluamos la respuesta del backend
      if (response.statusCode == 200 || response.statusCode == 201) {
        // ¡ÉXITO! El backend guardó todo
        final responseData = jsonDecode(response.body);

        setState(() {
          _currentStep = 3; // Liquidación completada
          // Marcamos todas como confirmadas
          for (var i = 0; i < _transactions.length; i++) {
            _transactions[i].status = TxStatus.confirmed;
          }

          // Si el backend te devuelve un nuevo cupo, lo activas aquí:
          // if (responseData['nuevoCupo'] != null) { ... }
          _newCupoRequested = true;
        });

        // Detenemos animación y mostramos el check final
        await Future.delayed(const Duration(milliseconds: 400));
        _spinController.stop();
        HapticFeedback.heavyImpact();
        setState(() => _syncStatus = SyncStatus.success);
        _successController.forward(from: 0);
      } else {
        // El servidor respondió, pero con error (ej. 400, 500)
        throw Exception('Error del backend: ${response.statusCode}');
      }
    } catch (e) {
      // 5. Manejo de Errores (No hay internet, servidor caído, etc.)
      _spinController.stop();
      HapticFeedback.vibrate(); // Feedback de error

      setState(() {
        _syncStatus =
            SyncStatus.error; // Podrías crear este estado visual después
        for (var i = 0; i < _transactions.length; i++) {
          _transactions[i].status = TxStatus.rejected; // Marcamos como fallidas
        }
      });

      // Aquí puedes mostrar un SnackBar notificando al usuario del error
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al sincronizar: $e'),
          backgroundColor: SyncColors.error,
        ),
      );
    }
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SyncColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopNav(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 20),
                    _buildStatusHeader(),
                    const SizedBox(height: 24),
                    _buildStepTracker(),
                    const SizedBox(height: 24),
                    _buildTransactionList(),
                    const SizedBox(height: 16),
                    if (_syncStatus == SyncStatus.success || _newCupoRequested)
                      _buildNewCupoCard(),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
            _buildCtaArea(),
          ],
        ),
      ),
    );
  }

  // ── Widgets ──

  Widget _buildTopNav() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _iconBtn(
            onTap: () => Navigator.maybePop(context),
            child: const Icon(
              Icons.chevron_left_rounded,
              color: SyncColors.textPrimary, // Actualizado para fondo claro
              size: 22,
            ),
          ),
          const Text(
            'SINCRONIZACIÓN',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.12,
              color: SyncColors.textMuted,
            ),
          ),
          _iconBtn(
            onTap: () {},
            child: const Icon(
              Icons.info_outline_rounded,
              color: SyncColors.textPrimary, // Actualizado para fondo claro
              size: 18,
            ),
          ),
        ],
      ),
    );
  }

  Widget _iconBtn({required VoidCallback onTap, required Widget child}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: SyncColors.card,
          shape: BoxShape.circle,
          border: Border.all(color: SyncColors.border),
        ),
        child: child,
      ),
    );
  }

  Widget _buildStatusHeader() {
    final isSyncing = _syncStatus == SyncStatus.syncing;
    final isDone = _syncStatus == SyncStatus.success;

    Widget icon;
    if (isDone) {
      icon = ScaleTransition(
        scale: _successScale,
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: SyncColors.accentDim,
            border: Border.all(color: SyncColors.accent, width: 1.5),
          ),
          child: const Icon(
            Icons.check_rounded,
            color: SyncColors.accent,
            size: 28,
          ),
        ),
      );
    } else if (isSyncing) {
      icon = RotationTransition(
        turns: _spinController,
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: SyncColors.card,
            border: Border.all(color: SyncColors.border),
          ),
          child: const Icon(
            Icons.sync_rounded,
            color: SyncColors.accent,
            size: 26,
          ),
        ),
      );
    } else {
      icon = Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: SyncColors.card,
          border: Border.all(color: SyncColors.border),
        ),
        child: const Icon(
          Icons.cloud_off_rounded,
          color: SyncColors.textMuted,
          size: 26,
        ),
      );
    }

    final title = isDone
        ? 'Sincronización completa'
        : isSyncing
        ? 'Sincronizando...'
        : 'Transacciones pendientes';

    final subtitle = isDone
        ? '${_transactions.length} transacciones liquidadas correctamente'
        : isSyncing
        ? 'Validando firmas ECDSA con el HSM del banco'
        : '${_transactions.length} cobros offline por sincronizar';

    return Row(
      children: [
        icon,
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 400),
                child: Text(
                  title,
                  key: ValueKey(title),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: SyncColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: SyncColors.textMuted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStepTracker() {
    final steps = [
      (icon: Icons.wifi_rounded, label: 'Conexión'),
      (icon: Icons.verified_rounded, label: 'ECDSA'),
      (icon: Icons.account_balance_rounded, label: 'Banco'),
      (icon: Icons.savings_rounded, label: 'Nuevo cupo'),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: SyncColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SyncColors.border),
      ),
      child: Row(
        children: List.generate(steps.length * 2 - 1, (i) {
          if (i.isOdd) {
            // Línea conectora
            final stepIndex = i ~/ 2;
            final passed = _currentStep > stepIndex;
            return Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                height: 1.5,
                color: passed ? SyncColors.accent : SyncColors.textSubtle,
              ),
            );
          }
          final idx = i ~/ 2;
          final passed = _currentStep > idx;
          final current =
              _currentStep == idx && _syncStatus == SyncStatus.syncing;
          final color = passed
              ? SyncColors.accent
              : current
              ? SyncColors.accent
              : SyncColors.textMuted;

          return Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: passed
                      ? SyncColors.accentDim
                      : current
                      ? SyncColors.accentDim
                      : SyncColors.bg,
                  border: Border.all(color: color, width: current ? 1.5 : 1),
                ),
                child: Icon(steps[idx].icon, size: 16, color: color),
              ),
              const SizedBox(height: 6),
              Text(
                steps[idx].label,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 9,
                  letterSpacing: 0.06,
                  color: color,
                ),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildTransactionList() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'COBROS OFFLINE',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 10,
            letterSpacing: 0.1,
            color: SyncColors.textMuted,
          ),
        ),
        const SizedBox(height: 10),
        ...List.generate(_transactions.length, (i) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _buildTxRow(_transactions[i]),
          );
        }),
      ],
    );
  }

  Widget _buildTxRow(OfflineTx tx) {
    Color statusColor;
    IconData statusIcon;
    String statusLabel;

    switch (tx.status) {
      case TxStatus.pending:
        statusColor = SyncColors.textMuted;
        statusIcon = Icons.schedule_rounded;
        statusLabel = 'Pendiente';
      case TxStatus.validating:
        statusColor = SyncColors.warn;
        statusIcon = Icons.fingerprint_rounded;
        statusLabel = 'Validando ECDSA...';
      case TxStatus.confirmed:
        statusColor = SyncColors.accent;
        statusIcon = Icons.check_circle_rounded;
        statusLabel = 'Confirmado';
      case TxStatus.rejected:
        statusColor = SyncColors.error;
        statusIcon = Icons.cancel_rounded;
        statusLabel = 'Rechazado';
    }

    final horaFmt =
        '${tx.hora.hour.toString().padLeft(2, '0')}:${tx.hora.minute.toString().padLeft(2, '0')}';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SyncColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: tx.status == TxStatus.confirmed
              ? SyncColors.accent.withOpacity(0.5)
              : SyncColors.border,
        ),
      ),
      child: Row(
        children: [
          // Ícono de estado
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: statusColor.withOpacity(0.1),
            ),
            child: Icon(statusIcon, color: statusColor, size: 18),
          ),
          const SizedBox(width: 14),
          // Info tx
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tx.linea,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: SyncColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'HOY $horaFmt · TOKEN #${tx.tokenId}',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 10,
                    color: SyncColors.textMuted,
                    letterSpacing: 0.04,
                  ),
                ),
              ],
            ),
          ),
          // Monto + estado
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '\$${_fmt(tx.monto)}',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: SyncColors.textPrimary,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                statusLabel,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 9,
                  color: statusColor,
                  letterSpacing: 0.06,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNewCupoCard() {
    return AnimatedOpacity(
      opacity: _newCupoRequested ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 600),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: SyncColors.accentDim,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: SyncColors.accent.withOpacity(0.25)),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: SyncColors.accent.withOpacity(0.15),
                border: Border.all(color: SyncColors.accent.withOpacity(0.4)),
              ),
              child: const Icon(
                Icons.savings_rounded,
                color: SyncColors.accent,
                size: 20,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Nuevo cupo offline asignado',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: SyncColors.accent,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    'TTL 24h · Firma ECDSA del banco verificada',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: SyncColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const Text(
              '\$5.000',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                color: SyncColors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCtaArea() {
    final isDone = _syncStatus == SyncStatus.success;
    final isSyncing = _syncStatus == SyncStatus.syncing;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
      child: Column(
        children: [
          // Total a liquidar
          if (!isDone)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'TOTAL A LIQUIDAR',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      letterSpacing: 0.1,
                      color: SyncColors.textMuted,
                    ),
                  ),
                  Text(
                    '\$${_fmt(_transactions.fold(0.0, (s, t) => s + t.monto))}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: SyncColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          // Botón principal
          GestureDetector(
            onTap: isDone ? () => Navigator.maybePop(context) : _startSync,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 18),
              decoration: BoxDecoration(
                color: isDone
                    ? SyncColors.accent
                    : isSyncing
                    ? SyncColors.card
                    : SyncColors.accent,
                borderRadius: BorderRadius.circular(18),
                border: isSyncing ? Border.all(color: SyncColors.border) : null,
                boxShadow: (!isSyncing)
                    ? [
                        BoxShadow(
                          color: SyncColors.accent.withOpacity(0.25),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ]
                    : [],
              ),
              child: Text(
                isDone
                    ? 'Volver al inicio'
                    : isSyncing
                    ? 'Sincronizando...'
                    : 'Sincronizar ahora',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.02,
                  color: isDone || !isSyncing
                      ? SyncColors
                            .bg // Usamos el color de fondo (blanco) para contraste sobre el verde
                      : SyncColors.textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fmt(double v) => v.toInt().toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
    (m) => '${m[1]}.',
  );
}

// ─────────────────────────────────────────────
// ENTRY POINT
// ─────────────────────────────────────────────

void main() {
  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: OfflineSyncScreen(),
    ),
  );
}
