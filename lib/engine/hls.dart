import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'http_util.dart';
import 'models.dart';

// HLS ("HTTP Live Streaming") is how most sites send video: an .m3u8 text
// file lists hundreds of short pieces (.ts or .m4s). A *master* playlist
// lists the qualities; each quality has a *media* playlist with the pieces.
// To save the video we download every piece, decrypt it when the playlist
// says AES-128, and join them in order into one file.

class HlsVariant {
  HlsVariant({
    required this.uri,
    required this.bandwidth,
    this.resolution,
    this.audioGroup,
  });

  final Uri uri;
  final int bandwidth;

  /// "1280x720", when the playlist says.
  final String? resolution;

  /// The quality plays its sound from a separate playlist.
  final String? audioGroup;

  int get height {
    final r = resolution;
    if (r == null) return 0;
    final i = r.indexOf('x');
    return i < 0 ? 0 : int.tryParse(r.substring(i + 1)) ?? 0;
  }

  String get label {
    final h = height;
    final kbps = (bandwidth / 1000).round();
    return h > 0 ? '${h}p · $kbps kbps' : '$kbps kbps';
  }
}

/// A subtitle track listed in a master playlist (EXT-X-MEDIA TYPE=SUBTITLES).
class HlsSubtitle {
  HlsSubtitle({required this.uri, required this.name, this.language});
  final Uri uri;
  final String name;
  final String? language;

  String get label {
    final l = language;
    return l == null || l.isEmpty || name.toLowerCase().contains(l.toLowerCase()) ? name : '$name ($l)';
  }
}

class HlsKey {
  HlsKey({required this.method, this.uri, this.iv});
  final String method;
  final Uri? uri;
  final Uint8List? iv;
}

class HlsSegment {
  HlsSegment({
    required this.uri,
    required this.sequence,
    this.key,
    this.byteOffset,
    this.byteLength,
  });

  final Uri uri;
  final int sequence;
  final HlsKey? key;
  final int? byteOffset;
  final int? byteLength;
}

class HlsMedia {
  HlsMedia({
    required this.segments,
    required this.endList,
    required this.duration,
    this.initUri,
    this.initOffset,
    this.initLength,
  });

  final List<HlsSegment> segments;

  /// False for a live stream, which never ends.
  final bool endList;

  /// Total length in seconds.
  final double duration;

  /// fMP4 streams start with an initialization piece (EXT-X-MAP).
  final Uri? initUri;
  final int? initOffset;
  final int? initLength;

  bool get isFmp4 => initUri != null;

  bool get hasUnsupportedKey =>
      segments.any((s) => s.key != null && s.key!.method != 'AES-128');

  /// A subtitle playlist: its pieces are WebVTT files.
  bool get isSubtitle =>
      segments.isNotEmpty &&
      segments.every((s) {
        final p = s.uri.path.toLowerCase();
        return p.endsWith('.vtt') || p.endsWith('.webvtt');
      });
}

class HlsPlaylist {
  HlsPlaylist.master(this.variants, [this.subtitles = const [], this.audio = const []]) : media = null;
  HlsPlaylist.media(this.media) : variants = const [], subtitles = const [], audio = const [];

  final List<HlsVariant> variants;
  final List<HlsSubtitle> subtitles;

  /// Separate sound playlists (EXT-X-MEDIA TYPE=AUDIO).
  final List<Uri> audio;
  final HlsMedia? media;

  bool get isMaster => media == null;
}

/// Parses `KEY=VALUE,KEY="quoted, value"` attribute lists.
Map<String, String> parseAttributes(String s) {
  final out = <String, String>{};
  final re = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
  for (final m in re.allMatches(s)) {
    var v = m.group(2)!;
    if (v.startsWith('"') && v.endsWith('"') && v.length >= 2) {
      v = v.substring(1, v.length - 1);
    }
    out[m.group(1)!] = v;
  }
  return out;
}

