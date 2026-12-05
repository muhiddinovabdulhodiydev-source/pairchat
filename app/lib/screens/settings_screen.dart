import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/stealth_security_service.dart';
import '../theme/liquid_glass_theme.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final stealth = context.watch<StealthSecurityService>();
    final apple = state.isAppleLiquidGlass;
    final user = state.currentUser;
    final textColor = apple ? Colors.white : const Color(0xFF111827);
    final subColor = apple ? Colors.white70 : const Color(0xFF6B7280);

    return ListView(
      padding: EdgeInsets.fromLTRB(14, 12, 14, apple ? 110 : 24),
      children: [
        ShaderMask(
          shaderCallback: (bounds) => LinearGradient(
            colors: apple
                ? const [Color(0xFFFF6B9D), Color(0xFFC850C0)]
                : const [Color(0xFFE91E63), Color(0xFFC2185B)],
          ).createShader(bounds),
          child: const Text(
            'Sozlamalar',
            style: TextStyle(
              fontSize: 29,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (user != null)
          AdaptiveCard(
            isApple: apple,
            appleRadius: 22,
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                UserAvatar(
                  initials: user.initials,
                  colorHex: user.avatarColor,
                  size: 54,
                  online: true,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user.displayName,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                        ),
                      ),
                      Text(
                        '@${user.username} • ${user.isSuperadmin ? 'SUPERADMIN' : 'Foydalanuvchi'}',
                        style: TextStyle(fontSize: 12.5, color: subColor),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        // Maximum Stealth / Dual-PIN / Biometrics Security Card
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    apple ? CupertinoIcons.eye_slash_fill : Icons.security_rounded,
                    color: const Color(0xFFFF2D6B),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Yashirin rejim & Ikki parol (Stealth)',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: textColor),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF30D158).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'HIMOYALANGAN',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF30D158),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '• Ilova har doim oddiy Kalkulyator bo‘lib ochiladi.\n'
                '• 1-chi parol (${stealth.decoyPin}=) -> begonalar uchun oddiy "Kundalik Eslatmalar" ochiladi.\n'
                '• po.me paroli (${stealth.realPin}=) -> faqat sizning yashirin po.me chatingiz ochiladi.\n'
                '• Chat tepasini 2 marta bosish yoki 👁 tugmasi -> bir zumda Eslatmalarga yashiradi.',
                style: TextStyle(fontSize: 12.2, height: 1.4, color: subColor),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Ekran o‘chganda darhol yashirish', style: TextStyle(color: textColor, fontSize: 14)),
                subtitle: Text('Ilovadan chiqishingiz bilan Kalkulyatorga qaytadi', style: TextStyle(color: subColor, fontSize: 12)),
                value: stealth.autoLockOnPause,
                onChanged: (v) => stealth.setAutoLockOnPause(v),
              ),
              if (stealth.biometricSupported)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Barmoq izi / Face ID bilan ochish', style: TextStyle(color: textColor, fontSize: 14)),
                  subtitle: Text('Kalkulyatorda "=" tugmasini uzoq bosib kiriladi', style: TextStyle(color: subColor, fontSize: 12)),
                  value: stealth.biometricEnabled,
                  onChanged: (v) => stealth.setBiometricEnabled(v),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _showEditPinsDialog(context, stealth),
                      icon: const Icon(Icons.pin_rounded, size: 17),
                      label: const Text('Parollarni sozlash', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => stealth.lockToCalculator(),
                      icon: const Icon(Icons.lock_rounded, size: 17),
                      label: const Text('Hozir yashirish', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Always-on background location card
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    apple ? CupertinoIcons.location_circle_fill : Icons.my_location_rounded,
                    color: state.backgroundServiceActive
                        ? const Color(0xFF30D158)
                        : Colors.orangeAccent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Orqa fon lokatsiya rejimi',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                        color: textColor,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (state.backgroundServiceActive
                              ? const Color(0xFF30D158)
                              : Colors.orange)
                          .withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      state.backgroundServiceActive ? 'FAOL' : 'O‘CHIQ',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: state.backgroundServiceActive
                            ? const Color(0xFF30D158)
                            : Colors.orange,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Ilova yopilganda yoki ekran qulflanganda ham lokatsiya orqa fonda ishlayveradi. '
                'Orqa fon rejimi FAQAT telefon butunlay o‘chganda (power off) to‘xtaydi.',
                style: TextStyle(fontSize: 12.5, height: 1.35, color: subColor),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () async {
                    final ok = await state.startLocationTracking(requestPermissions: true);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            ok
                                ? 'Orqa fon lokatsiyasi yoqildi! Telefon butunlay o‘chguncha faol turadi.'
                                : 'Lokatsiya ruxsati ("Har doim") berilishi kerak.',
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.gps_fixed_rounded, size: 18),
                  label: const Text('Orqa fon GPS ruxsatini yoqish'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildCameraConsentCard(context, state, apple, textColor, subColor),
        const SizedBox(height: 12),
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                apple ? CupertinoIcons.person_badge_plus : Icons.admin_panel_settings_rounded,
                color: const Color(0xFF0A84FF),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Juftlikni faqat Superadmin ochadi yoki bekor qiladi. '
                  'Juftlik faol bo‘lguncha siz uni bloklay olmaysiz.',
                  style: TextStyle(fontSize: 12.5, height: 1.4, color: subColor),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Encrypted single-file .pomev Vault card
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    apple ? CupertinoIcons.lock_shield_fill : Icons.enhanced_encryption_rounded,
                    color: const Color(0xFF0A84FF),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Shifrlangan yagona ombor (.pomev)',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: textColor),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0A84FF).withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'POMEV1 AEAD',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0A84FF),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Barcha chat yozishmalari, ovozli xabarlar va rasmlar bitta maxsus `pome_vault.pomev` faylida '
                'ChaCha20-Poly1305 AEAD + Android Keystore/iOS Keychain kaliti bilan shifrlanib saqlanadi. '
                'Boshqa ilovalar yoki 3-shaxs faylni ochib o‘qiy olmaydi. Hech narsa bir martalik emas!',
                style: TextStyle(fontSize: 12.2, height: 1.35, color: subColor),
              ),
              if (state.vaultStats != null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _vaultBadge(apple, 'Yozishmalar: ${state.vaultStats!.messagesCount}'),
                    _vaultBadge(apple, 'Rasmlar: ${state.vaultStats!.imagesCount}'),
                    _vaultBadge(apple, 'Audio: ${state.vaultStats!.audiosCount}'),
                    _vaultBadge(
                      apple,
                      'Hajm: ${(state.vaultStats!.totalBytes / 1024).toStringAsFixed(1)} KB',
                    ),
                    _vaultBadge(
                      apple,
                      'Tezlik: ${state.vaultStats!.lastDecodeMs.toStringAsFixed(2)} ms',
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    apple ? CupertinoIcons.cloud_fill : Icons.cloud_done_rounded,
                    size: 17,
                    color: state.firebaseStorageConfigured
                        ? const Color(0xFF30D158)
                        : Colors.orangeAccent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      state.firebaseStorageConfigured
                          ? 'Firebase Storage FAOL (${state.firebaseBucketName ?? 'ulangan'})'
                          : 'Firebase Storage: service-account.json ulanishi kutilmoqda',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: state.firebaseStorageConfigured
                            ? const Color(0xFF30D158)
                            : Colors.orangeAccent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () async {
                        try {
                          final msg = await state.backupVaultToFirebase();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(e.toString())));
                          }
                        }
                      },
                      icon: const Icon(Icons.cloud_upload_rounded, size: 17),
                      label: const Text('Firebase zaxira', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          await state.restoreVaultFromFirebase();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('.pomev ombor Firebase’dan tiklandi!')),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(e.toString())));
                          }
                        }
                      },
                      icon: const Icon(Icons.cloud_download_rounded, size: 17),
                      label: const Text('Tiklash', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Couple Mood selector card
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Hozirgi kayfiyatim (sherigimga ko‘rinadi)',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: textColor),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  'Seni sog‘indim ❤️',
                  'Uydaman 🏠',
                  'Yo‘ldaman 🚗',
                  'Ishdaman 💼',
                  'Uxlayapman 🌙',
                ].map((mood) {
                  final selected = user?.mood == mood;
                  return ChoiceChip(
                    label: Text(mood),
                    selected: selected,
                    onSelected: (_) => state.updateMyMood(selected ? null : mood),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Design mode card
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Dizayn rejimi',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: textColor),
              ),
              const SizedBox(height: 4),
              Text(
                'Avtomatik rejimda iPhone (Apple) uchun original Liquid Glass, Android uchun esa oddiy Material 3 dizayn ishlaydi.',
                style: TextStyle(fontSize: 12.5, color: subColor),
              ),
              const SizedBox(height: 10),
              SegmentedButton<DesignMode>(
                segments: const [
                  ButtonSegment(value: DesignMode.auto, label: Text('Avto')),
                  ButtonSegment(value: DesignMode.appleLiquidGlass, label: Text('iOS Glass')),
                  ButtonSegment(value: DesignMode.androidStandard, label: Text('Android')),
                ],
                selected: {state.designMode},
                onSelectionChanged: (s) => state.setDesignMode(s.first),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Security & Server
        AdaptiveCard(
          isApple: apple,
          appleRadius: 22,
          child: Column(
            children: [
              ListTile(
                leading: Icon(apple ? CupertinoIcons.lock : Icons.lock_outline, color: textColor),
                title: Text('Parolni almashtirish', style: TextStyle(color: textColor)),
                trailing: Icon(Icons.chevron_right, color: subColor),
                onTap: () => _showChangePasswordDialog(context, state),
              ),
              Divider(height: 1, color: apple ? Colors.white12 : Colors.grey.shade200),
              ListTile(
                leading: Icon(apple ? CupertinoIcons.globe : Icons.dns_outlined, color: textColor),
                title: Text('Server rejimi', style: TextStyle(color: textColor)),
                subtitle: Text(
                  state.useFirebaseOnly ? 'Firebase (Serversiz • E2E)' : state.serverUrl,
                  style: TextStyle(color: subColor, fontSize: 12),
                ),
              ),
              Divider(height: 1, color: apple ? Colors.white12 : Colors.grey.shade200),
              ListTile(
                leading: const Icon(Icons.logout_rounded, color: Colors.redAccent),
                title: const Text('Chiqish', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600)),
                onTap: () => state.logout(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatConsentDate(DateTime? dt) {
    if (dt == null) return '—';
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final h = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$d.$m.${dt.year} $h:$min';
  }

  Widget _buildCameraConsentCard(
    BuildContext context,
    AppState state,
    bool apple,
    Color textColor,
    Color subColor,
  ) {
    final partner = state.chats.isNotEmpty ? state.chats.first.partner : null;
    if (partner == null) return const SizedBox.shrink();
    final grant = state.myCameraGrants[partner.id];
    final active = grant?.active == true;
    final statusLabel = active ? 'ALLOWED' : (grant != null ? 'MUDDAT TUGAN' : 'RUXSAT YO‘Q');
    final statusColor = active
        ? const Color(0xFF30D158)
        : (grant != null ? Colors.orange : Colors.grey);
    final until = grant?.allowedUntil?.toLocal();
    final last = grant?.lastActivationAt?.toLocal();

    return AdaptiveCard(
      isApple: apple,
      appleRadius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                apple ? CupertinoIcons.videocam_fill : Icons.videocam_rounded,
                color: const Color(0xFFFF2D6B),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Kamera + mikrofon ruxsati (1 yil)',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: textColor),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            active
                ? '${partner.displayName} ${_formatConsentDate(until)} gacha kamerangiz va '
                    'mikrofoningizga har safar ruxsat so‘ramasdan ulanishi mumkin. '
                    'Faqat ilova ochiqligida ishlaydi.'
                : grant != null
                    ? '1 yillik ruxsat muddati tugagan. Yangilansa, ${partner.displayName} yana '
                        'kamera va mikrofonga ruxsat so‘ramasdan ulana oladi.'
                    : '${partner.displayName} kamera va mikrofoningizga avtomatik ulanishi uchun '
                        '1 yillik ruxsat berishingiz mumkin. Ruxsat berilmasa, har safar so‘rov keladi.',
            style: TextStyle(fontSize: 12.3, height: 1.4, color: subColor),
          ),
          if (grant != null) ...[
            const SizedBox(height: 8),
            Text(
              'Amal qiladi: ${_formatConsentDate(until)}',
              style: TextStyle(fontSize: 12, color: subColor),
            ),
            if (last != null)
              Text(
                'Oxirgi avtomatik ulanish: ${_formatConsentDate(last)}',
                style: TextStyle(fontSize: 12, color: subColor),
              ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => _grantCameraConsent(context, state, partner),
                icon: const Icon(Icons.videocam_rounded, size: 18),
                label: Text(active ? '1 yilga yangilash' : '1 yilga ruxsat berish'),
              ),
              if (grant != null)
                OutlinedButton.icon(
                  onPressed: () => _revokeCameraConsent(context, state, partner),
                  icon: const Icon(Icons.block_rounded, size: 18),
                  label: const Text('Bekor qilish'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _grantCameraConsent(BuildContext context, AppState state, UserModel partner) async {
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('1 yillik kamera ruxsati'),
        content: Text(
          'Sizning kamerangiz va mikrofoningizni ilova faol (ochiq) vaqtida '
          '${partner.displayName} ishlatishga rozimisiz?\n\n'
          'Rozilik 1 yil (365 kun) amal qiladi va Firebase da saqlanadi. Kamera va mikrofon faqat ilova ochiq '
          '(oldi planda) bo‘lganda ishlaydi, ekranda qizil "KAMERA + MIKROFON '
          'YOQILGAN" belgisi ko‘rinadi va istalgan payt "To‘xtatish" bilan '
          'o‘chirasiz. Ilovadan chiqsangiz darhol o‘chadi.\n\n'
          'Ruxsatni istalgan payt bekor qilasiz.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Yo‘q'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ha, 1 yilga'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    try {
      await state.grantCameraConsent(partner.id, days: 365);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('1 yillik kamera ruxsati Firebase ga saqlandi: ALLOWED')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ruxsatni saqlab bo‘lmadi: $e')),
        );
      }
    }
  }

  Future<void> _revokeCameraConsent(BuildContext context, AppState state, UserModel partner) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Kamera ruxsati bekor qilinsinmi?'),
        content: Text(
          '${partner.displayName} endi kamerangizga avtomatik ulana olmaydi. '
          'Keyingi so‘rovlarda har safar sizdan ruxsat so‘raladi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Yo‘q'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Bekor qilish'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await state.revokeCameraConsent(partner.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Kamera ruxsati bekor qilindi')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Bekor qilib bo‘lmadi: $e')),
        );
      }
    }
  }

  Widget _vaultBadge(bool apple, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: apple ? Colors.white.withValues(alpha: 0.10) : const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: apple ? Colors.white : const Color(0xFF1F2937),
        ),
      ),
    );
  }

  Future<void> _showEditPinsDialog(
    BuildContext context,
    StealthSecurityService stealth,
  ) async {
    final decoyCtrl = TextEditingController(text: stealth.decoyPin);
    final realCtrl = TextEditingController(text: stealth.realPin);
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ikki parolni sozlash'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: decoyCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '1-chi parol (Eslatmalar ochiladi)',
                  hintText: 'masalan: 1111',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: realCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'po.me paroli (Haqiqiy chat ochiladi)',
                  hintText: 'masalan: 2026',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
            FilledButton(
              onPressed: () async {
                try {
                  await stealth.updatePins(
                    newRealPin: realCtrl.text,
                    newDecoyPin: decoyCtrl.text,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Yashirin parollar saqlandi!')),
                    );
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                  }
                }
              },
              child: const Text('Saqlash'),
            ),
          ],
        ),
      );
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        decoyCtrl.dispose();
        realCtrl.dispose();
      });
    }
  }

  Future<void> _showChangePasswordDialog(BuildContext context, AppState state) async {
    final curCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Parolni almashtirish'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: curCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Joriy parol'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: newCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Yangi parol'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
            FilledButton(
              onPressed: () async {
                try {
                  await state.changeMyPassword(curCtrl.text, newCtrl.text);
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Parol muvaffaqiyatli yangilandi')),
                    );
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                  }
                }
              },
              child: const Text('Saqlash'),
            ),
          ],
        ),
      );
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        curCtrl.dispose();
        newCtrl.dispose();
      });
    }
  }
}
