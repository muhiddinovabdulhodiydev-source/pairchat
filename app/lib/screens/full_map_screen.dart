import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme/liquid_glass_theme.dart';

class FullMapScreen extends StatefulWidget {
  final UserModel? focusPartner;
  final double? overrideLat;
  final double? overrideLng;
  final bool embedded;

  const FullMapScreen({
    super.key,
    this.focusPartner,
    this.overrideLat,
    this.overrideLng,
    this.embedded = false,
  });

  @override
  State<FullMapScreen> createState() => _FullMapScreenState();
}

class _FullMapScreenState extends State<FullMapScreen> {
  final MapController _mapController = MapController();

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  LatLng _resolveInitialCenter(AppState state) {
    if (widget.overrideLat != null && widget.overrideLng != null) {
      return LatLng(widget.overrideLat!, widget.overrideLng!);
    }
    if (widget.focusPartner != null) {
      final loc = state.locationOf(widget.focusPartner!.id) ?? widget.focusPartner!.location;
      if (loc != null) return LatLng(loc.lat, loc.lng);
    }
    for (final c in state.chats) {
      final loc = state.locationOf(c.partner.id) ?? c.partner.location;
      if (loc != null) return LatLng(loc.lat, loc.lng);
    }
    if (state.myLocation != null) {
      return LatLng(state.myLocation!.lat, state.myLocation!.lng);
    }
    // Default center: Tashkent
    return const LatLng(41.2995, 69.2401);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;
    final myLoc = state.myLocation;

    final partners = widget.focusPartner != null
        ? [widget.focusPartner!]
        : state.chats.map((c) => c.partner).toList();

    final markers = <Marker>[];
    final polylines = <Polyline>[];

    if (myLoc != null) {
      markers.add(
        Marker(
          point: LatLng(myLoc.lat, myLoc.lng),
          width: 46,
          height: 46,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xFF0A84FF),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF0A84FF).withValues(alpha: 0.45),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: const Icon(Icons.person, color: Colors.white, size: 17),
              ),
            ],
          ),
        ),
      );
    }

    for (final p in partners) {
      final loc = state.locationOf(p.id) ?? p.location;
      if (loc == null) continue;
      if (myLoc != null) {
        polylines.add(
          Polyline(
            points: [LatLng(myLoc.lat, myLoc.lng), LatLng(loc.lat, loc.lng)],
            color: const Color(0xFF0A84FF).withValues(alpha: 0.8),
            strokeWidth: 3.5,
          ),
        );
      }
      markers.add(
        Marker(
          point: LatLng(loc.lat, loc.lng),
          width: 96,
          height: 66,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  p.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              UserAvatar(
                initials: p.initials,
                colorHex: p.avatarColor,
                size: 38,
                online: p.online || loc.isBackground,
              ),
            ],
          ),
        ),
      );
    }

    if (widget.overrideLat != null && widget.overrideLng != null) {
      markers.add(
        Marker(
          point: LatLng(widget.overrideLat!, widget.overrideLng!),
          width: 44,
          height: 44,
          child: const Icon(Icons.location_pin, color: Colors.redAccent, size: 42),
        ),
      );
    }

    final activePartner = partners.isNotEmpty ? partners.first : null;
    final activePartnerLoc = activePartner != null
        ? (state.locationOf(activePartner.id) ?? activePartner.location)
        : null;
    final distanceLabel = (myLoc != null && activePartnerLoc != null)
        ? LocationPoint.formatDistance(myLoc.distanceMetersTo(activePartnerLoc))
        : null;

    final mapStack = Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _resolveInitialCenter(state),
            initialZoom: 14.5,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.pairchat.app',
            ),
            if (polylines.isNotEmpty) PolylineLayer(polylines: polylines),
            MarkerLayer(markers: markers),
          ],
        ),
        // Floating info card at top
        Positioned(
          top: widget.embedded ? 12 : 12,
          left: 12,
          right: 12,
          child: AdaptiveCard(
            isApple: apple,
            appleRadius: 22,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(
                  apple ? CupertinoIcons.location_solid : Icons.location_on_rounded,
                  color: const Color(0xFF30D158),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activePartner != null
                            ? '${activePartner.displayName} • Jonli xarita'
                            : 'Jonli lokatsiya xaritasi',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: apple ? Colors.white : const Color(0xFF111827),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        activePartnerLoc != null
                            ? '${distanceLabel != null ? 'Masofa: $distanceLabel • ' : ''}'
                                '${activePartnerLoc.isBackground ? 'Orqa fon faol' : formatRelativeTimeUz(activePartnerLoc.updatedAt)}'
                                '${activePartnerLoc.battery != null ? ' • 🔋 ${activePartnerLoc.battery}%' : ''}'
                            : 'Sherigingiz lokatsiyasi kutilmoqda',
                        style: TextStyle(
                          fontSize: 12,
                          color: apple ? Colors.white70 : const Color(0xFF6B7280),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Yangilash',
                  onPressed: () {
                    if (activePartner != null) {
                      state.refreshPartnerLocation(activePartner.id);
                    }
                    state.refreshChats();
                  },
                  icon: Icon(
                    apple ? CupertinoIcons.refresh : Icons.refresh_rounded,
                    color: apple ? Colors.white : const Color(0xFF111827),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Center buttons
        Positioned(
          right: 14,
          bottom: widget.embedded && apple ? 104 : 24,
          child: Column(
            children: [
              if (activePartnerLoc != null)
                FloatingActionButton.small(
                  heroTag: '${widget.embedded ? 'emb' : 'full'}_center_partner',
                  tooltip: 'Sherik joylashuvi',
                  onPressed: () {
                    _mapController.move(
                      LatLng(activePartnerLoc.lat, activePartnerLoc.lng),
                      16,
                    );
                  },
                  child: const Icon(Icons.favorite_rounded),
                ),
              const SizedBox(height: 10),
              FloatingActionButton.small(
                heroTag: '${widget.embedded ? 'emb' : 'full'}_center_me',
                tooltip: 'Mening joylashuvim',
                onPressed: () {
                  if (myLoc != null) {
                    _mapController.move(LatLng(myLoc.lat, myLoc.lng), 16);
                  } else {
                    state.startLocationTracking(requestPermissions: true);
                  }
                },
                child: const Icon(Icons.my_location_rounded),
              ),
            ],
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return SafeArea(bottom: false, child: mapStack);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.focusPartner != null
              ? '${widget.focusPartner!.displayName} lokatsiyasi'
              : 'Jonli lokatsiya',
        ),
      ),
      body: mapStack,
    );
  }
}
