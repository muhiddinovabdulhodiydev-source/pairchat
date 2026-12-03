import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme/liquid_glass_theme.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  late final TextEditingController _serverCtrl;
  bool _obscure = true;
  bool _showServerField = false;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    _serverCtrl = TextEditingController(text: state.serverUrl);
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _serverCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final state = context.read<AppState>();
    if (state.loading) return;
    final ok = await state.login(
      url: _serverCtrl.text.trim(),
      username: _usernameCtrl.text.trim(),
      password: _passwordCtrl.text,
    );
    if (!ok && mounted && state.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(state.errorMessage!)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;

    final formContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(apple ? 22 : 16),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFFF375F), Color(0xFFBF5AF2), Color(0xFF0A84FF)],
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFFF375F).withValues(alpha: 0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Icon(
              apple ? CupertinoIcons.heart_fill : Icons.favorite_rounded,
              color: Colors.white,
              size: 34,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'po.me',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            color: apple ? Colors.white : const Color(0xFF111827),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Sevishganlar uchun yopiq chat & jonli lokatsiya.\nAkkauntlar faqat Superadmin tomonidan ochiladi.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.35,
            color: apple ? Colors.white70 : const Color(0xFF6B7280),
          ),
        ),
        const SizedBox(height: 24),
        _buildField(
          apple: apple,
          controller: _usernameCtrl,
          label: 'Username',
          hint: 'masalan: superadmin yoki ali',
          icon: apple ? CupertinoIcons.person : Icons.person_outline,
        ),
        const SizedBox(height: 12),
        _buildField(
          apple: apple,
          controller: _passwordCtrl,
          label: 'Parol',
          hint: '••••••••',
          icon: apple ? CupertinoIcons.lock : Icons.lock_outline,
          obscure: _obscure,
          suffix: IconButton(
            onPressed: () => setState(() => _obscure = !_obscure),
            icon: Icon(
              _obscure
                  ? (apple ? CupertinoIcons.eye : Icons.visibility_outlined)
                  : (apple ? CupertinoIcons.eye_slash : Icons.visibility_off_outlined),
              size: 20,
              color: apple ? Colors.white70 : Colors.grey,
            ),
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Firebase (Serversiz • E2E)', style: TextStyle(fontSize: 12)),
              selected: state.useFirebaseOnly,
              onSelected: (_) => state.setUseFirebaseOnly(true),
            ),
            ChoiceChip(
              label: const Text('Maxsus Server', style: TextStyle(fontSize: 12)),
              selected: !state.useFirebaseOnly,
              onSelected: (_) => state.setUseFirebaseOnly(false),
            ),
          ],
        ),
        if (!state.useFirebaseOnly) ...[
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => setState(() => _showServerField = !_showServerField),
              icon: Icon(
                apple ? CupertinoIcons.globe : Icons.dns_outlined,
                size: 16,
                color: apple ? const Color(0xFF64D2FF) : Theme.of(context).colorScheme.primary,
              ),
              label: Text(
                _showServerField ? 'Server manzilini yashirish' : 'Server manzili',
                style: TextStyle(
                  fontSize: 12.5,
                  color: apple ? const Color(0xFF64D2FF) : Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ),
          if (_showServerField) ...[
            _buildField(
              apple: apple,
              controller: _serverCtrl,
              label: 'Backend Server URL',
              hint: 'http://192.168.1.10:8080',
              icon: apple ? CupertinoIcons.link : Icons.http,
            ),
            const SizedBox(height: 12),
          ],
        ],
        const SizedBox(height: 10),
        SizedBox(
          height: 50,
          child: apple
              ? CupertinoButton(
                  color: LiquidGlassTheme.accentBlue,
                  borderRadius: BorderRadius.circular(18),
                  onPressed: state.loading ? null : _submit,
                  child: state.loading
                      ? const CupertinoActivityIndicator(color: Colors.white)
                      : const Text(
                          'Kirish',
                          style: TextStyle(fontWeight: FontWeight.w600, color: Colors.white),
                        ),
                )
              : FilledButton(
                  onPressed: state.loading ? null : _submit,
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: state.loading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                        )
                      : const Text('Kirish', style: TextStyle(fontSize: 16)),
                ),
        ),
        const SizedBox(height: 16),
        // Quick theme preview switch on login screen for convenient testing
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            _modeChip(state, DesignMode.appleLiquidGlass, 'iOS Liquid Glass', apple),
            _modeChip(state, DesignMode.androidStandard, 'Android Oddiy', apple),
          ],
        ),
      ],
    );

    final body = Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: AdaptiveCard(
            isApple: apple,
            appleRadius: 30,
            padding: const EdgeInsets.all(24),
            child: formContent,
          ),
        ),
      ),
    );

    if (apple) {
      return Scaffold(
        body: LiquidGlassBackdrop(child: SafeArea(child: body)),
      );
    }
    return Scaffold(
      body: SafeArea(child: body),
    );
  }

  Widget _modeChip(AppState state, DesignMode mode, String label, bool apple) {
    final selected = (mode == DesignMode.appleLiquidGlass && apple) ||
        (mode == DesignMode.androidStandard && !apple);
    return GestureDetector(
      onTap: () => state.setDesignMode(mode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: selected
              ? const Color(0xFF0A84FF).withValues(alpha: apple ? 0.30 : 0.14)
              : (apple ? Colors.white.withValues(alpha: 0.08) : Colors.grey.shade200),
          border: Border.all(
            color: selected
                ? const Color(0xFF0A84FF)
                : (apple ? Colors.white24 : Colors.grey.shade300),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: apple ? Colors.white : const Color(0xFF1F2937),
          ),
        ),
      ),
    );
  }

  Widget _buildField({
    required bool apple,
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
    ValueChanged<String>? onSubmitted,
  }) {
    if (apple) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: TextField(
          controller: controller,
          obscureText: obscure,
          onSubmitted: onSubmitted,
          style: const TextStyle(color: Colors.white, fontSize: 15),
          decoration: InputDecoration(
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            prefixIcon: Icon(icon, color: Colors.white70, size: 20),
            suffixIcon: suffix,
            hintText: '$label ($hint)',
            hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 13.5),
          ),
        ),
      );
    }

    return TextField(
      controller: controller,
      obscureText: obscure,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon),
        suffixIcon: suffix,
      ),
    );
  }
}
