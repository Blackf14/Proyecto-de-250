import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;

// ─────────────────────────────────────────────
// MODELOS
// ─────────────────────────────────────────────

enum OnlineFlowStatus { idle, processing, approved, declined }

class PaymentStep {
  final String label;
  final String detail;
  final int durationMs;
  StepState state;
  int? elapsedMs;

  PaymentStep({
    required this.label,
    required this.detail,
    required this.durationMs,
    this.state = StepState.waiting,
    this.elapsedMs,
  });
}

enum StepState { waiting, running, done, failed }

// ─────────────────────────────────────────────
// COLORES CORPORATIVOS
// ─────────────────────────────────────────────

class OnlineColors {
  // Colores de la paleta solicitada
  static const bg = Color(0xFFFFFFFF); // Blanco (Fondo)
  static const textPrimary = Color(0xFF231F20); // Negro / Carbón
  static const accent = Color(0xFF77BC1F); // Verde Principal

  // Colores derivados para UI (sombras, bordes, estados)
  static const card = Color(
    0xFFF9FAFB,
  ); // Gris súper claro para diferenciar tarjetas del fondo blanco
  static const border = Color(0xFFE5E7EB);
  static const accentDim = Color(0x1A77BC1F); // Verde principal con opacidad
  static const warn = Color(0xFFF59E0B);
  static const error = Color(0xFFEF4444);
  static const errorDim = Color(0x1FEF4444);
  static const textMuted = Color(
    0xFF6B7280,
  ); // Gris medio para textos secundarios
  static const textSubtle = Color(
    0xFF9CA3AF,
  ); // Gris claro para bordes o texto inactivo
}

// ─────────────────────────────────────────────
// PANTALLA
// ─────────────────────────────────────────────

class OnlinePaymentScreen extends StatefulWidget {
  const OnlinePaymentScreen({super.key});

  @override
  State<OnlinePaymentScreen> createState() => _OnlinePaymentScreenState();
}

