import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../service/api_service.dart';

// ─────────────────────────────────────────────
// MODELO
// ─────────────────────────────────────────────

enum NfcMode { online, offline }

class NfcState {
  final bool isActive;
  final NfcMode mode;
  final double cupoDisponible;
  final double cupoMaximo;
  final int tapsOfflineUsados;
  final int tapsOfflineMaximo;
  final double ultimoCobro;
  final Duration ttlRestante;

  const NfcState({
    this.isActive = true,
    this.mode = NfcMode.online,
    this.cupoDisponible = 0,
    this.cupoMaximo = 50.00, // Ajustado para formato decimal (ej. $50.00)
    this.tapsOfflineUsados = 3,
    this.tapsOfflineMaximo = 10,
    this.ultimoCobro = 0.35, // Ajustado a 35 cts
    this.ttlRestante = const Duration(hours: 18, minutes: 24),
  });

  double get cupoProgreso =>
      cupoMaximo > 0 ? (cupoDisponible / cupoMaximo).clamp(0.0, 1.0) : 0.0;
  int get tapsRestantes => tapsOfflineMaximo - tapsOfflineUsados;

  NfcState copyWith({
    bool? isActive,
    NfcMode? mode,
    double? cupoDisponible,
    int? tapsOfflineUsados,
    double? ultimoCobro,
    Duration? ttlRestante,
  }) {
    return NfcState(
      isActive: isActive ?? this.isActive,
      mode: mode ?? this.mode,
      cupoDisponible: cupoDisponible ?? this.cupoDisponible,
      cupoMaximo: cupoMaximo,
      tapsOfflineUsados: tapsOfflineUsados ?? this.tapsOfflineUsados,
      tapsOfflineMaximo: tapsOfflineMaximo,
      ultimoCobro: ultimoCobro ?? this.ultimoCobro,
      ttlRestante: ttlRestante ?? this.ttlRestante,
    );
  }
}

// ─────────────────────────────────────────────
// COLORES CORPORATIVOS
// ─────────────────────────────────────────────

class NfcColors {
  static const bg = Color(0xFFFFFFFF);
  static const surface = Color(0xFFF9FAFB);
  static const card = Color(0xFFF9FAFB);
  static const border = Color(0xFFE5E7EB);
  static const accent = Color(0xFF77BC1F);
  static const accentDim = Color(0x1A77BC1F);
  static const warn = Color(0xFFF59E0B);
  static const warnDim = Color(0x1AF59E0B);
  static const textPrimary = Color(0xFF231F20);
  static const textMuted = Color(0xFF6B7280);
  static const textSubtle = Color(0xFF9CA3AF);
}

// ─────────────────────────────────────────────
// PANTALLA PRINCIPAL
// ─────────────────────────────────────────────

class NfcPayScreen extends StatefulWidget {
  const NfcPayScreen({super.key});

  @override
  State<NfcPayScreen> createState() => _NfcPayScreenState();
}

