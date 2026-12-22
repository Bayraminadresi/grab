import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'http_util.dart';
import 'models.dart';

/// Downloads one ordinary file over several connections at once.
///
/// How it works:
/// 1. The file is cut into byte ranges ([Segment]s), one per connection.
/// 2. Each connection asks for its range with a `Range: bytes=a-b` header and
///    writes what arrives straight into its place in the `.part` file, so the
///    parts never have to be joined afterwards.
/// 3. When a connection finishes early, it takes half of the biggest range
///    still being downloaded ("dynamic splitting"), so no connection sits idle
///    near the end.
/// 4. Progress of every range is kept in the task, which the manager saves to
///    disk. After a pause or a crash each range continues from where it was.
class FileDownloader {
  FileDownloader({
    required this.task,
    required this.client,
    required this.limiter,
    required this.connections,
    required this.onBytes,
    this.maxRetries = 6,
    this.minSplitBytes = 512 * 1024,
  });

  final DownloadTask task;
  final HttpClient client;
  final RateLimiter limiter;
  final int connections;

  /// Called after each write with the number of new bytes.
  final void Function(int bytes) onBytes;
  final int maxRetries;

  /// A range is only split when both halves get at least half of this.
  final int minSplitBytes;

  bool _cancelled = false;

  /// Completed when every connection must stop: [cancel], or one part failed
  /// for good. Ends the waits between retries too.
  final Completer<void> _stop = Completer<void>();
  final Set<Segment> _busy = {};
  final Set<HttpClientRequest> _requests = {};

  /// Stop every connection. [run] then returns without finishing.
  void cancel() {
    _cancelled = true;
    _stopAll();
  }

  void _stopAll() {
    if (!_stop.isCompleted) _stop.complete();
    for (final r in _requests.toList()) {
      r.abort();
    }
  }

  bool get cancelled => _cancelled;

  /// Downloads until the file is complete (returns true) or [cancel] is
  /// called (returns false). Throws on errors that retries did not fix.
  Future<bool> run() async {
    final part = File(task.partPath);
    await part.parent.create(recursive: true);
    if (!await part.exists()) {
      // Nothing on disk: any saved progress is meaningless.
      task.segments = [];
      task.received = 0;
      await part.create();
    }
    if (task.segments.isEmpty) _planSegments();
    if (!task.resumable) {
      // Without ranges a download can only start again from byte 0.
      task.segments = [Segment(0, task.total > 0 ? task.total - 1 : -1)];
      task.received = 0;
      await part.writeAsBytes(const [], flush: true);
    }
    task.received = task.segments.fold(0, (a, s) => a + s.done);

    final workerCount = task.resumable ? max(1, connections) : 1;
    Object? failure;
    StackTrace? failureStack;
    Future<void> worker() async {
      try {
        while (!_cancelled && failure == null) {
          final seg = _nextSegment();
          if (seg == null) return;
          _busy.add(seg);
          task.activeConnections = _busy.length;
          try {
            await _downloadSegment(seg, part);
          } finally {
            _busy.remove(seg);
            task.activeConnections = _busy.length;
          }
        }
      } catch (e, st) {
        if (_cancelled) return;
        failure ??= e;
        failureStack ??= st;
        // One part failed for good: stop the others too.
        _stopAll();
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    task.activeConnections = 0;
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack ?? StackTrace.current);
    }
    if (_cancelled) return false;

    if (task.segments.any((s) => !s.finished)) {
      throw StateError('Download stopped before the end');
    }
    final size = await part.length();
    if (task.total <= 0) task.total = size;
    if (size < task.total) {
      throw StateError('File is shorter than expected ($size of ${task.total})');
    }
    return true;
  }

  void _planSegments() {
    if (!task.resumable || task.total <= 0) {
      task.segments = [Segment(0, task.total > 0 ? task.total - 1 : -1)];
      return;
    }
    // Small files are not worth many connections.
    final n = max(1, min(connections, task.total ~/ minSplitBytes));
    final size = task.total ~/ n;
    task.segments = [
      for (var i = 0; i < n; i++)
        Segment(i * size, i == n - 1 ? task.total - 1 : (i + 1) * size - 1),
    ];
  }

  /// An untouched unfinished range, or else half of the biggest busy one.
  Segment? _nextSegment() {
    for (final s in task.segments) {
      if (!s.finished && !_busy.contains(s)) return s;
    }
    if (!task.resumable) return null;
    Segment? biggest;
    for (final s in _busy) {
      if (s.end < 0) continue;
      if (biggest == null || s.remaining > biggest.remaining) biggest = s;
    }
    if (biggest == null || biggest.remaining < minSplitBytes * 2) return null;
    final mid = biggest.pos + biggest.remaining ~/ 2;
    final fresh = Segment(mid, biggest.end);
    // The running connection now stops at mid-1; the new one takes the rest.
    biggest.end = mid - 1;
    task.segments.insert(task.segments.indexOf(biggest) + 1, fresh);
    return fresh;
  }