class _OnlinePaymentScreenState extends State<OnlinePaymentScreen>
    with TickerProviderStateMixin {
  OnlineFlowStatus _status = OnlineFlowStatus.idle;

  // Temporizador total
  final Stopwatch _stopwatch = Stopwatch();
  Timer? _ticker;
  int _elapsedMs = 0;

  // Animación del check / X final
  late AnimationController _resultController;
  late Animation<double> _resultScale;

  // Animación del tap ripple
  late AnimationController _tapController;
  late Animation<double> _tapAnim;

  // Pasos del flujo
  List<PaymentStep> _steps = [];

  void _resetSteps() {
    _steps = [
      PaymentStep(
        label: 'Kong Gateway',
        detail: 'JWT · rate limit · enrutamiento',
        durationMs: 280,
      ),
      PaymentStep(
        label: 'Token Service',
        detail: 'Valida token ECDSA · no expirado',
        durationMs: 320,
      ),
      PaymentStep(
        label: 'Auth + Redis',
        detail: 'Saldo pre-autorizado < 10ms',
        durationMs: 180,
      ),
      PaymentStep(
        label: 'Payment Processor',
        detail: 'Escribe en PostgreSQL (ACID)',
        durationMs: 400,
      ),
      PaymentStep(
        label: 'Red Bancaria',
        detail: 'Débito ISO 20022 · confirmación',
        durationMs: 1100,
      ),
      PaymentStep(
        label: 'Commit final',
        detail: 'Código bancario · barrera abierta',
        durationMs: 220,
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    _resetSteps();

    _resultController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _resultScale = CurvedAnimation(
      parent: _resultController,
      curve: const ElasticOutCurve(0.8),
    );

    _tapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _tapAnim = CurvedAnimation(parent: _tapController, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _stopwatch.stop();
    _resultController.dispose();
    _tapController.dispose();
    super.dispose();
  }

  // ── Lógica del flujo ──

  // ── Lógica de Pago REAL con Backend ──

  Future<void> _startPayment() async {
    if (_status == OnlineFlowStatus.processing) return;
    HapticFeedback.heavyImpact();

    setState(() {
      _status = OnlineFlowStatus.processing;
      _elapsedMs = 0;
      _resetSteps();
    });

    // 1. Arrancar cronómetro visual
    _stopwatch
      ..reset()
      ..start();
    _ticker = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (mounted) setState(() => _elapsedMs = _stopwatch.elapsedMilliseconds);
    });

    // Tap ripple
    _tapController.forward(from: 0);

    try {
      // 2. Iniciamos un ciclo visual para ir marcando los pasos (ilusión de UX)
      // mientras hacemos la petición real en paralelo.
      _animateStepsFakeSla();

      // 3. Petición REAL al Backend
      final url = Uri.parse('https://tu-backend.com/api/v1/pagos/nfc');

      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          // 'Authorization': 'Bearer tu_token',
        },
        body: jsonEncode({
          'monto': 950, // Idealmente esto viene por parámetro
          'linea': 12,
          'tokenId': '4F7A2E',
          'tipo': 'DEBITO_DIRECTO',
        }),
      );

      // 4. Evaluamos la respuesta
      if (response.statusCode == 200 || response.statusCode == 201) {
        // ¡Pago Exitoso!
        _stopwatch.stop();
        _ticker?.cancel();

        // Si el backend respondió rápido, "completamos" los pasos restantes de golpe
        setState(() {
          for (var step in _steps) {
            step.state = StepState.done;
          }
          _elapsedMs = _stopwatch.elapsedMilliseconds;
          _status = OnlineFlowStatus.approved;
        });

        HapticFeedback.heavyImpact();
        await Future.delayed(const Duration(milliseconds: 100));
        _resultController.forward(from: 0);
      } else {
        // Falló el pago (ej. sin fondos, tarjeta bloqueada)
        throw Exception('Pago declinado por el banco');
      }
    } catch (e) {
      // 5. Manejo de Errores
      _stopwatch.stop();
      _ticker?.cancel();
      HapticFeedback.vibrate();

      setState(() {
        _status = OnlineFlowStatus
            .declined; // ¡Ojo! Necesitarás crear este diseño en tu UI
        // Marcamos el paso actual como fallido
        final currentStep = _steps.firstWhere(
          (s) => s.state == StepState.running,
          orElse: () => _steps.last,
        );
        currentStep.state = StepState.failed;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error: $e'),
          backgroundColor: OnlineColors.error,
        ),
      );
    }
  }

  // Método auxiliar para animar los pasos visualmente mientras esperamos al servidor
  Future<void> _animateStepsFakeSla() async {
    for (var i = 0; i < _steps.length; i++) {
      if (_status != OnlineFlowStatus.processing)
        break; // Si ya terminó la petición real, paramos

      final step = _steps[i];
      setState(() => step.state = StepState.running);

      await Future.delayed(Duration(milliseconds: step.durationMs));

      if (_status == OnlineFlowStatus.processing) {
        HapticFeedback.selectionClick();
        setState(() {
          step.state = StepState.done;
          step.elapsedMs = step.durationMs;
        });
      }
    }
  }

  void _reset() {
    setState(() {
      _status = OnlineFlowStatus.idle;
      _elapsedMs = 0;
      _resetSteps();
    });
    _resultController.reset();
    _tapController.reset();
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: OnlineColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopNav(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    const SizedBox(height: 16),
                    _buildPaymentCard(),
                    const SizedBox(height: 20),
                    _buildTimerRow(),
                    const SizedBox(height: 20),
                    _buildStepList(),
                    const SizedBox(height: 20),
                    if (_status == OnlineFlowStatus.approved)
                      _buildApprovedBanner(),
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
              color: OnlineColors.textPrimary,
              size: 24,
            ),
          ),
          const Text(
            'PAGO ONLINE',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: OnlineColors.textPrimary,
            ),
          ),
          // Badge online
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: OnlineColors.accentDim,
              borderRadius: BorderRadius.circular(100),
              border: Border.all(color: OnlineColors.accent.withOpacity(0.3)),
            ),
            child: Row(
              children: [
                const _PulseDot(color: OnlineColors.accent, size: 6),
                const SizedBox(width: 6),
                const Text(
                  'Online',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: OnlineColors.accent,
                    letterSpacing: 0.06,
                  ),
                ),
              ],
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
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: OnlineColors.bg,
          shape: BoxShape.circle,
          border: Border.all(color: OnlineColors.border),
        ),
        child: child,
      ),
    );
  }

  Widget _buildPaymentCard() {
    final isApproved = _status == OnlineFlowStatus.approved;
    final isProcessing = _status == OnlineFlowStatus.processing;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: OnlineColors.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isApproved
              ? OnlineColors.accent.withOpacity(0.5)
              : OnlineColors.border,
        ),
        boxShadow: isApproved
            ? [
                BoxShadow(
                  color: OnlineColors.accent.withOpacity(0.15),
                  blurRadius: 32,
                  spreadRadius: 4,
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withOpacity(0.02),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        children: [
          // Ícono central con ripple
          SizedBox(
            width: 120,
            height: 120,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Ripple ring
                if (isProcessing || isApproved)
                  AnimatedBuilder(
                    animation: _tapAnim,
                    builder: (_, __) => Opacity(
                      opacity: (1 - _tapAnim.value).clamp(0, 0.5),
                      child: Container(
                        width: 120 * (0.4 + _tapAnim.value * 0.6),
                        height: 120 * (0.4 + _tapAnim.value * 0.6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: OnlineColors.accent,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                // Círculo principal
                AnimatedContainer(
                  duration: const Duration(milliseconds: 400),
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isApproved
                        ? OnlineColors.accentDim
                        : OnlineColors.bg,
                    border: Border.all(
                      color: isApproved
                          ? OnlineColors.accent
                          : isProcessing
                          ? OnlineColors.accent.withOpacity(0.5)
                          : OnlineColors.border,
                      width: 2,
                    ),
                  ),
                  child: isApproved
                      ? ScaleTransition(
                          scale: _resultScale,
                          child: const Icon(
                            Icons.check_rounded,
                            color: OnlineColors.accent,
                            size: 38,
                          ),
                        )
                      : Icon(
                          Icons.nfc_rounded,
                          color: isProcessing
                              ? OnlineColors.accent
                              : OnlineColors.textMuted,
                          size: 34,
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // Monto
          RichText(
            text: const TextSpan(
              children: [
                TextSpan(
                  text: '\$',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: OnlineColors.textMuted,
                  ),
                ),
                TextSpan(
                  text: '950',
                  style: TextStyle(
                    fontSize: 48,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -2,
                    color: OnlineColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Línea 12 — Dirección Centro',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: OnlineColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'TOKEN #4F7A2E · DÉBITO DIRECTO',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 10,
              letterSpacing: 0.5,
              color: OnlineColors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimerRow() {
    final isRunning = _status == OnlineFlowStatus.processing;
    final isApproved = _status == OnlineFlowStatus.approved;
    final ms = _elapsedMs;
    final slaMs = 500;
    final pct = (ms / slaMs).clamp(0.0, 1.0);
    final color = ms > slaMs
        ? OnlineColors.error
        : ms > 400
        ? OnlineColors.warn
        : OnlineColors.accent;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: OnlineColors.bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: OnlineColors.border),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'LATENCIA END-TO-END',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: OnlineColors.textMuted,
                ),
              ),
              Row(
                children: [
                  Text(
                    '${ms}ms',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: (isRunning || isApproved)
                          ? color
                          : OnlineColors.textPrimary,
                    ),
                  ),
                  const Text(
                    ' / 500ms SLA',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      color: OnlineColors.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (isRunning || isApproved) ? pct : 0,
              backgroundColor: OnlineColors.border,
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 6,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepList() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'FLUJO DE AUTORIZACIÓN',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
            color: OnlineColors.textMuted,
          ),
        ),
        const SizedBox(height: 12),
        ...List.generate(_steps.length, (i) {
          final step = _steps[i];
          final isLast = i == _steps.length - 1;
          return _buildStepRow(step, isLast: isLast);
        }),
      ],
    );
  }

  Widget _buildStepRow(PaymentStep step, {bool isLast = false}) {
    Color iconColor;
    IconData iconData;
    Color lineColor;

    switch (step.state) {
      case StepState.waiting:
        iconColor = OnlineColors.border;
        iconData = Icons.radio_button_unchecked_rounded;
        lineColor = OnlineColors.border;
      case StepState.running:
        iconColor = OnlineColors.accent;
        iconData = Icons.adjust_rounded;
        lineColor = OnlineColors.border;
      case StepState.done:
        iconColor = OnlineColors.accent;
        iconData = Icons.check_circle_rounded;
        lineColor = OnlineColors.accent;
      case StepState.failed:
        iconColor = OnlineColors.error;
        iconData = Icons.cancel_rounded;
        lineColor = OnlineColors.border;
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Línea vertical + ícono
          SizedBox(
            width: 40,
            child: Column(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  child: Icon(iconData, color: iconColor, size: 22),
                ),
                if (!isLast)
                  Expanded(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 400),
                      width: 2,
                      color: lineColor,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                    ),
                  ),
              ],
            ),
          ),
          // Contenido del paso
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(left: 8, bottom: isLast ? 0 : 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.start,
                      children: [
                        Text(
                          step.label,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: step.state == StepState.waiting
                                ? OnlineColors.textMuted
                                : OnlineColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          step.detail,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: step.state == StepState.waiting
                                ? OnlineColors.textSubtle
                                : OnlineColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (step.elapsedMs != null)
                    Text(
                      '~${step.elapsedMs}ms',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: OnlineColors.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    )
                  else if (step.state == StepState.running)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(OnlineColors.accent),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildApprovedBanner() {
    return AnimatedOpacity(
      opacity: _status == OnlineFlowStatus.approved ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 600),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: OnlineColors.accentDim,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: OnlineColors.accent.withOpacity(0.3)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.verified_rounded,
              color: OnlineColors.accent,
              size: 28,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Pago aprobado · Barrera abierta',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: OnlineColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Débito confirmado por el banco · ${_elapsedMs}ms total',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: OnlineColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCtaArea() {
    final isApproved = _status == OnlineFlowStatus.approved;
    final isProcessing = _status == OnlineFlowStatus.processing;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
      child: GestureDetector(
        onTap: isProcessing
            ? null
            : isApproved
            ? _reset
            : _startPayment,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 18),
          decoration: BoxDecoration(
            color: isProcessing ? OnlineColors.card : OnlineColors.accent,
            borderRadius: BorderRadius.circular(18),
            border: isProcessing
                ? Border.all(color: OnlineColors.border)
                : Border.all(color: Colors.transparent),
            boxShadow: !isProcessing
                ? [
                    BoxShadow(
                      color: OnlineColors.accent.withOpacity(0.3),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : [],
          ),
          child: Text(
            isApproved
                ? 'Nuevo pago'
                : isProcessing
                ? 'Procesando...'
                : 'Simular tap NFC',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              // Si el botón es verde, el texto va en blanco puro para máximo contraste
              color: isProcessing ? OnlineColors.textMuted : OnlineColors.bg,
            ),
          ),
        ),
      ),
    );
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
// ENTRY POINT
// ─────────────────────────────────────────────

void main() {
  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: OnlinePaymentScreen(),
    ),
  );
}
