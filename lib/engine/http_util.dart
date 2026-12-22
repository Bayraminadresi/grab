import 'dart:async';
import 'dart:io';
import 'dart:math';

/// The server answered with an error code.
class HttpStatusError implements Exception {
  HttpStatusError(this.code);
  final int code;

  /// 5xx and 429 often pass; 404 or 403 will not, so do not retry those.
  bool get retryable => code >= 500 || code == 429 || code == 408;

  @override
  String toString() => 'HTTP $code';
}

/// The file on the server changed (or the server stopped allowing ranges),
/// so the parts already on disk no longer fit. Start the file again.
class RestartNeeded implements Exception {
  @override
  String toString() => 'File changed on the server';
}

class ProbeResult {
  ProbeResult({
    required this.total,
    required this.ranges,
    required this.fileName,
    this.etag,
    this.lastModified,
    this.mime,
  });

  /// Size in bytes, -1 when the server does not say.
  final int total;

  /// The server answered a byte-range request with 206 Partial Content.
  final bool ranges;
  final String fileName;
  final String? etag;
  final String? lastModified;
  final String? mime;

  bool get isHls =>
      mime != null &&
      (mime!.contains('mpegurl') || mime!.contains('x-mpegURL'));
}

const _userAgent =
    'Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0 Mobile Safari/537.36';

HttpClient newHttpClient() {
  final c = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 15)
    // Byte offsets only make sense on the raw bytes, never on gzip output.
    ..autoUncompress = false
    ..userAgent = _userAgent;
  return c;
}

void applyHeaders(HttpClientRequest req, Map<String, String> headers) {
  headers.forEach((k, v) {
    final lk = k.toLowerCase();
    // These are set by the downloader itself.
    if (lk == 'range' || lk == 'host' || lk == 'content-length') return;
    req.headers.set(k, v);
  });
  req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
}

/// What to send as `If-Range`. A weak ETag (`W/"..."`) is not allowed there
/// (RFC 9110 13.1.5): servers answer it with the whole file, as if it changed.
String? rangeValidator(String? etag, String? lastModified) =>
    etag != null && !etag.startsWith('W/') ? etag : lastModified;

/// The same version of a file, whether the tags are weak or not.
bool sameEtag(String a, String b) =>
    a.replaceFirst('W/', '') == b.replaceFirst('W/', '');

/// Ask the server about a file without downloading it.
///
/// Uses GET with `Range: bytes=0-0` rather than HEAD: many servers answer HEAD
/// wrongly, and the answer to a one-byte range tells both the size and whether
/// ranges work.
Future<ProbeResult> probe(
  HttpClient client,
  String url,
  Map<String, String> headers,
) async {
  final uri = Uri.parse(url);
  final req = await client.getUrl(uri);
  applyHeaders(req, headers);
  req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
  final res = await req.close().timeout(const Duration(seconds: 30));
  try {
    if (res.statusCode >= 400) throw HttpStatusError(res.statusCode);
    var total = -1;
    var ranges = false;
    if (res.statusCode == 206) {
      final cr = res.headers.value(HttpHeaders.contentRangeHeader);
      final m = cr == null ? null : RegExp(r'/(\d+)\s*$').firstMatch(cr);
      if (m != null) {
        total = int.parse(m.group(1)!);
        ranges = true;
      }
    } else {
      total = res.contentLength;
    }
    final finalUri = res.redirects.isEmpty
        ? uri
        : uri.resolveUri(res.redirects.last.location);
    final mime = res.headers.contentType?.mimeType;
    final name = fileNameFrom(
      res.headers.value('content-disposition'),
      finalUri,
      mime,
    );
    return ProbeResult(
      total: total,
      ranges: ranges && total > 0,
      fileName: name,
      etag: res.headers.value(HttpHeaders.etagHeader),
      lastModified: res.headers.value(HttpHeaders.lastModifiedHeader),
      mime: mime,
    );
  } finally {
    // Do not read the body; drop the connection.
    unawaited(res.drain<void>().catchError((_) {}));
  }
}

