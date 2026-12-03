import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

class _HeartParticle {
  final double startXFraction;
  final double size;
  final double speed;
  final double swayAmplitude;
  final double swayPhase;
  final double delay;
  final double rotation;
  final Color color;

  const _HeartParticle({
    required this.startXFraction,
    required this.size,
    required this.speed,
    required this.swayAmplitude,
    required this.swayPhase,
    required this.delay,
    required this.rotation,
    required this.color,
  });
}

/// Controller that triggers Instagram-style Love Message flying hearts bursts.
class LoveBurstController extends ChangeNotifier {
  int _burstCount = 0;
  int get burstCount => _burstCount;

  void trigger({bool intense = false}) {
    _burstCount++;
    if (intense) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.lightImpact();
    }
    notifyListeners();
  }
}

/// Instagram DM-style floating hearts explosion overlay.
/// Renders smooth 60fps rose/crimson/blush hearts rising with gentle sway and fade-out
/// whenever a Love message is sent, received, or tapped.
class LoveHeartsOverlay extends StatefulWidget {
  final LoveBurstController controller;
  const LoveHeartsOverlay({super.key, required this.controller});

  @override
  State<LoveHeartsOverlay> createState() => _LoveHeartsOverlayState();
}

class _LoveHeartsOverlayState extends State<LoveHeartsOverlay>
    with TickerProviderStateMixin {
  final math.Random _rng = math.Random();
  final List<({AnimationController anim, List<_HeartParticle> particles})> _activeBursts = [];

  static const List<Color> _lovePalette = [
    Color(0xFFFF2D6B),
    Color(0xFFFF5E9C),
    Color(0xFFE91E63),
    Color(0xFFFF85B3),
    Color(0xFFFF1744),
    Color(0xFFD81B60),
    Color(0xFFFF9EBB),
  ];

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTrigger);
  }

  @override
  void didUpdateWidget(covariant LoveHeartsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTrigger);
      widget.controller.addListener(_onTrigger);
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    widget.controller.removeListener(_onTrigger);
    for (final b in List.of(_activeBursts)) {
      b.anim.dispose();
    }
    _activeBursts.clear();
    super.dispose();
  }

  void _onTrigger() {
    if (!mounted || _disposed) return;
    final anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1950),
    );
    final particles = List<_HeartParticle>.generate(22, (_) {
      return _HeartParticle(
        startXFraction: 0.08 + _rng.nextDouble() * 0.84,
        size: 16 + _rng.nextDouble() * 24,
        speed: 0.72 + _rng.nextDouble() * 0.55,
        swayAmplitude: 14 + _rng.nextDouble() * 26,
        swayPhase: _rng.nextDouble() * math.pi * 2,
        delay: _rng.nextDouble() * 0.28,
        rotation: (_rng.nextDouble() - 0.5) * 0.55,
        color: _lovePalette[_rng.nextInt(_lovePalette.length)],
      );
    });

    final entry = (anim: anim, particles: particles);
    setState(() => _activeBursts.add(entry));

    anim.forward().whenComplete(() {
      if (_disposed) return;
      if (mounted) {
        setState(() => _activeBursts.remove(entry));
      } else {
        _activeBursts.remove(entry);
      }
      anim.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_activeBursts.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              for (final burst in _activeBursts)
                AnimatedBuilder(
                  animation: burst.anim,
                  builder: (context, _) {
                    final rawT = burst.anim.value;
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (final p in burst.particles)
                          _buildParticle(p, rawT, w, h),
                      ],
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildParticle(_HeartParticle p, double rawT, double w, double h) {
    final t = ((rawT - p.delay) / (1.0 - p.delay)).clamp(0.0, 1.0);
    if (t <= 0.0 || t >= 1.0) return const SizedBox.shrink();

    final easedY = Curves.easeOutCubic.transform(t);
    final y = h - 76 - easedY * (h * 0.78 * p.speed);
    final x = (p.startXFraction * w) +
        math.sin(t * math.pi * 3.2 + p.swayPhase) * p.swayAmplitude;

    final scale = t < 0.16
        ? Curves.easeOutBack.transform(t / 0.16)
        : (1.0 - (t - 0.16) * 0.25);
    final opacity = t < 0.12
        ? (t / 0.12)
        : (t > 0.72 ? (1.0 - (t - 0.72) / 0.28) : 1.0);

    return Positioned(
      left: x - p.size / 2,
      top: y - p.size / 2,
      child: Opacity(
        opacity: opacity.clamp(0.0, 1.0),
        child: Transform.rotate(
          angle: p.rotation + math.sin(t * math.pi * 2 + p.swayPhase) * 0.18,
          child: Transform.scale(
            scale: scale.clamp(0.2, 1.35),
            child: Icon(
              CupertinoIcons.heart_fill,
              size: p.size,
              color: p.color,
              shadows: [
                Shadow(
                  color: p.color.withValues(alpha: 0.55),
                  blurRadius: 10,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Decorative corner hearts accent mimicking Instagram's Love message bubble effect.
class LoveBubbleHeartsAccent extends StatelessWidget {
  final bool isMine;
  const LoveBubbleHeartsAccent({super.key, required this.isMine});

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const SizedBox(width: 24, height: 18),
        Positioned(
          top: -6,
          right: isMine ? -4 : null,
          left: isMine ? null : -4,
          child: Icon(
            CupertinoIcons.heart_fill,
            size: 13,
            color: const Color(0xFFFF4D8D),
            shadows: [
              Shadow(
                color: const Color(0xFFFF2D6B).withValues(alpha: 0.65),
                blurRadius: 6,
              ),
            ],
          ),
        ),
        Positioned(
          top: 2,
          right: isMine ? 8 : null,
          left: isMine ? null : 8,
          child: const Icon(
            CupertinoIcons.heart_fill,
            size: 9,
            color: Color(0xFFFFA3C4),
          ),
        ),
      ],
    );
  }
}
