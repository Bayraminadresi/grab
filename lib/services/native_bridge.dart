import 'dart:async';

import 'package:flutter/services.dart';

import '../engine/download_manager.dart';
import '../engine/models.dart';
import '../strings.dart';

/// Talks to the Android side (see Bridge.kt).
class NativeBridge implements ManagerHost {
  NativeBridge() {
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onLink':
          _links.add(call.arguments as String);
        case 'pauseAll':
          onPauseAll?.call();
        case 'timeout':
          onTimeout?.call();
        case 'online':
          onOnline?.call();
      }
    });
  }

  static const _ch = MethodChannel('grab/native');
  final _links = StreamController<String>.broadcast();

  /// Links shared to the app while it runs.
  Stream<String> get links => _links.stream;
  void Function()? onPauseAll;
  void Function()? onTimeout;

  /// Android says the internet works again.
  void Function()? onOnline;

  /// Tell Android that Dart listens; returns the link the app was opened with.
  Future<String?> ready() => _ch.invokeMethod<String>('ready');

  Future<String> downloadsDir() async =>
      (await _ch.invokeMethod<String>('downloadsDir'))!;

  Future<String> workDir() async => (await _ch.invokeMethod<String>('workDir'))!;

  /// Copy picture [video] (and sound [audio]) into one MP4 [out] without
  /// re-encoding. Null when it worked, otherwise a short reason.
  Future<String?> mux(String video, String? audio, String out) =>
      _ch.invokeMethod<String>('mux', {'video': video, 'audio': audio, 'out': out});

  /// Text copied after [since] (ms), and the copy time. Text is null when
  /// nothing new was copied.
  Future<(int, String?)> clipboard(int since) async {
    final r = await _ch.invokeMapMethod<String, Object?>('clip', {'since': since});
    return ((r?['time'] as num?)?.toInt() ?? since, r?['text'] as String?);
  }

  Future<bool> open(String path, String? mime) async =>
      await _ch.invokeMethod<bool>('open', {'path': path, 'mime': mime}) ?? false;

  Future<bool> share(String path, String? mime) async =>
      await _ch.invokeMethod<bool>('share', {'path': path, 'mime': mime}) ?? false;

  @override
  Future<void> showProgress({
    required int running,
    required int percent,
    required double speed,
    required String firstName,
  }) async {
    final text = running == 1
        ? '$firstName · ${formatSpeed(speed)}'
        : '${percent >= 0 ? '$percent% · ' : ''}${formatSpeed(speed)}';
    await _ch.invokeMethod('showProgress', {
      'title': running == 1 && percent >= 0
          ? '${S.runningTitle(1)} · $percent%'
          : S.runningTitle(running),
      'text': text,
      'percent': percent,
      'pauseLabel': S.pauseAll,
    });
  }

  @override
  Future<void> hideProgress() => _ch.invokeMethod('hideProgress');

  int _nid(DownloadTask t) => t.id.hashCode & 0x7ffff;

  @override
  Future<void> completed(DownloadTask t) async {
    await _ch.invokeMethod('scan', {'path': t.path});
    await _ch.invokeMethod('notifyDone', {
      'id': _nid(t),
      'title': S.doneTitle,
      'text': t.fileName,
      'path': t.path,
      'mime': mimeFor(t),
    });
  }

  @override
  Future<void> failed(DownloadTask t) => _ch.invokeMethod('notifyFailed', {
    'id': _nid(t),
    'title': S.failedTitle,
    'text': '${t.fileName} · ${S.error(t.error)}',
  });
}

const _mimeByExt = {
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'webm': 'video/webm',
  'mkv': 'video/x-matroska',
  'mov': 'video/quicktime',
  'ts': 'video/mp2t',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'ogg': 'audio/ogg',
  'wav': 'audio/wav',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'pdf': 'application/pdf',
  'zip': 'application/zip',
  'apk': 'application/vnd.android.package-archive',
  'txt': 'text/plain',
};

String? mimeFor(DownloadTask t) {
  final dot = t.fileName.lastIndexOf('.');
  final ext = dot < 0 ? '' : t.fileName.substring(dot + 1).toLowerCase();
  final m = _mimeByExt[ext];
  if (m != null) return m;
  if (t.mime == null || t.mime == 'application/octet-stream') return null;
  return t.mime;
}