const _extForMime = {
  'video/mp4': 'mp4',
  'video/webm': 'webm',
  'video/x-matroska': 'mkv',
  'video/quicktime': 'mov',
  'video/mp2t': 'ts',
  'audio/mpeg': 'mp3',
  'audio/mp4': 'm4a',
  'audio/ogg': 'ogg',
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
  'application/pdf': 'pdf',
  'application/zip': 'zip',
  'application/vnd.android.package-archive': 'apk',
  'application/x-7z-compressed': '7z',
  'application/x-rar-compressed': 'rar',
  'text/plain': 'txt',
};

String? extensionForMime(String? mime) => _extForMime[mime];

/// Pick a file name: Content-Disposition first, then the URL path.
String fileNameFrom(String? disposition, Uri uri, String? mime) {
  String? name;
  if (disposition != null) {
    final star = RegExp(
      r"filename\*\s*=\s*([^']*)'[^']*'([^;]+)",
      caseSensitive: false,
    ).firstMatch(disposition);
    if (star != null) {
      try {
        name = Uri.decodeComponent(star.group(2)!.trim().replaceAll('"', ''));
      } catch (_) {}
    }
    if (name == null) {
      final plain = RegExp(
        r'filename\s*=\s*"?([^";]+)"?',
        caseSensitive: false,
      ).firstMatch(disposition);
      if (plain != null) name = plain.group(1)!.trim();
    }
  }
  if (name == null || name.isEmpty) {
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isNotEmpty) {
      try {
        name = Uri.decodeComponent(segs.last);
      } catch (_) {
        name = segs.last;
      }
    }
  }
  if (name == null || name.isEmpty) name = 'download';
  name = sanitizeFileName(name);
  if (!name.contains('.')) {
    final ext = extensionForMime(mime);
    if (ext != null) name = '$name.$ext';
  }
  return name;
}

String sanitizeFileName(String name) {
  var n = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  while (n.startsWith('.')) {
    n = n.substring(1);
  }
  if (n.isEmpty) n = 'download';
  if (n.length > 150) {
    final dot = n.lastIndexOf('.');
    final ext = dot > 0 && n.length - dot <= 10 ? n.substring(dot) : '';
    n = n.substring(0, 150 - ext.length) + ext;
  }
  return n;
}

/// "name.mp4" → "name (1).mp4" while a file with that name exists.
String uniqueFileName(String dir, String name, {Set<String> taken = const {}}) {
  bool used(String n) =>
      taken.contains(n) ||
      File('$dir/$n').existsSync() ||
      File('$dir/.$n.part').existsSync();
  if (!used(name)) return name;
  final dot = name.lastIndexOf('.');
  final base = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 1; ; i++) {
    final n = '$base ($i)$ext';
    if (!used(n)) return n;
  }
}

/// Token bucket shared by every connection: each one asks for permission
/// before it writes, and permission is handed out at [bytesPerSecond].
class RateLimiter {
  RateLimiter([this.bytesPerSecond = 0]);

  /// 0 means no limit.
  int bytesPerSecond;
  double _tokens = 0;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastMs = 0;

  Future<void> acquire(int n) async {
    while (bytesPerSecond > 0) {
      final now = _clock.elapsedMilliseconds;
      _tokens = min(
        bytesPerSecond.toDouble(),
        _tokens + (now - _lastMs) * bytesPerSecond / 1000,
      );
      _lastMs = now;
      if (_tokens > 0) {
        // May go below zero for a big chunk; the next callers then wait longer.
        _tokens -= n;
        return;
      }
      final waitMs = (-_tokens / bytesPerSecond * 1000).ceil().clamp(5, 1000);
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
  }
}

const _mediaExt = {
  'm3u8', 'm3u', 'ts', 'mp4', 'm4v', 'mkv', 'webm', 'mov', 'vtt', 'webvtt', 'srt',
  'mp3', 'm4a', 'aac',
};

/// "film.mp4" → "film", but "hls.js demo" stays: only a real media
/// extension is removed, a dot inside a title is kept.
String stripMediaExt(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return name;
  return _mediaExt.contains(name.substring(dot + 1).toLowerCase()) ? name.substring(0, dot) : name;
}