class _NfcPayScreenState extends State<NfcPayScreen>
    with TickerProviderStateMixin {
  NfcState _state = const NfcState();
  bool _showConfirmation = false;
  bool _isProcessing = false;

  // NUEVO: Variable para controlar la tarifa a cobrar
  double _tarifaSeleccionada = 0.35;

  late List<AnimationController> _ringControllers;
  late List<Animation<double>> _ringAnimations;

  late AnimationController _confirmController;
  late Animation<double> _confirmScale;

  final ApiService _apiService = ApiService(panHash: 'TEST_HASH_123');
  StreamSubscription? _wsSubscription;

  @override
  void initState() {
    super.initState();
    _initRingAnimations();
    _initConfirmAnimation();
    _loadInitialData();
    _listenToPaymentDecisions();
  }

  Future<void> _loadInitialData() async {
    final balance = await _apiService.getWalletBalance();
    if (mounted) {
      setState(() {
        _state = _state.copyWith(cupoDisponible: balance);
      });
    }
  }

  void _listenToPaymentDecisions() {
    final wsStream = _apiService.connectWebSocket();
    _wsSubscription = wsStream?.listen((message) {
      try {
        final data = jsonDecode(message);
        if (data['status'] == 'success') {
          final newBalance = (data['new_balance'] as num).toDouble();
          _showSuccessAnimation(newBalance);
        } else if (data['status'] == 'failed') {
          if (mounted) setState(() => _isProcessing = false);
        }
      } catch (e) {
        print("Error parseando WS: $e");
      }
    });
  }

  void _initRingAnimations() {
    _ringControllers = List.generate(3, (i) {
      final controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 3000),
      );
      Future.delayed(Duration(milliseconds: i * 800), () {
        if (mounted && _state.isActive) controller.repeat();
      });
      return controller;
    });

    _ringAnimations = _ringControllers
        .map((c) => CurvedAnimation(parent: c, curve: Curves.easeOut))
        .toList();
  }

  void _initConfirmAnimation() {
    _confirmController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _confirmScale = CurvedAnimation(
      parent: _confirmController,
      curve: const ElasticOutCurve(0.8),
    );
  }

  @override
  void dispose() {
    _wsSubscription?.cancel();
    _apiService.dispose();
    for (final c in _ringControllers) {
      c.dispose();
    }
    _confirmController.dispose();
    super.dispose();
  }

  void _toggleNfc() {
    HapticFeedback.mediumImpact();
    setState(() {
      _state = _state.copyWith(isActive: !_state.isActive);
    });

    if (_state.isActive) {
      for (var i = 0; i < _ringControllers.length; i++) {
        Future.delayed(Duration(milliseconds: i * 800), () {
          if (mounted) _ringControllers[i].repeat();
        });
      }
    } else {
      for (final c in _ringControllers) {
        c.stop();
        c.reset();
      }
    }
  }

  Future<void> _simulateTap() async {
    if (!_state.isActive || _showConfirmation || _isProcessing) return;

    if (_state.mode == NfcMode.online) {
      Navigator.pushNamed(context, '/online');
      return;
    }

    HapticFeedback.heavyImpact();
    setState(() => _isProcessing = true);

    // CAMBIO: Ahora enviamos la tarifa seleccionada por el usuario
    final isAuthorized = await _apiService.authorizePayment(
      _tarifaSeleccionada,
    );

    if (isAuthorized) {
      print("Pago encolado. Esperando WS...");
    } else {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _showSuccessAnimation(double newBalance) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();

    setState(() {
      _showConfirmation = true;
      _isProcessing = false;
      // Actualizamos también el último cobro para que el recibo muestre la tarifa correcta
      _state = _state.copyWith(ultimoCobro: _tarifaSeleccionada);
    });

    _confirmController.forward(from: 0);

    Timer(const Duration(milliseconds: 2400), () {
      if (!mounted) return;
      _confirmController.reverse();
      Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        setState(() {
          _showConfirmation = false;
          _state = _state.copyWith(
            cupoDisponible: newBalance,
            tapsOfflineUsados: _state.tapsOfflineUsados + 1,
          );
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NfcColors.bg,
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                _buildTopNav(),
                const SizedBox(height: 16),
                _buildModeBadge(),
                const SizedBox(height: 16),
                _buildAmountSelector(), // <-- NUEVO WIDGET
                const SizedBox(height: 16),
                _buildNfcZone(),
                _buildDivider(),
                _buildCupoCard(),
                const SizedBox(height: 12),
                _buildTapStats(),
                const SizedBox(height: 20),
                _buildCtaButton(),
                const SizedBox(height: 24),
              ],
            ),
          ),
          if (_showConfirmation) _buildConfirmOverlay(),
        ],
      ),
    );
  }

  // ── Widgets ──

  Widget _buildTopNav() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _iconButton(
            onTap: () => Navigator.maybePop(context),
            child: const Icon(
              Icons.chevron_left_rounded,
              color: NfcColors.textPrimary,
              size: 24,
            ),
          ),
          const Text(
            'PAGO NFC',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: NfcColors.textPrimary,
            ),
          ),
          _iconButton(
            onTap: () => Navigator.pushNamed(context, '/sync'),
            child: const Icon(
              Icons.tune_rounded,
              color: NfcColors.textPrimary,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _iconButton({required VoidCallback onTap, required Widget child}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: NfcColors.bg,
          shape: BoxShape.circle,
          border: Border.all(color: NfcColors.border),
        ),
        child: child,
      ),
    );
  }

  Widget _buildModeBadge() {
    final isOnline = _state.mode == NfcMode.online;
    final color = isOnline ? NfcColors.accent : NfcColors.warn;
    final bgColor = isOnline ? NfcColors.accentDim : NfcColors.warnDim;
    final borderColor = isOnline
        ? NfcColors.accent.withOpacity(0.3)
        : NfcColors.warn.withOpacity(0.3);
    final label = isOnline
        ? 'Online · Débito directo'
        : 'Offline · Cupo pre-autorizado';

    return Padding(
      padding: const EdgeInsets.only(left: 24),
      child: Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() {
              _state = _state.copyWith(
                mode: _state.mode == NfcMode.online
                    ? NfcMode.offline
                    : NfcMode.online,
              );
            });
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 400),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(100),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PulseDot(color: color),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.08,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // NUEVO: Widget para seleccionar la tarifa a cobrar
  Widget _buildAmountSelector() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        decoration: BoxDecoration(
          color: NfcColors.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: NfcColors.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _iconButton(
              onTap: () {
                HapticFeedback.lightImpact();
                if (_tarifaSeleccionada > 0.05) {
                  setState(() => _tarifaSeleccionada -= 0.05);
                }
              },
              child: const Icon(
                Icons.remove_rounded,
                color: NfcColors.textPrimary,
              ),
            ),
            Column(
              children: [
                const Text(
                  'MONTO A COBRAR',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: NfcColors.textMuted,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '\$${_formatMonto(_tarifaSeleccionada)}',
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1,
                    color: NfcColors.textPrimary,
                  ),
                ),
              ],
            ),
            _iconButton(
              onTap: () {
                HapticFeedback.lightImpact();
                setState(() => _tarifaSeleccionada += 0.05);
              },
              child: const Icon(
                Icons.add_rounded,
                color: NfcColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNfcZone() {
    return Expanded(
      child: GestureDetector(
        onTap: _state.isActive ? _simulateTap : null,
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 220,
                height: 220,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (_state.isActive) ...[
                      _buildRing(0, 220),
                      _buildRing(1, 180),
                      _buildRing(2, 140),
                    ],
                    _buildNfcCore(),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              AnimatedOpacity(
                opacity: _state.isActive ? 1.0 : 0.4,
                duration: const Duration(milliseconds: 300),
                child: Column(
                  children: [
                    Text(
                      _state.isActive
                          ? 'Acerca el dispositivo\nal lector del bus'
                          : 'NFC desactivado',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                        height: 1.25,
                        color: NfcColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _state.isActive
                          ? 'Token ECDSA activo · SE verificado'
                          : 'Activa para habilitar el pago',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: NfcColors.textMuted,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.04,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRing(int index, double size) {
    return AnimatedBuilder(
      animation: _ringAnimations[index],
      builder: (_, __) {
        final progress = _ringAnimations[index].value;
        return Opacity(
          opacity: (1 - progress).clamp(0, 0.6),
          child: Container(
            width: size * (0.3 + progress * 0.7),
            height: size * (0.3 + progress * 0.7),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: NfcColors.accent.withOpacity(0.6 * (1 - progress)),
                width: 1.5,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildNfcCore() {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      width: 110,
      height: 110,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: NfcColors.bg,
        border: Border.all(
          color: _state.isActive ? NfcColors.accent : NfcColors.border,
          width: 2,
        ),
        boxShadow: _state.isActive
            ? [
                BoxShadow(
                  color: NfcColors.accent.withOpacity(0.15),
                  blurRadius: 32,
                  spreadRadius: 4,
                ),
              ]
            : [],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (_isProcessing)
            const SizedBox(
              width: 38,
              height: 38,
              child: CircularProgressIndicator(
                color: NfcColors.accent,
                strokeWidth: 3,
              ),
            )
          else ...[
            Icon(
              Icons.nfc_rounded,
              size: 38,
              color: _state.isActive ? NfcColors.accent : NfcColors.textSubtle,
            ),
            const SizedBox(height: 4),
            Text(
              _state.isActive ? 'Listo' : 'Inactivo',
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.12,
                color: _state.isActive
                    ? NfcColors.accent
                    : NfcColors.textSubtle,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDivider() {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      color: NfcColors.border,
    );
  }

  Widget _buildCupoCard() {
    final ttlHoras = _state.ttlRestante.inHours;
    final ttlMinutos = _state.ttlRestante.inMinutes.remainder(60);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: NfcColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NfcColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'CUPO OFFLINE DISPONIBLE',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: NfcColors.textMuted,
                ),
              ),
              Row(
                children: [
                  const _PulseDot(color: NfcColors.accent, size: 5),
                  const SizedBox(width: 5),
                  Text(
                    'TTL ${ttlHoras}h ${ttlMinutos}m',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: NfcColors.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          RichText(
            text: TextSpan(
              children: [
                const TextSpan(
                  text: '\$',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: NfcColors.textMuted,
                  ),
                ),
                TextSpan(
                  text: _formatMonto(_state.cupoDisponible),
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1,
                    color: NfcColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _state.cupoProgreso,
              backgroundColor: NfcColors.border,
              valueColor: const AlwaysStoppedAnimation<Color>(NfcColors.accent),
              minHeight: 6,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '\$${_formatMonto(_state.cupoMaximo - _state.cupoDisponible)} usados',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: NfcColors.accent,
                ),
              ),
              Text(
                'máx \$${_formatMonto(_state.cupoMaximo)}',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: NfcColors.textMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTapStats() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          _buildStatCard(
            value: '${_state.tapsOfflineUsados}',
            label: 'Taps offline',
            valueColor: NfcColors.textPrimary,
          ),
          const SizedBox(width: 10),
          _buildStatCard(
            value: '${_state.tapsRestantes}',
            label: 'Restantes',
            valueColor: _state.tapsRestantes <= 3
                ? NfcColors.warn
                : NfcColors.textPrimary,
          ),
          const SizedBox(width: 10),
          _buildStatCard(
            value: '\$${_formatMonto(_state.ultimoCobro)}',
            label: 'Último cobro',
            valueColor: NfcColors.textPrimary,
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard({
    required String value,
    required String label,
    required Color valueColor,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: NfcColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: NfcColors.border),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                color: valueColor,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 9,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.08,
                color: NfcColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCtaButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: GestureDetector(
        onTap: _toggleNfc,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 18),
          decoration: BoxDecoration(
            color: _state.isActive ? NfcColors.accent : NfcColors.card,
            borderRadius: BorderRadius.circular(18),
            border: _state.isActive
                ? Border.all(color: Colors.transparent)
                : Border.all(color: NfcColors.border),
            boxShadow: _state.isActive
                ? [
                    BoxShadow(
                      color: NfcColors.accent.withOpacity(0.3),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : [],
          ),
          child: Text(
            _state.isActive
                ? 'Desactivar NFC'
                : 'Activar NFC (requiere biometría)',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: _state.isActive ? NfcColors.bg : NfcColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildConfirmOverlay() {
    return Positioned.fill(
      child: Container(
        color: NfcColors.bg.withOpacity(0.95),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ScaleTransition(
                scale: _confirmScale,
                child: Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: NfcColors.accentDim,
                    border: Border.all(color: NfcColors.accent, width: 2),
                  ),
                  child: const Icon(
                    Icons.check_rounded,
                    color: NfcColors.accent,
                    size: 38,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                '\$${_formatMonto(_state.ultimoCobro)}',
                style: const TextStyle(
                  fontSize: 48,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -1.5,
                  color: NfcColors.accent,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Línea 12 — Dirección Centro',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: NfcColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'HOY · 08:42 · TOKEN #4F7A2E',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.04,
                  color: NfcColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // CAMBIO: Se ajustó el formateo para manejar decimales (ej: 0.35)
  String _formatMonto(double monto) {
    if (monto % 1 == 0) {
      return monto.toInt().toString().replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]}.',
      );
    } else {
      return monto.toStringAsFixed(2);
    }
  }
}

// ─────────────────────────────────────────────
// WIDGET AUXILIAR — Punto pulsante
// ─────────────────────────────────────────────

class _PulseDot extends StatefulWidget {
  final Color color;
  final double size;

  const _PulseDot({required this.color, this.size = 6});

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat(reverse: true);
    _anim = Tween(
      begin: 0.2,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, __) => Opacity(
        opacity: _anim.value,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// ENTRY POINT (para prueba standalone)
// ─────────────────────────────────────────────

void main() {
  runApp(
    const MaterialApp(debugShowCheckedModeBanner: false, home: NfcPayScreen()),
  );
}