Uint8List _hexToBytes(String hex) {
  var h = hex.toLowerCase();
  if (h.startsWith('0x')) h = h.substring(2);
  h = h.padLeft(32, '0');
  final out = Uint8List(h.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(h.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

HlsPlaylist parsePlaylist(String text, Uri base) {
  final lines = const LineSplitter()
      .convert(text)
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty || !lines.first.startsWith('#EXTM3U')) {
    throw const FormatException('Not an HLS playlist');
  }

  if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
    final variants = <HlsVariant>[];
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      if (!l.startsWith('#EXT-X-STREAM-INF:')) continue;
      final a = parseAttributes(l.substring(l.indexOf(':') + 1));
      // The next line that is not a tag is the quality's playlist.
      var j = i + 1;
      while (j < lines.length && lines[j].startsWith('#')) {
        j++;
      }
      if (j >= lines.length) break;
      variants.add(
        HlsVariant(
          uri: base.resolve(lines[j]),
          bandwidth:
              int.tryParse(a['AVERAGE-BANDWIDTH'] ?? a['BANDWIDTH'] ?? '') ?? 0,
          resolution: a['RESOLUTION'],
          audioGroup: a['AUDIO'],
        ),
      );
      i = j;
    }
    // Audio groups that are only labels (no URI) are muxed into the video.
    final audioWithUri = <String>{};
    final subtitles = <HlsSubtitle>[];
    final audio = <Uri>[];
    for (final l in lines) {
      if (!l.startsWith('#EXT-X-MEDIA:')) continue;
      final a = parseAttributes(l.substring(l.indexOf(':') + 1));
      if (a['TYPE'] == 'AUDIO' && a['URI'] != null && a['GROUP-ID'] != null) {
        audioWithUri.add(a['GROUP-ID']!);
        audio.add(base.resolve(a['URI']!));
      }
      if (a['TYPE'] == 'SUBTITLES' && a['URI'] != null) {
        final uri = base.resolve(a['URI']!);
        if (!subtitles.any((x) => x.uri == uri)) {
          subtitles.add(HlsSubtitle(uri: uri, name: a['NAME'] ?? a['LANGUAGE'] ?? 'Subtitle', language: a['LANGUAGE']));
        }
      }
    }
    final cleaned = [
      for (final v in variants)
        HlsVariant(
          uri: v.uri,
          bandwidth: v.bandwidth,
          resolution: v.resolution,
          audioGroup: audioWithUri.contains(v.audioGroup) ? v.audioGroup : null,
        ),
    ]..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    return HlsPlaylist.master(cleaned, subtitles, audio);
  }

  var seq = 0;
  HlsKey? key;
  Uri? initUri;
  int? initOffset, initLength;
  var endList = false;
  var duration = 0.0;
  double? pendingDuration;
  int? rangeLen, rangeOff;
  var nextRangeStart = 0;
  final segments = <HlsSegment>[];

  for (final l in lines) {
    if (l.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      seq = int.tryParse(l.substring(22).trim()) ?? 0;
    } else if (l.startsWith('#EXT-X-KEY:')) {
      final a = parseAttributes(l.substring(11));
      final method = a['METHOD'] ?? 'NONE';
      key = method == 'NONE'
          ? null
          : HlsKey(
              method: method,
              uri: a['URI'] == null ? null : base.resolve(a['URI']!),
              iv: a['IV'] == null ? null : _hexToBytes(a['IV']!),
            );
    } else if (l.startsWith('#EXT-X-MAP:')) {
      final a = parseAttributes(l.substring(11));
      if (a['URI'] != null) initUri = base.resolve(a['URI']!);
      final br = a['BYTERANGE'];
      if (br != null) {
        final p = br.split('@');
        initLength = int.tryParse(p[0]);
        initOffset = p.length > 1 ? int.tryParse(p[1]) : 0;
      }
    } else if (l.startsWith('#EXTINF:')) {
      final v = l.substring(8).split(',').first;
      pendingDuration = double.tryParse(v) ?? 0;
    } else if (l.startsWith('#EXT-X-BYTERANGE:')) {
      final p = l.substring(17).split('@');
      rangeLen = int.tryParse(p[0]);
      rangeOff = p.length > 1 ? int.tryParse(p[1]) : nextRangeStart;
    } else if (l.startsWith('#EXT-X-ENDLIST')) {
      endList = true;
    } else if (!l.startsWith('#')) {
      segments.add(
        HlsSegment(
          uri: base.resolve(l),
          sequence: seq,
          key: key,
          byteOffset: rangeLen == null ? null : rangeOff,
          byteLength: rangeLen,
        ),
      );
      if (rangeLen != null) nextRangeStart = (rangeOff ?? 0) + rangeLen;
      duration += pendingDuration ?? 0;
      pendingDuration = null;
      rangeLen = null;
      rangeOff = null;
      seq++;
    }
  }
  return HlsPlaylist.media(
    HlsMedia(
      segments: segments,
      endList: endList,
      duration: duration,
      initUri: initUri,
      initOffset: initOffset,
      initLength: initLength,
    ),
  );
}

/// Rough size of a quality: bit rate × length. Shown with "~".
int estimateHlsSize(HlsVariant v, double seconds) =>
    v.bandwidth <= 0 || seconds <= 0 ? -1 : (v.bandwidth * seconds / 8).round();

