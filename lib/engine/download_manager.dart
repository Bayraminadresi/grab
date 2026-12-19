import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'dash.dart';
import 'file_downloader.dart';
import 'hls.dart';
import 'http_util.dart';
import 'models.dart';

/// What the manager needs from the phone (notifications, the foreground
/// service). Tests pass null.
abstract class ManagerHost {
  /// Keep the app alive and show progress in the notification shade.
  Future<void> showProgress({
    required int running,
    required int percent,
    required double speed,
    required String firstName,
  });
  Future<void> hideProgress();
  Future<void> completed(DownloadTask task);
  Future<void> failed(DownloadTask task);
}

/// Keeps the list of downloads, runs a few at a time (the queue) and saves
/// their state to [stateFile].
class DownloadManager extends ChangeNotifier {
  DownloadManager({required this.stateFile, required this.workRoot, this.host});

  final File stateFile;

  /// Temporary folder for HLS pieces (one sub-folder per download).
  final Directory workRoot;
  ManagerHost? host;

  final List<DownloadTask> tasks = [];
  final HttpClient client = newHttpClient();
  final RateLimiter limiter = RateLimiter();

  /// Copies downloaded streams into MP4 (Android's MediaMuxer). Null in
  /// tests: then streams stay .ts and separate sound stays a separate file.
  Future<String?> Function(String video, String? audio, String out)? muxer;

  int connections = 8;
  int maxConcurrent = 3;

  /// How often downloads that stopped for a lost connection try again by
  /// themselves (besides when Android says the internet is back).
  Duration netRetry = const Duration(seconds: 20);

  /// Tries again for about half an hour; after that only when the internet
  /// comes back or the user taps.
  int netRetryLimit = 90;

  /// Tries of one connection or piece before the download stops.
  int maxRetries = 6;
  Timer? _netTimer;
  int _netTries = 0;

  int get speedLimit => limiter.bytesPerSecond;
  set speedLimit(int v) => limiter.bytesPerSecond = v;

  final Map<String, _Job> _jobs = {};
  final Map<String, int> _tickBytes = {};
  Timer? _ticker;
  int _ticks = 0;
  final Stopwatch _tickClock = Stopwatch();
  int _id = 0;

