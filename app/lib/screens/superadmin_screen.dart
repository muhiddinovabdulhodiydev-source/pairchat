import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme/liquid_glass_theme.dart';
import 'chat_screen.dart';
import 'full_map_screen.dart';

class SuperadminScreen extends StatefulWidget {
  const SuperadminScreen({super.key});

  @override
  State<SuperadminScreen> createState() => _SuperadminScreenState();
}

class _SuperadminScreenState extends State<SuperadminScreen> {
  int _segment = 0; // 0 = Akkauntlar, 1 = Paralar

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AppState>().refreshAdminOverview();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;
    final textColor = apple ? Colors.white : const Color(0xFF111827);
    final subColor = apple ? Colors.white70 : const Color(0xFF6B7280);

    final normalUsers = state.adminUsers.where((u) => !u.isSuperadmin).toList();
    // Superadmin ham juft (para) bo'la oladi — partner tanlashda ro'yxatga qo'shiladi.
    final pairableUsers = state.adminUsers.toList();
    final onlineCount = normalUsers.where((u) => u.online || (u.location?.isBackground == true)).length;

    return RefreshIndicator(
      onRefresh: state.refreshAdminOverview,
      child: ListView(
        padding: EdgeInsets.fromLTRB(14, 12, 14, apple ? 110 : 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Superadmin paneli',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: textColor,
                      ),
                    ),
                    Text(
                      'Akkaunt ochish, para biriktirish va lokatsiya nazorati',
                      style: TextStyle(fontSize: 12.5, color: subColor),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: state.refreshAdminOverview,
                icon: Icon(
                  apple ? CupertinoIcons.refresh : Icons.refresh_rounded,
                  color: textColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Stats row
          Row(
            children: [
              Expanded(
                child: _statCard(apple, 'Akkauntlar', '${normalUsers.length}', const Color(0xFF0A84FF)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _statCard(apple, 'Faol / GPS', '$onlineCount', const Color(0xFF30D158)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _statCard(apple, 'Paralar', '${state.adminPairs.length}', const Color(0xFFBF5AF2)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Action buttons
          Row(
            children: [
              Expanded(
                child: apple
                    ? CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        color: LiquidGlassTheme.accentBlue,
                        borderRadius: BorderRadius.circular(18),
                        onPressed: () => _showCreateUserDialog(context, state, pairableUsers),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(CupertinoIcons.person_badge_plus, size: 18, color: Colors.white),
                            SizedBox(width: 6),
                            Text('Akkaunt ochish',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                          ],
                        ),
                      )
                    : FilledButton.icon(
                        onPressed: () => _showCreateUserDialog(context, state, pairableUsers),
                        icon: const Icon(Icons.person_add_rounded, size: 18),
                        label: const Text('Akkaunt ochish'),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: apple
                    ? CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        color: LiquidGlassTheme.accentIndigo,
                        borderRadius: BorderRadius.circular(18),
                        onPressed: pairableUsers.length < 2
                            ? null
                            : () => _showCreatePairDialog(context, state, pairableUsers),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(CupertinoIcons.heart_fill, size: 18, color: Colors.white),
                            SizedBox(width: 6),
                            Text('Para ulash',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                          ],
                        ),
                      )
                    : FilledButton.tonalIcon(
                        onPressed: pairableUsers.length < 2
                            ? null
                            : () => _showCreatePairDialog(context, state, pairableUsers),
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: const Text('Para ulash'),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Segment switch
          SegmentedButton<int>(
            segments: [
              ButtonSegment(value: 0, label: Text('Akkauntlar (${normalUsers.length})')),
              ButtonSegment(value: 1, label: Text('Paralar (${state.adminPairs.length})')),
            ],
            selected: {_segment},
            onSelectionChanged: (s) => setState(() => _segment = s.first),
          ),
          const SizedBox(height: 12),
          if (_segment == 0)
            ..._buildUsersList(context, state, normalUsers, apple, textColor, subColor)
          else
            ..._buildPairsList(context, state, apple, textColor, subColor),
        ],
      ),
    );
  }

  Widget _statCard(bool apple, String label, String value, Color accent) {
    return AdaptiveCard(
      isApple: apple,
      appleRadius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: apple ? Colors.white70 : const Color(0xFF6B7280),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildUsersList(
    BuildContext context,
    AppState state,
    List<UserModel> users,
    bool apple,
    Color textColor,
    Color subColor,
  ) {
    if (users.isEmpty) {
      return [
        AdaptiveCard(
          isApple: apple,
          padding: const EdgeInsets.all(24),
          child: Text(
            'Hali birorta foydalanuvchi akkaunti ochilmagan. Yuqoridagi "Akkaunt ochish" tugmasini bosing.',
            textAlign: TextAlign.center,
            style: TextStyle(color: subColor),
          ),
        ),
      ];
    }

    return users.map((user) {
      final loc = state.locationOf(user.id) ?? user.location;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: AdaptiveCard(
          isApple: apple,
          appleRadius: 20,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  UserAvatar(
                    initials: user.initials,
                    colorHex: user.avatarColor,
                    size: 44,
                    online: user.online || (loc?.isBackground == true),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                user.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15.5,
                                  color: textColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (!user.active)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.redAccent.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text(
                                  'Bloklangan',
                                  style: TextStyle(color: Colors.redAccent, fontSize: 10.5),
                                ),
                              ),
                          ],
                        ),
                        Text(
                          '@${user.username} • ${loc != null ? (loc.isBackground ? 'GPS orqa fonda faol' : 'GPS: ${formatRelativeTimeUz(loc.updatedAt)}') : 'GPS hali yo‘q'}',
                          style: TextStyle(fontSize: 12, color: subColor),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    iconColor: subColor,
                    onSelected: (action) async {
                      try {
                        if (action == 'chat') {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => ChatScreen(partner: user)),
                          );
                        } else if (action == 'invite_pair') {
                          await state.sendPairInvite(user.id, label: '${state.currentUser?.displayName ?? 'Juft'} ❤️ ${user.displayName}');
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('${user.displayName} ga ochiq rozilik bilan juft bo‘lish taklifi yuborildi!')),
                            );
                          }
                        } else if (action == 'map') {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => FullMapScreen(focusPartner: user)),
                          );
                        } else if (action == 'password') {
                          _showResetPasswordDialog(context, state, user);
                        } else if (action == 'toggle_active') {
                          await state.adminUpdateUser(user.id, active: !user.active);
                        } else if (action == 'delete') {
                          await state.adminDeleteUser(user.id);
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(e.toString())),
                          );
                        }
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'chat', child: Text('Suhbat ochish')),
                      if (!state.useFirebaseOnly)
                        const PopupMenuItem(value: 'invite_pair', child: Text('Juft bo‘lish taklifi yuborish')),
                      const PopupMenuItem(value: 'map', child: Text('Lokatsiyani xaritada ko‘rish')),
                      if (!state.useFirebaseOnly)
                        const PopupMenuItem(value: 'password', child: Text('Parolni almashtirish')),
                      PopupMenuItem(
                        value: 'toggle_active',
                        child: Text(user.active ? 'Bloklash' : 'Blokdan chiqarish'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('O‘chirish', style: TextStyle(color: Colors.redAccent)),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }).toList();
  }

  List<Widget> _buildPairsList(
    BuildContext context,
    AppState state,
    bool apple,
    Color textColor,
    Color subColor,
  ) {
    if (state.adminPairs.isEmpty) {
      return [
        AdaptiveCard(
          isApple: apple,
          padding: const EdgeInsets.all(24),
          child: Text(
            'Hali birorta para biriktirilmagan. Kamida 2 ta akkaunt ochib, "Para ulash" tugmasi orqali ularni bog‘lang.',
            textAlign: TextAlign.center,
            style: TextStyle(color: subColor),
          ),
        ),
      ];
    }

    return state.adminPairs.map((pair) {
      final a = pair.userA;
      final b = pair.userB;
      final locA = a != null ? (state.locationOf(a.id) ?? a.location) : null;
      final locB = b != null ? (state.locationOf(b.id) ?? b.location) : null;
      final dist = (locA != null && locB != null)
          ? LocationPoint.formatDistance(locA.distanceMetersTo(locB))
          : null;

      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: AdaptiveCard(
          isApple: apple,
          appleRadius: 20,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              if (a != null)
                UserAvatar(initials: a.initials, colorHex: a.avatarColor, size: 38, online: a.online),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.favorite_rounded, color: Color(0xFFFF375F), size: 18),
              ),
              if (b != null)
                UserAvatar(initials: b.initials, colorHex: b.avatarColor, size: 38, online: b.online),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pair.label.isNotEmpty
                          ? pair.label
                          : '${a?.displayName ?? '?'} & ${b?.displayName ?? '?'}',
                      style: TextStyle(fontWeight: FontWeight.w700, color: textColor),
                    ),
                    Text(
                      dist != null
                          ? 'Orasidagi masofa: $dist'
                          : '@${a?.username ?? ''} ↔ @${b?.username ?? ''}',
                      style: TextStyle(fontSize: 12, color: subColor),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Parani ajratish',
                onPressed: () async {
                  try {
                    await state.adminDeletePair(pair.id);
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                    }
                  }
                },
                icon: const Icon(Icons.link_off_rounded, color: Colors.redAccent),
              ),
            ],
          ),
        ),
      );
    }).toList();
  }

  Future<void> _showCreateUserDialog(
    BuildContext context,
    AppState state,
    List<UserModel> existingUsers,
  ) async {
    final usernameCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    String? selectedPartnerId;

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModalState) => AlertDialog(
            title: const Text('Yangi akkaunt ochish'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Ism (ko‘rinadigan nom)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: usernameCtrl,
                    decoration: const InputDecoration(labelText: 'Username (login)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: passCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: state.useFirebaseOnly ? 'Parol (kamida 6 belgi)' : 'Parol (kamida 4 belgi)',
                    ),
                  ),
                  if (existingUsers.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      initialValue: selectedPartnerId,
                      decoration: const InputDecoration(labelText: 'Sherik (para) biriktirish (ixtiyoriy)'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Hozircha yo‘q')),
                        ...existingUsers.map(
                          (u) => DropdownMenuItem<String?>(
                            value: u.id,
                            child: Text('${u.displayName} (@${u.username})'),
                          ),
                        ),
                      ],
                      onChanged: (v) => setModalState(() => selectedPartnerId = v),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
              FilledButton(
                onPressed: () async {
                  final uname = usernameCtrl.text.trim();
                  final minPass = state.useFirebaseOnly ? 6 : 4;
                  if (uname.isEmpty || passCtrl.text.length < minPass) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Username va kamida $minPass belgili parol kiriting')),
                    );
                    return;
                  }
                  try {
                    await state.adminCreateUser(
                      username: uname,
                      displayName: nameCtrl.text.trim().isEmpty ? uname : nameCtrl.text.trim(),
                      password: passCtrl.text,
                      partnerId: selectedPartnerId,
                    );
                    if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                    }
                  }
                },
                child: const Text('Ochish'),
              ),
            ],
          ),
        ),
      );
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        usernameCtrl.dispose();
        nameCtrl.dispose();
        passCtrl.dispose();
      });
    }
  }

  Future<void> _showCreatePairDialog(
    BuildContext context,
    AppState state,
    List<UserModel> users,
  ) async {
    String userA = users.first.id;
    String userB = users.length > 1 ? users[1].id : users.first.id;
    final labelCtrl = TextEditingController();

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModalState) => AlertDialog(
            title: const Text('Ikki kishini para qilib ulash'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: userA,
                  decoration: const InputDecoration(labelText: '1-foydalanuvchi'),
                  items: users
                      .map((u) => DropdownMenuItem(value: u.id, child: Text('${u.displayName} (@${u.username})')))
                      .toList(),
                  onChanged: (v) => setModalState(() => userA = v ?? userA),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: userB,
                  decoration: const InputDecoration(labelText: '2-foydalanuvchi (sherigi)'),
                  items: users
                      .map((u) => DropdownMenuItem(value: u.id, child: Text('${u.displayName} (@${u.username})')))
                      .toList(),
                  onChanged: (v) => setModalState(() => userB = v ?? userB),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(labelText: 'Para nomi (ixtiyoriy)'),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
              FilledButton(
                onPressed: () async {
                  if (userA == userB) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('2 ta har xil foydalanuvchini tanlang')),
                    );
                    return;
                  }
                  try {
                    await state.adminCreatePair(userA, userB, label: labelCtrl.text.trim());
                    if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                    }
                  }
                },
                child: const Text('Ulash'),
              ),
            ],
          ),
        ),
      );
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        labelCtrl.dispose();
      });
    }
  }

  Future<void> _showResetPasswordDialog(
    BuildContext context,
    AppState state,
    UserModel user,
  ) async {
    final passCtrl = TextEditingController();
    final minPass = state.useFirebaseOnly ? 6 : 4;
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${user.displayName} parolini yangilash'),
          content: TextField(
            controller: passCtrl,
            obscureText: true,
            decoration: InputDecoration(labelText: 'Yangi parol (kamida $minPass belgi)'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Bekor qilish')),
            FilledButton(
              onPressed: () async {
                if (passCtrl.text.length < minPass) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Parol kamida $minPass belgidan iborat bo‘lishi kerak')),
                  );
                  return;
                }
                try {
                  await state.adminUpdateUser(user.id, password: passCtrl.text);
                  if (ctx.mounted) Navigator.pop(ctx);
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
        passCtrl.dispose();
      });
    }
  }
}
