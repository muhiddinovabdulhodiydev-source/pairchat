import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Authentic Apple Liquid Glass + Default Instagram Love Theme (po.me):
/// - Romantic crimson-rose, blush-magenta & velvet-plum luminous aurora behind frosted glass
/// - Multi-layer BackdropFilter blur + refractive specular edge highlight
/// - Detached floating glass pill navigation bar & translucent Love capsules
class LiquidGlassTheme {
  static const Color lovePrimary = Color(0xFFFF2D6B);
  static const Color loveMagenta = Color(0xFFE6247A);
  static const Color loveBlush = Color(0xFFFF7EB3);
  static const Color loveViolet = Color(0xFFC850C0);
  static const Color accentBlue = Color(0xFFFF2D6B); // Default Love Theme primary
  static const Color accentCyan = Color(0xFFFF85B3);
  static const Color accentMint = Color(0xFF30D158);
  static const Color accentRose = Color(0xFFFF375F);
  static const Color accentIndigo = Color(0xFFAF52DE);

  static const LinearGradient loveBubbleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      Color(0xFFFF3B7F),
      Color(0xFFE91E63),
      Color(0xFFC2185B),
    ],
  );

  static ThemeData buildIosTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: '.SF Pro Text',
      scaffoldBackgroundColor: const Color(0xFF140814),
      colorScheme: const ColorScheme.dark(
        primary: lovePrimary,
        secondary: loveBlush,
        surface: Color(0xFF210F22),
        onSurface: Colors.white,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xCC35132C),
        contentTextStyle: const TextStyle(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
    );
  }

  /// Standard, crisp Material 3 Android theme with Default Instagram Love Theme ("android uchun oddiy + love theme").
  static ThemeData buildAndroidTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFFE91E63),
        primary: const Color(0xFFE91E63),
        secondary: const Color(0xFFFF4D8D),
        brightness: Brightness.light,
      ),
      scaffoldBackgroundColor: const Color(0xFFFFF5F8),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFFFF0F5),
        foregroundColor: Color(0xFF2D0A1B),
        elevation: 0,
        scrolledUnderElevation: 1,
        centerTitle: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFFFFF0F5),
        indicatorColor: const Color(0xFFFFD6E5),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Color(0xFFFAD2E1)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFF5BDD3)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFF5BDD3)),
        ),
      ),
    );
  }
}

/// Luminous Love Theme aurora mesh backdrop that lets Apple Liquid Glass surfaces refract rose & violet light.
class LiquidGlassBackdrop extends StatelessWidget {
  final Widget child;
  const LiquidGlassBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1F0A1D),
            Color(0xFF2E0D28),
            Color(0xFF1B0B24),
            Color(0xFF120614),
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Top-left luminous rose-pink orb
          Positioned(
            top: -90,
            left: -60,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFFFF2D6B).withValues(alpha: 0.42),
                    const Color(0xFFFF2D6B).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
          // Right-middle magenta-orchid aurora glow
          Positioned(
            top: 210,
            right: -100,
            child: Container(
              width: 310,
              height: 310,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFFC850C0).withValues(alpha: 0.34),
                    const Color(0xFFC850C0).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
          // Bottom-left warm peach-rose reflection
          Positioned(
            bottom: -110,
            left: -40,
            child: Container(
              width: 280,
              height: 280,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFFFF6B9D).withValues(alpha: 0.28),
                    const Color(0xFFFF6B9D).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// Core Apple Liquid Glass surface:
/// - Gaussian refractive blur (BackdropFilter)
/// - Luminous translucent top-to-bottom tint
/// - Directional specular white highlight border (top-left bright rim)
/// - Soft depth shadow
class LiquidGlassSurface extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double blurSigma;
  final Color? tintColor;
  final double opacity;

  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 24,
    this.padding,
    this.margin,
    this.blurSigma = 26,
    this.tintColor,
    this.opacity = 0.14,
  });

  @override
  Widget build(BuildContext context) {
    final baseTint = tintColor ?? Colors.white;
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(borderRadius),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  baseTint.withValues(alpha: opacity + 0.08),
                  baseTint.withValues(alpha: opacity * 0.55),
                  baseTint.withValues(alpha: opacity + 0.02),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.28),
                width: 1.0,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Adaptive container: renders authentic Liquid Glass on Apple iOS,
/// or clean standard Material Card on Android.
class AdaptiveCard extends StatelessWidget {
  final bool isApple;
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double appleRadius;

  const AdaptiveCard({
    super.key,
    required this.isApple,
    required this.child,
    this.padding,
    this.margin,
    this.appleRadius = 24,
  });

  @override
  Widget build(BuildContext context) {
    if (isApple) {
      return LiquidGlassSurface(
        borderRadius: appleRadius,
        padding: padding,
        margin: margin,
        child: child,
      );
    }
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      padding: padding,
      child: child,
    );
  }
}

/// Detached floating iOS 26 Liquid Glass Pill Navigation Bar.
class LiquidGlassPillNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;
  final List<({IconData icon, String label})> items;

  const LiquidGlassPillNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
        child: LiquidGlassSurface(
          borderRadius: 34,
          blurSigma: 30,
          opacity: 0.16,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: List.generate(items.length, (index) {
              final item = items[index];
              final selected = index == currentIndex;
              return Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onTap(index);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      color: selected
                          ? Colors.white.withValues(alpha: 0.22)
                          : Colors.transparent,
                      border: selected
                          ? Border.all(color: Colors.white.withValues(alpha: 0.32), width: 0.8)
                          : null,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          item.icon,
                          size: 22,
                          color: selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.62),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                            color: selected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.64),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

Color parseHexColor(String hex) {
  final cleaned = hex.replaceAll('#', '');
  if (cleaned.length == 6) {
    final val = int.tryParse('FF$cleaned', radix: 16);
    if (val != null) return Color(val);
  }
  return const Color(0xFF0A84FF);
}

class UserAvatar extends StatelessWidget {
  final String initials;
  final String colorHex;
  final double size;
  final bool online;

  const UserAvatar({
    super.key,
    required this.initials,
    required this.colorHex,
    this.size = 44,
    this.online = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = parseHexColor(colorHex);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [color, color.withValues(alpha: 0.72)],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.35), width: 1.2),
          ),
          alignment: Alignment.center,
          child: Text(
            initials,
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: size * 0.36,
            ),
          ),
        ),
        if (online)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: size * 0.30,
              height: size * 0.30,
              decoration: BoxDecoration(
                color: const Color(0xFF30D158),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
      ],
    );
  }
}

/// Platform-aware icons helper
class AdaptiveIcons {
  static IconData chat(bool apple) =>
      apple ? CupertinoIcons.chat_bubble_2_fill : Icons.chat_rounded;
  static IconData map(bool apple) =>
      apple ? CupertinoIcons.map_pin_ellipse : Icons.location_on_rounded;
  static IconData admin(bool apple) =>
      apple ? CupertinoIcons.shield_lefthalf_fill : Icons.admin_panel_settings_rounded;
  static IconData settings(bool apple) =>
      apple ? CupertinoIcons.slider_horizontal_3 : Icons.settings_rounded;
  static IconData send(bool apple) =>
      apple ? CupertinoIcons.arrow_up_circle_fill : Icons.send_rounded;
  static IconData pin(bool apple) =>
      apple ? CupertinoIcons.location_fill : Icons.my_location_rounded;
}