  DownloadTask? byId(String id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  int get runningCount => _jobs.length;

  // ---------- saving ----------

  Future<void> load() async {
    tasks.clear();
    try {
      if (await stateFile.exists()) {
        final list = jsonDecode(await stateFile.readAsString()) as List;
        for (final e in list) {
          final t = DownloadTask.fromJson(Map<String, dynamic>.from(e as Map));
          // The app was closed while it ran: put it back in the queue.
          if (t.status == TaskStatus.running) t.status = TaskStatus.queued;
          tasks.add(t);
        }
      }
    } catch (_) {
      // A damaged file must not stop the app; keep a copy for inspection.
      try {
        await stateFile.copy('${stateFile.path}.broken');
      } catch (_) {}
    }
    notifyListeners();
    _pump();
    _armNetRetry();
  }

  // ---------- lost connection ----------

  bool _netFailed(DownloadTask t) => t.status == TaskStatus.failed && t.error == 'net';

  /// The internet is back: downloads that stopped because the connection
  /// dropped go on from where they were.
  void networkBack() {
    var any = false;
    for (final t in tasks) {
      if (_netFailed(t)) {
        t.status = TaskStatus.queued;
        t.error = null;
        any = true;
      }
    }
    if (!any) return;
    _changed();
    _pump();
  }

  void _armNetRetry() {
    if (_netTimer != null || !tasks.any(_netFailed)) return;
    _netTries = 0;
    _netTimer = Timer.periodic(netRetry, (_) async {
      if (!tasks.any(_netFailed) || ++_netTries > netRetryLimit) {
        _netTimer?.cancel();
        _netTimer = null;
        return;
      }
      // Still offline: wait quietly instead of flashing the progress notice.
      final host = Uri.tryParse(tasks.firstWhere(_netFailed).url)?.host ?? '';
      if (host.isNotEmpty && !await _resolves(host)) return;
      networkBack();
    });
  }

  Future<bool> _resolves(String host) async {
    if (InternetAddress.tryParse(host) != null) return true;
    try {
      final r = await InternetAddress.lookup(host).timeout(const Duration(seconds: 4));
      return r.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void>? _saving;
  bool _saveAgain = false;

  Future<void> save() async {
    if (_saving != null) {
      _saveAgain = true;
      return _saving;
    }
    _saving = _write().catchError((Object _) {
      // A failed save is retried on the next change; never crash for it.
    });
    try {
      await _saving;
    } finally {
      _saving = null;
    }
    if (_saveAgain) {
      _saveAgain = false;
      await save();
    }
  }

  Future<void> _write() async {
    await stateFile.parent.create(recursive: true);
    final tmp = File('${stateFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(tasks.map((t) => t.toJson()).toList()));
    await tmp.rename(stateFile.path);
  }

  // ---------- adding ----------

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_id++).toRadixString(36)}';

  Set<String> _takenNames(String dir) => {
    for (final t in tasks)
      if (t.dir == dir && t.status != TaskStatus.completed) t.fileName,
  };

  /// Add an ordinary file. [info] comes from [probe].
  DownloadTask addFile({
    required String url,
    required ProbeResult info,
    required String dir,
    String? fileName,
    Map<String, String> headers = const {},
    bool start = true,
  }) {
    final name = uniqueFileName(
      dir,
      sanitizeFileName(fileName ?? info.fileName),
      taken: _takenNames(dir),
    );
    final t = DownloadTask(
      id: _newId(),
      url: url,
      fileName: name,
      dir: dir,
      headers: headers,
      total: info.total,
      resumable: info.ranges,
      etag: info.etag,
      lastModified: info.lastModified,
      mime: info.mime,
      status: start ? TaskStatus.queued : TaskStatus.paused,
    );
    tasks.insert(0, t);
    _changed();
    _pump();
    return t;
  }

  /// Add an HLS video. [mediaUrl] is the playlist of the chosen quality,
  /// [audioUrl] its separate sound playlist, if any.
  DownloadTask addHls({
    required String mediaUrl,
    required String dir,
    required String fileName,
    Map<String, String> headers = const {},
    bool fmp4 = false,
    bool subtitle = false,
    String? audioUrl,
    String? note,
  }) {
    final ext = subtitle ? 'vtt' : (muxer != null || fmp4 ? 'mp4' : 'ts');
    return _addStream(
      url: mediaUrl,
      kind: TaskKind.hls,
      dir: dir,
      name: '${stripMediaExt(sanitizeFileName(fileName))}.$ext',
      headers: headers,
      mime: subtitle ? 'text/vtt' : (ext == 'mp4' ? 'video/mp4' : 'video/mp2t'),
      audioUrl: audioUrl,
      note: note ?? (audioUrl != null && muxer == null ? 'videoonly' : null),
    );
  }

  /// Add a DASH video: picture track [rep] and sound track [audioRep] of the
  /// manifest [mpdUrl]. Sound alone when [rep] is a sound track.
  DownloadTask addDash({
    required String mpdUrl,
    required String dir,
    required String fileName,
    required String rep,
    String? audioRep,
    bool audioOnly = false,
    Map<String, String> headers = const {},
  }) {
    final ext = audioOnly ? 'm4a' : 'mp4';
    return _addStream(
      url: mpdUrl,
      kind: TaskKind.dash,
      dir: dir,
      name: '${stripMediaExt(sanitizeFileName(fileName))}.$ext',
      headers: headers,
      mime: audioOnly ? 'audio/mp4' : 'video/mp4',
      rep: rep,
      audioRep: audioOnly ? null : audioRep,
      note: !audioOnly && audioRep != null && muxer == null ? 'videoonly' : null,
    );
  }

  DownloadTask _addStream({
    required String url,
    required TaskKind kind,
    required String dir,
    required String name,
    required Map<String, String> headers,
    required String mime,
    String? audioUrl,
    String? rep,
    String? audioRep,
    String? note,
  }) {
    final t = DownloadTask(
      id: _newId(),
      url: url,
      fileName: uniqueFileName(dir, name, taken: _takenNames(dir)),
      dir: dir,
      kind: kind,
      headers: headers,
      mime: mime,
      audioUrl: audioUrl,
      rep: rep,
      audioRep: audioRep,
      note: note,
    );
    tasks.insert(0, t);
    _changed();
    _pump();
    return t;
  }

  // ---------- controls ----------

  void pause(String id) {
    final t = byId(id);
    if (t == null) return;
    final job = _jobs[id];
    if (job != null) {
      job.pausing = true;
      job.cancel();
    } else if (t.status == TaskStatus.queued) {
      t.status = TaskStatus.paused;
      _changed();
    }
  }

  void resume(String id) {
    final t = byId(id);
    if (t == null || _jobs.containsKey(id)) return;
    if (t.status == TaskStatus.completed) return;
    t.status = TaskStatus.queued;
    t.error = null;
    _changed();
    _pump();
  }

  void pauseAll() {
    for (final t in tasks) {
      if (t.status == TaskStatus.running || t.status == TaskStatus.queued) {
        pause(t.id);
      }
    }
  }

  void resumeAll() {
    for (final t in tasks) {
      if (t.status == TaskStatus.paused || t.status == TaskStatus.failed) {
        t.status = TaskStatus.queued;
        t.error = null;
      }
    }
    _changed();
    _pump();
  }

  /// Remove from the list. [deleteFile] also deletes the downloaded file;
  /// an unfinished `.part` file is always deleted.
  Future<void> remove(String id, {bool deleteFile = false}) async {
    final t = byId(id);
    if (t == null) return;
    final job = _jobs[id];
    if (job != null) {
      job.removing = true;
      job.cancel();
      await job.done.future;
    }
    tasks.remove(t);
    await _deleteQuietly(File(t.partPath));
    await _deleteQuietly(Directory('${workRoot.path}/${t.id}'));
    if (deleteFile && t.status == TaskStatus.completed) {
      await _deleteQuietly(File(t.path));
    }
    _changed();
  }

  Future<void> clearCompleted() async {
    tasks.removeWhere((t) => t.status == TaskStatus.completed);
    _changed();
  }

  Future<void> _deleteQuietly(FileSystemEntity e) async {
    try {
      if (await e.exists()) await e.delete(recursive: true);
    } catch (_) {}
  }

  // ---------- running ----------

  void _pump() {
    while (_jobs.length < maxConcurrent) {
      DownloadTask? next;
      // Oldest queued first.
      for (final t in tasks.reversed) {
        if (t.status == TaskStatus.queued && !_jobs.containsKey(t.id)) {
          next = t;
          break;
        }
      }
      if (next == null) break;
      _start(next);
    }
    _updateTicker();
  }

  void _start(DownloadTask t) {
    t.status = TaskStatus.running;
    t.error = null;
    final job = _Job();
    _jobs[t.id] = job;
    _changed();
    unawaited(_run(t, job));
  }

  Future<void> _run(DownloadTask t, _Job job) async {
    var restarted = false;
    try {
      while (true) {
        try {
          final ok = await _runOnce(t, job);
          if (ok) {
            await _finish(t);
          } else {
            t.status = TaskStatus.paused;
          }
          break;
        } on RestartNeeded {
          if (restarted || job.cancelled) rethrow;
          restarted = true;
          // The file changed on the server: ask again and start from zero.
          await _deleteQuietly(File(t.partPath));
          final info = await probe(client, t.url, t.headers);
          t
            ..total = info.total
            ..resumable = info.ranges
            ..etag = info.etag
            ..lastModified = info.lastModified
            ..segments = []
            ..received = 0;
        }
      }
    } catch (e) {
      if (job.pausing || job.removing) {
        t.status = TaskStatus.paused;
      } else {
        t.status = TaskStatus.failed;
        t.error = describeError(e);
        if (t.error == 'net') {
          // Not a real failure: it goes on when the internet is back.
          _armNetRetry();
        } else {
          unawaited(host?.failed(t));
        }
      }
    } finally {
      t.speed = 0;
      t.activeConnections = 0;
      _jobs.remove(t.id);
      job.done.complete();
      _changed();
      _pump();
    }
  }

  Future<bool> _runOnce(DownloadTask t, _Job job) {
    void onBytes(int n) => _tickBytes[t.id] = (_tickBytes[t.id] ?? 0) + n;
    if (t.kind != TaskKind.file) {
      final d = HlsDownloader(
        task: t,
        client: client,
        limiter: limiter,
        connections: connections,
        workDir: Directory('${workRoot.path}/${t.id}'),
        onBytes: onBytes,
        muxer: muxer,
        maxRetries: maxRetries,
      );
      job.onCancel = d.cancel;
      if (job.cancelled) d.cancel();
      return d.run();
    }
    final d = FileDownloader(
      task: t,
      client: client,
      limiter: limiter,
      connections: connections,
      onBytes: onBytes,
      maxRetries: maxRetries,
    );
    job.onCancel = d.cancel;
    if (job.cancelled) d.cancel();
    return d.run();
  }

  Future<void> _finish(DownloadTask t) async {
    var name = t.fileName;
    if (File('${t.dir}/$name').existsSync()) {
      name = uniqueFileName(t.dir, name);
    }
    await File(t.partPath).rename('${t.dir}/$name');
    t
      ..fileName = name
      ..status = TaskStatus.completed
      ..received = t.total > 0 ? t.total : t.received
      ..segments = []
      ..completedAt = DateTime.now().millisecondsSinceEpoch;
    unawaited(host?.completed(t));
  }

  void _changed() {
    notifyListeners();
    unawaited(save());
  }

  void _updateTicker() {
    if (_jobs.isEmpty) {
      _ticker?.cancel();
      _ticker = null;
      _tickClock
        ..stop()
        ..reset();
      unawaited(host?.hideProgress());
      return;
    }
    if (_ticker != null) return;
    _tickClock
      ..reset()
      ..start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    final secs = max(0.2, _tickClock.elapsedMilliseconds / 1000);
    _tickClock
      ..reset()
      ..start();
    var total = 0.0;
    var sumDone = 0.0;
    var counted = 0;
    DownloadTask? first;
    for (final t in tasks) {
      if (t.status != TaskStatus.running) continue;
      first ??= t;
      final now = (_tickBytes.remove(t.id) ?? 0) / secs;
      // Smooth the number so it does not jump around every second.
      t.speed = t.speed == 0 ? now : t.speed * 0.6 + now * 0.4;
      total += t.speed;
      final p = t.progress;
      if (p != null) {
        sumDone += p;
        counted++;
      }
    }
    notifyListeners();
    if (first != null) {
      unawaited(
        host?.showProgress(
          running: _jobs.length,
          percent: counted == 0 ? -1 : (sumDone / counted * 100).round(),
          speed: total,
          firstName: first.fileName,
        ),
      );
    }
    if (++_ticks % 3 == 0) unawaited(save());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _netTimer?.cancel();
    for (final j in _jobs.values) {
      j.cancel();
    }
    client.close(force: true);
    super.dispose();
  }
}

class _Job {
  void Function() onCancel = () {};
  bool cancelled = false;
  bool pausing = false;
  bool removing = false;
  final Completer<void> done = Completer<void>();

  void cancel() {
    cancelled = true;
    onCancel();
  }
}

/// A short code the screen turns into a sentence.
String describeError(Object e) {
  if (e is HttpStatusError) return 'http:${e.code}';
  if (e is HlsError) return e.code;
  if (e is DashError) return e.code;
  if (e is RestartNeeded) return 'changed';
  if (e is FileSystemException) {
    final code = e.osError?.errorCode;
    if (code == 28) return 'space';
    return 'file';
  }
  if (e is SocketException ||
      e is HttpException ||
      e is TimeoutException ||
      e is HandshakeException) {
    return 'net';
  }
  return 'other';
}
