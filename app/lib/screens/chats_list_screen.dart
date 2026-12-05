import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme/liquid_glass_theme.dart';
import 'chat_screen.dart';

class ChatsListScreen extends StatelessWidget {
  const ChatsListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;
    final textColor = apple ? Colors.white : const Color(0xFF111827);
    final subColor = apple ? Colors.white70 : const Color(0xFF6B7280);

    return RefreshIndicator(
      onRefresh: state.refreshChats,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ShaderMask(
                          shaderCallback: (bounds) => LinearGradient(
                            colors: apple
                                ? const [Color(0xFFFF6B9D), Color(0xFFC850C0)]
                                : const [Color(0xFFE91E63), Color(0xFFC2185B)],
                          ).createShader(bounds),
                          child: const Text(
                            'Suhbatlar',
                            style: TextStyle(
                              fontSize: 29,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.4,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          state.backgroundServiceActive
                              ? 'Orqa fon lokatsiyasi FAOL (telefon o‘chguncha)'
                              : 'Salom, ${state.currentUser?.displayName ?? ''}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: state.backgroundServiceActive
                                ? const Color(0xFF30D158)
                                : subColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Yangilash',
                    onPressed: () {
                      state.refreshChats();
                      state.refreshPairInvites();
                    },
                    icon: Icon(
                      apple ? CupertinoIcons.refresh : Icons.refresh_rounded,
                      color: textColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Explicit, transparent Pair Consent cards (full terms shown clearly!)
          if (state.pendingPairInvites.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
              sliver: SliverList.builder(
                itemCount: state.pendingPairInvites.length,
                itemBuilder: (context, idx) {
                  final inv = state.pendingPairInvites[idx];
                  return AdaptiveCard(
                    isApple: apple,
                    appleRadius: 22,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(CupertinoIcons.heart_circle_fill,
                                color: Color(0xFFFF2D6B), size: 22),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${inv.fromUser?.displayName ?? 'Foydalanuvchi'} juft bo‘lishni taklif qildi',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: textColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          inv.termsSummary,
                          style: TextStyle(fontSize: 12.5, height: 1.35, color: subColor),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () async {
                                  try {
                                    await state.respondToPairInvite(inv.id, accept: false);
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text(e.toString())),
                                      );
                                    }
                                  }
                                },
                                child: const Text('Rad etish'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: FilledButton(
                                onPressed: () async {
                                  try {
                                    await state.respondToPairInvite(inv.id, accept: true);
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text(e.toString())),
                                      );
                                    }
                                  }
                                },
                                child: const Text('Roziman'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          if (state.chats.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: AdaptiveCard(
                    isApple: apple,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          apple ? CupertinoIcons.person_2_fill : Icons.people_outline_rounded,
                          size: 46,
                          color: subColor,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          state.isSuperadmin
                              ? 'Hali foydalanuvchilar yaratilmagan'
                              : 'Hali sizga sherik (para) biriktirilmagan',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: textColor,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          state.isSuperadmin
                              ? 'Superadmin bo‘limiga o‘tib yangi akkauntlar oching va paralar yarating.'
                              : 'Superadmin sizni sherigingiz bilan biriktirishi bilan suhbat va lokatsiya shu yerda ko‘rinadi.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: subColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(12, 4, 12, apple ? 104 : 20),
              sliver: SliverList.builder(
                itemCount: state.chats.length,
                itemBuilder: (context, index) {
                  final chat = state.chats[index];
                  final partner = chat.partner;
                  final partnerLoc = state.locationOf(partner.id) ?? partner.location;
                  final myLoc = state.myLocation;
                  final dist = (partnerLoc != null && myLoc != null)
                      ? LocationPoint.formatDistance(myLoc.distanceMetersTo(partnerLoc))
                      : null;

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: AdaptiveCard(
                      isApple: apple,
                      appleRadius: 22,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(apple ? 22 : 14),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ChatScreen(partner: partner),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              UserAvatar(
                                initials: partner.initials,
                                colorHex: partner.avatarColor,
                                size: 50,
                                online: partner.online || (partnerLoc?.isBackground == true),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            partner.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600,
                                              color: textColor,
                                            ),
                                          ),
                                        ),
                                        if (chat.lastMessage != null)
                                          Text(
                                            formatRelativeTimeUz(chat.lastMessage!.createdAt),
                                            style: TextStyle(fontSize: 11.5, color: subColor),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      chat.lastMessage != null
                                          ? (chat.lastMessage!.isLocation
                                              ? '📍 Lokatsiya yuborildi'
                                              : chat.lastMessage!.isImage
                                                  ? '🖼 Rasm (.pomev)'
                                                  : chat.lastMessage!.isAudio
                                                      ? '🎙 Ovozli xabar (.pomev)'
                                                      : chat.lastMessage!.text)
                                          : 'Suhbatni boshlash uchun bosing',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 13.5, color: subColor),
                                    ),
                                    const SizedBox(height: 5),
                                    Row(
                                      children: [
                                        Icon(
                                          apple
                                              ? CupertinoIcons.location_fill
                                              : Icons.location_on,
                                          size: 13,
                                          color: partnerLoc != null
                                              ? const Color(0xFF30D158)
                                              : subColor,
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            partnerLoc != null
                                                ? '${dist != null ? '$dist • ' : ''}${partnerLoc.isBackground ? 'Orqa fon faol' : formatRelativeTimeUz(partnerLoc.updatedAt)}'
                                                : 'Lokatsiya kutilmoqda',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: partnerLoc != null
                                                  ? (apple
                                                      ? const Color(0xFF64D2FF)
                                                      : const Color(0xFF1A73E8))
                                                  : subColor,
                                            ),
                                          ),
                                        ),
                                        if (chat.unreadCount > 0)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 2),
                                            decoration: BoxDecoration(
                                              gradient: const LinearGradient(
                                                colors: [
                                                  Color(0xFFFF4D6D),
                                                  Color(0xFFE6247A),
                                                ],
                                              ),
                                              borderRadius: BorderRadius.circular(12),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: const Color(0xFFFF2D6B)
                                                      .withValues(alpha: 0.45),
                                                  blurRadius: 8,
                                                  offset: const Offset(0, 2),
                                                ),
                                              ],
                                            ),
                                            child: Text(
                                              '${chat.unreadCount}',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
