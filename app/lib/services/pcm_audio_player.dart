import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Plays raw PCM16 mono 16 kHz chunks through a tiny native AudioTrack
/// (Android) / AVAudioEngine (iOS) bridge. No audio is written to disk.
class PcmAudioPlayer {
  static const MethodChannel _channel = MethodChannel('pome/audio_out');

  bool _started = false;

  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> ensureStarted() async {
    if (_started || !isSupported) return;
    try {
      await _channel.invokeMethod<bool>('start');
      _started = true;
    } catch (_) {}
  }

  void feed(Uint8List data) {
    if (!isSupported || data.isEmpty) return;
    if (!_started) {
      _started = true;
      _channel.invokeMethod<bool>('start').catchError((_) => false);
    }
    _channel.invokeMethod<void>('write', data).catchError((_) {});
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}