/// Joins WebVTT pieces into one file: one header, then all cues in order.
String mergeWebVtt(List<String> parts) {
  final out = StringBuffer('WEBVTT\n\n');
  final seen = <String>{};
  for (final raw in parts) {
    final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    // Cues are blocks separated by blank lines; the header block and
    // X-TIMESTAMP-MAP / STYLE / NOTE blocks are not cues.
    for (final block in text.split(RegExp(r'\n\s*\n'))) {
      final b = block.trim();
      if (b.isEmpty || !b.contains('-->')) continue;
      var cue = b;
      if (b.startsWith('WEBVTT') || b.startsWith('NOTE') || b.startsWith('STYLE')) {
        // A header block that also holds the first cue: keep only the cue.
        final lines = b.split('\n');
        cue = lines.sublist(lines.indexWhere((l) => l.contains('-->'))).join('\n');
      }
      // Pieces often repeat the cue that crosses their border.
      if (seen.add(cue)) out.write('$cue\n\n');
    }
  }
  return out.toString();
}

class HlsError implements Exception {
  HlsError(this.code);

  /// live, drm, empty
  final String code;

  @override
  String toString() => 'HLS: $code';
}

Future<String> fetchText(
  HttpClient client,
  Uri uri,
  Map<String, String> headers,
) async {
  final bytes = await fetchBytes(client, uri, headers);
  return utf8.decode(bytes, allowMalformed: true);
}

Future<Uint8List> fetchBytes(
  HttpClient client,
  Uri uri,
  Map<String, String> headers, {
  int? offset,
  int? length,
  void Function(HttpClientRequest)? onRequest,
}) async {
  final req = await client.getUrl(uri);
  onRequest?.call(req);
  applyHeaders(req, headers);
  if (length != null) {
    final o = offset ?? 0;
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=$o-${o + length - 1}');
  }
  final res = await req.close().timeout(const Duration(seconds: 30));
  if (res.statusCode >= 400) {
    unawaited(res.drain<void>().catchError((_) {}));
    throw HttpStatusError(res.statusCode);
  }
  final b = BytesBuilder(copy: false);
  await for (final c in res.timeout(const Duration(seconds: 30))) {
    b.add(c);
  }
  return b.takeBytes();
}

/// Load a playlist URL. If it is a master playlist, also returns the
/// qualities so the user can choose.
Future<HlsPlaylist> loadPlaylist(
  HttpClient client,
  String url,
  Map<String, String> headers,
) async {
  final uri = Uri.parse(url);
  return parsePlaylist(await fetchText(client, uri, headers), uri);
}

Uint8List decryptAes128(Uint8List data, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(
    PKCS7Padding(),
    CBCBlockCipher(AESEngine()),
  )..init(
      false,
      PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
        ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
        null,
      ),
    );
  return cipher.process(data);
}

/// Some sites hide video pieces as pictures: a small PNG/JPEG header, then
/// the real MPEG-TS data. TS packets are 188 bytes and each starts with 0x47,
/// so find the first place where three packets line up and cut before it.
Uint8List stripFakeHeader(Uint8List d) {
  bool tsAt(int o) =>
      o + 376 < d.length && d[o] == 0x47 && d[o + 188] == 0x47 && d[o + 376] == 0x47;
  if (d.isEmpty || tsAt(0)) return d;
  final looksImage = (d.length > 3 && d[0] == 0x89 && d[1] == 0x50) ||
      (d.length > 2 && d[0] == 0xFF && d[1] == 0xD8) ||
      (d.length > 3 && d[0] == 0x47 && d[1] == 0x49 && d[2] == 0x46); // GIF
  if (!looksImage) return d;
  final limit = min(d.length - 377, 64 * 1024);
  for (var o = 1; o < limit; o++) {
    if (tsAt(o)) return Uint8List.sublistView(d, o);
  }
  return d;
}

/// IV of a piece when the playlist gives none: its sequence number.
Uint8List ivFromSequence(int seq) => _ivFromSequence(seq);

Uint8List _ivFromSequence(int seq) {
  final iv = Uint8List(16);
  var s = seq;
  for (var i = 15; i >= 8 && s > 0; i--) {
    iv[i] = s & 0xff;
    s >>= 8;
  }
  return iv;
}

/// Downloads an HLS media playlist ([DownloadTask.url]) into one file.
///
/// Pieces are saved one by one into [workDir]; a piece's file appears only
/// when it is complete, so after a pause only missing pieces are fetched.
class HlsDownloader {
  HlsDownloader({
    required this.task,
    required this.client,
    required this.limiter,
    required this.connections,
    required this.workDir,
    required this.onBytes,
    this.maxRetries = 6,
  });

  final DownloadTask task;
  final HttpClient client;
  final RateLimiter limiter;
  final int connections;
  final Directory workDir;
  final void Function(int bytes) onBytes;
  final int maxRetries;

  bool _cancelled = false;
  final Set<HttpClientRequest> _requests = {};
  final Map<Uri, Future<Uint8List>> _keys = {};

  void cancel() {
    _cancelled = true;
    for (final r in _requests.toList()) {
      r.abort();
    }
  }