  Future<void> _downloadSegment(Segment seg, File part) async {
    var attempt = 0;
    while (!_stop.isCompleted && !seg.finished) {
      try {
        final complete = await _fetch(seg, part);
        if (complete) return;
        attempt = 0; // made progress; the connection just dropped
      } on HttpStatusError catch (e) {
        if (_stop.isCompleted) return;
        if (!e.retryable || ++attempt > maxRetries) rethrow;
        await _backoff(attempt);
      } on RestartNeeded {
        rethrow;
      } catch (e) {
        if (_stop.isCompleted) return;
        if (++attempt > maxRetries) rethrow;
        await _backoff(attempt);
      }
    }
  }

  Future<void> _backoff(int attempt) => _stop.future.timeout(
    Duration(milliseconds: min(15000, 500 * (1 << (attempt - 1)))),
    onTimeout: () {},
  );

  /// Without If-Range the server cannot tell us that the file changed, so
  /// compare the ETag and the total size of the answer ourselves.
  bool _changedOnServer(HttpClientResponse res) {
    final etag = res.headers.value(HttpHeaders.etagHeader);
    if (task.etag != null && etag != null && !sameEtag(task.etag!, etag)) return true;
    final range = res.headers.value(HttpHeaders.contentRangeHeader);
    final m = range == null ? null : RegExp(r'/(\d+)\s*$').firstMatch(range);
    return m != null && task.total > 0 && int.parse(m.group(1)!) != task.total;
  }

  /// One HTTP request for the rest of [seg]. Returns true when the range is
  /// complete, false when the connection ended early (caller retries).
  Future<bool> _fetch(Segment seg, File part) async {
    final req = await client.getUrl(Uri.parse(task.url));
    if (_stop.isCompleted) {
      req.done.ignore();
      req.abort();
      return false;
    }
    _requests.add(req);
    RandomAccessFile? raf;
    String? validator;
    try {
      applyHeaders(req, task.headers);
      if (task.resumable) {
        final endStr = seg.end >= 0 ? '${seg.end}' : '';
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=${seg.pos}-$endStr');
        // "Send the range only if the file is still the same one."
        validator = rangeValidator(task.etag, task.lastModified);
        if (validator != null) req.headers.set('If-Range', validator);
      }
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (_cancelled) return false;
      if (res.statusCode >= 400) {
        unawaited(res.drain<void>().catchError((_) {}));
        throw HttpStatusError(res.statusCode);
      }
      if (task.resumable && res.statusCode != 206) {
        // A full 200 answer to a range request: the file changed, or the
        // server no longer allows ranges.
        unawaited(res.drain<void>().catchError((_) {}));
        throw RestartNeeded();
      }
      if (task.resumable && validator == null && _changedOnServer(res)) {
        unawaited(res.drain<void>().catchError((_) {}));
        throw RestartNeeded();
      }
      if (!task.resumable && seg.done > 0) {
        // A retry without ranges starts over from the first byte.
        task.received -= seg.done;
        seg.done = 0;
        await part.writeAsBytes(const [], flush: true);
      }

      raf = await part.open(mode: FileMode.append);
      await for (final chunk in res.timeout(const Duration(seconds: 30))) {
        if (_cancelled) return false;
        await limiter.acquire(chunk.length);
        if (_cancelled) return false;
        // The range may have been split while we waited: never write past it.
        var data = chunk;
        if (seg.end >= 0) {
          final allowed = seg.end - seg.pos + 1;
          if (allowed <= 0) return true;
          if (data.length > allowed) data = data.sublist(0, allowed);
        }
        await raf.setPosition(seg.pos);
        await raf.writeFrom(data);
        seg.done += data.length;
        task.received += data.length;
        onBytes(data.length);
        if (seg.finished) return true;
      }
      if (_cancelled) return false;
      if (seg.end < 0) {
        // Unknown length: the end of the stream is the end of the file.
        seg.end = seg.pos - 1;
        if (task.total <= 0) task.total = seg.pos;
        return true;
      }
      return seg.finished;
    } finally {
      _requests.remove(req);
      if (!_cancelled && !seg.finished) {
        // Leaving the loop early: make sure the socket is closed.
        req.abort();
      }
      await raf?.close();
    }
  }
}
