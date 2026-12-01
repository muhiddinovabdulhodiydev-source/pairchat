import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/stealth_security_service.dart';

/// 100% realistic working Calculator disguise:
/// - Normal math (e.g. 24 + 18 =) computes normally with ZERO hint of a hidden app.
/// - Entering 1st PIN (Decoy, default `1111` + `=`) opens innocent "Kundalik Eslatmalar" Notes app.
/// - Entering 2nd PIN (Real po.me, default `2026` + `=`) unlocks the real `po.me` chat.
/// - Long-pressing `=` silently invokes Fingerprint / Face ID if user enabled biometrics.
class StealthCalculatorScreen extends StatefulWidget {
  const StealthCalculatorScreen({super.key});

  @override
  State<StealthCalculatorScreen> createState() => _StealthCalculatorScreenState();
}

class _StealthCalculatorScreenState extends State<StealthCalculatorScreen> {
  String _display = '0';
  String _expression = '';
  double? _firstOperand;
  String? _operator;
  bool _resetNext = false;

  void _onDigit(String digit) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_resetNext || _display == '0') {
        _display = digit == '.' ? '0.' : digit;
        _resetNext = false;
      } else {
        if (digit == '.' && _display.contains('.')) return;
        if (_display.length >= 12) return;
        _display += digit;
      }
    });
  }

  void _onClear() {
    HapticFeedback.selectionClick();
    setState(() {
      _display = '0';
      _expression = '';
      _firstOperand = null;
      _operator = null;
      _resetNext = false;
    });
  }

  void _onToggleSign() {
    if (_display == '0') return;
    setState(() {
      _display = _display.startsWith('-') ? _display.substring(1) : '-$_display';
    });
  }

  void _onPercent() {
    final v = double.tryParse(_display);
    if (v == null) return;
    setState(() {
      _display = _formatNumber(v / 100.0);
    });
  }

  void _onOperator(String op) {
    HapticFeedback.selectionClick();
    final current = double.tryParse(_display);
    if (current == null) return;
    setState(() {
      _firstOperand = current;
      _operator = op;
      _expression = '${_formatNumber(current)} $op';
      _resetNext = true;
    });
  }

  void _onEquals() {
    HapticFeedback.mediumImpact();
    final stealth = context.read<StealthSecurityService>();

    // Check Dual-PIN silently when no pending math operator is active
    if (_operator == null) {
      final unlocked = stealth.tryUnlockWithPin(_display);
      if (unlocked) {
        _onClear();
        return;
      }
    }

    if (_firstOperand == null || _operator == null) return;
    final second = double.tryParse(_display) ?? 0;
    double res = second;
    switch (_operator) {
      case '+':
        res = _firstOperand! + second;
        break;
      case '−':
        res = _firstOperand! - second;
        break;
      case '×':
        res = _firstOperand! * second;
        break;
      case '÷':
        res = second == 0 ? 0 : _firstOperand! / second;
        break;
    }

    setState(() {
      _expression = '${_formatNumber(_firstOperand!)} $_operator ${_formatNumber(second)} =';
      _display = _formatNumber(res);
      _firstOperand = null;
      _operator = null;
      _resetNext = true;
    });
  }

  Future<void> _onHiddenBiometricTrigger() async {
    final stealth = context.read<StealthSecurityService>();
    if (stealth.biometricSupported && stealth.biometricEnabled) {
      HapticFeedback.heavyImpact();
      await stealth.tryUnlockWithBiometrics();
    }
  }

  String _formatNumber(double val) {
    if (val == val.roundToDouble() && val.abs() < 1e12) {
      return val.toInt().toString();
    }
    return val.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      alignment: Alignment.bottomRight,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (_expression.isNotEmpty)
                            Text(
                              _expression,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF8E8E93),
                                fontSize: 22,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          const SizedBox(height: 6),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              _display,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 68,
                                fontWeight: FontWeight.w300,
                                letterSpacing: -1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  _buildRow([
                    _calcBtn('AC', bg: const Color(0xFFA5A5A5), fg: Colors.black, onTap: _onClear),
                    _calcBtn('±', bg: const Color(0xFFA5A5A5), fg: Colors.black, onTap: _onToggleSign),
                    _calcBtn('%', bg: const Color(0xFFA5A5A5), fg: Colors.black, onTap: _onPercent),
                    _calcBtn('÷', bg: const Color(0xFFFF9F0A), fg: Colors.white, onTap: () => _onOperator('÷')),
                  ]),
                  const SizedBox(height: 12),
                  _buildRow([
                    _calcBtn('7', onTap: () => _onDigit('7')),
                    _calcBtn('8', onTap: () => _onDigit('8')),
                    _calcBtn('9', onTap: () => _onDigit('9')),
                    _calcBtn('×', bg: const Color(0xFFFF9F0A), fg: Colors.white, onTap: () => _onOperator('×')),
                  ]),
                  const SizedBox(height: 12),
                  _buildRow([
                    _calcBtn('4', onTap: () => _onDigit('4')),
                    _calcBtn('5', onTap: () => _onDigit('5')),
                    _calcBtn('6', onTap: () => _onDigit('6')),
                    _calcBtn('−', bg: const Color(0xFFFF9F0A), fg: Colors.white, onTap: () => _onOperator('−')),
                  ]),
                  const SizedBox(height: 12),
                  _buildRow([
                    _calcBtn('1', onTap: () => _onDigit('1')),
                    _calcBtn('2', onTap: () => _onDigit('2')),
                    _calcBtn('3', onTap: () => _onDigit('3')),
                    _calcBtn('+', bg: const Color(0xFFFF9F0A), fg: Colors.white, onTap: () => _onOperator('+')),
                  ]),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: _calcBtn('0', wide: true, onTap: () => _onDigit('0')),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: _calcBtn('.', onTap: () => _onDigit('.'))),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _calcBtn(
                          '=',
                          bg: const Color(0xFFFF9F0A),
                          fg: Colors.white,
                          onTap: _onEquals,
                          onLongPress: _onHiddenBiometricTrigger,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRow(List<Widget> buttons) {
    return Row(
      children: [
        for (int i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(child: buttons[i]),
        ],
      ],
    );
  }

  Widget _calcBtn(
    String label, {
    Color bg = const Color(0xFF333333),
    Color fg = Colors.white,
    bool wide = false,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        height: 74,
        alignment: wide ? Alignment.centerLeft : Alignment.center,
        padding: wide ? const EdgeInsets.only(left: 28) : EdgeInsets.zero,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(37),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 30,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

/// Innocent Decoy App opened when the 1st (Decoy) PIN is entered or Panic Escape is triggered.
/// Looks and works like a genuine everyday personal Notes app ("Kundalik Eslatmalar")
/// with zero trace of `po.me`.
class DecoyNotesScreen extends StatelessWidget {
  const DecoyNotesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final stealth = context.watch<StealthSecurityService>();

    return Theme(
      data: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFF59E0B)),
        scaffoldBackgroundColor: const Color(0xFFFFFBEB),
      ),
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: const Color(0xFFFEF3C7),
          title: const Text(
            'Kundalik Eslatmalar',
            style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF78350F)),
          ),
          actions: [
            IconButton(
              tooltip: 'Kalkulyatorga qaytish',
              onPressed: () => stealth.lockToCalculator(),
              icon: const Icon(CupertinoIcons.number_square, color: Color(0xFF92400E)),
            ),
          ],
        ),
        body: stealth.decoyNotes.isEmpty
            ? const Center(
                child: Text(
                  'Hali eslatmalar yo‘q. + tugmasi orqali qo‘shing.',
                  style: TextStyle(color: Color(0xFF92400E)),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.all(14),
                itemCount: stealth.decoyNotes.length,
                itemBuilder: (context, idx) {
                  final note = stealth.decoyNotes[idx];
                  return Card(
                    color: Colors.white,
                    elevation: 0,
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: const BorderSide(color: Color(0xFFFDE68A)),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                      title: Text(
                        note.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2937),
                        ),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          note.body,
                          style: const TextStyle(color: Color(0xFF4B5563), height: 1.35),
                        ),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, color: Colors.grey),
                        onPressed: () => stealth.deleteDecoyNote(note.id),
                      ),
                    ),
                  );
                },
              ),
        floatingActionButton: FloatingActionButton(
          backgroundColor: const Color(0xFFF59E0B),
          foregroundColor: Colors.white,
          onPressed: () => _showAddNoteDialog(context, stealth),
          child: const Icon(Icons.add),
        ),
      ),
    );
  }

  Future<void> _showAddNoteDialog(
    BuildContext context,
    StealthSecurityService stealth,
  ) async {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Yangi eslatma'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Sarlavha'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: bodyCtrl,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Matn'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
          FilledButton(
            onPressed: () async {
              await stealth.addDecoyNote(titleCtrl.text, bodyCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Saqlash'),
          ),
        ],
      ),
    );
  }
}