  Future<bool> run() async {
    final playlist = await loadPlaylist(client, task.url, task.headers);
    if (playlist.isMaster) {
      // Should not happen (the quality is chosen when adding); take the best.
      if (playlist.variants.isEmpty) throw HlsError('empty');
      task.url = playlist.variants.first.uri.toString();
      return run();
    }
    final media = playlist.media!;
    if (!media.endList) throw HlsError('live');
    if (media.hasUnsupportedKey) throw HlsError('drm');
    if (media.segments.isEmpty) throw HlsError('empty');

    await workDir.create(recursive: true);
    final pieces = media.segments;
    task.hlsTotal = pieces.length;

    String pieceName(int i) => '${workDir.path}/${i.toString().padLeft(6, '0')}.seg';
    var done = 0;
    var bytes = 0;
    for (var i = 0; i < pieces.length; i++) {
      final f = File(pieceName(i));
      if (f.existsSync()) {
        done++;
        bytes += f.lengthSync();
      }
    }
    task.hlsDone = done;
    task.received = bytes;

    var next = 0;
    Object? failure;
    StackTrace? failureStack;
    Future<void> worker() async {
      while (!_cancelled && failure == null) {
        int i;
        do {
          if (next >= pieces.length) return;
          i = next++;
        } while (File(pieceName(i)).existsSync());
        task.activeConnections++;
        try {
          final data = await _piece(pieces[i]);
          if (_cancelled) return;
          final tmp = File('${pieceName(i)}.tmp');
          await tmp.writeAsBytes(data, flush: true);
          await tmp.rename(pieceName(i));
          task.hlsDone++;
        } catch (e, st) {
          if (_cancelled) return;
          failure ??= e;
          failureStack ??= st;
          cancelOthers();
        } finally {
          task.activeConnections--;
        }
      }
    }

    await Future.wait(List.generate(max(1, connections), (_) => worker()));
    task.activeConnections = 0;
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack ?? StackTrace.current);
    }
    if (_cancelled) return false;

    // Join: [init piece] + every piece in order → the .part file.
    final out = File(task.partPath);
    await out.parent.create(recursive: true);
    if (media.isSubtitle || task.mime == 'text/vtt') {
      final texts = [
        for (var i = 0; i < pieces.length; i++)
          utf8.decode(await File(pieceName(i)).readAsBytes(), allowMalformed: true),
      ];
      await out.writeAsString(mergeWebVtt(texts), flush: true);
      task.total = await out.length();
      task.received = task.total;
      try {
        await workDir.delete(recursive: true);
      } catch (_) {}
      return true;
    }
    final sink = out.openWrite();
    try {
      if (media.initUri != null) {
        sink.add(
          await fetchBytes(
            client,
            media.initUri!,
            task.headers,
            offset: media.initOffset,
            length: media.initLength,
          ),
        );
      }
      for (var i = 0; i < pieces.length; i++) {
        if (_cancelled) return false;
        await sink.addStream(File(pieceName(i)).openRead());
      }
    } finally {
      await sink.close();
    }
    if (_cancelled) return false;
    task.total = await out.length();
    task.received = task.total;
    try {
      await workDir.delete(recursive: true);
    } catch (_) {}
    return true;
  }

  void cancelOthers() {
    for (final r in _requests.toList()) {
      r.abort();
    }
  }

  Future<Uint8List> _piece(HlsSegment s) async {
    var attempt = 0;
    while (true) {
      HttpClientRequest? req;
      try {
        var data = await fetchBytes(
          client,
          s.uri,
          task.headers,
          offset: s.byteOffset,
          length: s.byteLength,
          onRequest: (r) {
            req = r;
            _requests.add(r);
          },
        );
        await limiter.acquire(data.length);
        final key = s.key;
        if (key != null && key.method == 'AES-128' && key.uri != null) {
          final Uint8List k;
          try {
            k = await (_keys[key.uri!] ??= fetchBytes(
              client,
              key.uri!,
              task.headers,
            ));
          } catch (_) {
            _keys.remove(key.uri!); // try the key again next time
            rethrow;
          }
          data = decryptAes128(data, k, key.iv ?? _ivFromSequence(s.sequence));
        }
        data = stripFakeHeader(data);
        task.received += data.length;
        onBytes(data.length);
        return data;
      } on HttpStatusError catch (e) {
        if (_cancelled || !e.retryable || ++attempt > maxRetries) rethrow;
      } catch (e) {
        if (_cancelled || ++attempt > maxRetries) rethrow;
      } finally {
        if (req != null) _requests.remove(req);
      }
      await Future<void>.delayed(
        Duration(milliseconds: min(15000, 500 * (1 << (attempt - 1)))),
      );
    }
  }
}
