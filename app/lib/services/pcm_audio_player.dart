import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Plays raw PCM16 mono 16 kHz chunks through a tiny native AudioTrack
/// (Android) / AVAudioEngine (iOS) bridge. No audio is written to disk.
class PcmAudioPlayer {
  static const MethodChannel _channel = MethodChannel('pome/audio_out');

  bool _started = false;
  bool _starting = false;

  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> ensureStarted() async {
    if (_started || _starting || !isSupported) return;
    _starting = true;
    try {
      final ok = await _channel.invokeMethod<bool>('start');
      _started = ok != false;
    } catch (_) {
      _started = false;
    } finally {
      _starting = false;
    }
  }

  void feed(Uint8List data) {
    if (!isSupported || data.isEmpty) return;
    if (!_started) {
      if (!_starting) {
        ensureStarted().then((_) {
          if (_started) {
            _channel.invokeMethod<void>('write', data).catchError((_) {});
          }
        });
      }
      return;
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
