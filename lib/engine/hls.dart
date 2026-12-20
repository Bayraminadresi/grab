import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'dash.dart';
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
    this.discontinuity = false,
  });

  final Uri uri;
  final int sequence;
  final HlsKey? key;
  final int? byteOffset;
  final int? byteLength;

  /// After #EXT-X-DISCONTINUITY: time stamps (and maybe the encoding) start again here.
  final bool discontinuity;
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

  /// Sound playlist of each AUDIO group (the DEFAULT one, else the first).
  Map<String, Uri> audioGroups = const {};

  /// The separate sound for [v], or null when its sound is inside it.
  Uri? audioFor(HlsVariant v) => v.audioGroup == null ? null : audioGroups[v.audioGroup];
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
    final groups = <String, Uri>{};
    for (final l in lines) {
      if (!l.startsWith('#EXT-X-MEDIA:')) continue;
      final a = parseAttributes(l.substring(l.indexOf(':') + 1));
      if (a['TYPE'] == 'AUDIO' && a['URI'] != null && a['GROUP-ID'] != null) {
        audioWithUri.add(a['GROUP-ID']!);
        final u = base.resolve(a['URI']!);
        audio.add(u);
        if (!groups.containsKey(a['GROUP-ID']!) || a['DEFAULT'] == 'YES') groups[a['GROUP-ID']!] = u;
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
    return HlsPlaylist.master(cleaned, subtitles, audio)..audioGroups = groups;
  }

  var seq = 0;
  HlsKey? key;
  Uri? initUri;
  int? initOffset, initLength;
  var endList = false;
  var duration = 0.0;
  double? pendingDuration;
  var pendingBreak = false;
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
    } else if (l.trim() == '#EXT-X-DISCONTINUITY') {
      pendingBreak = true;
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
          discontinuity: pendingBreak,
        ),
      );
      pendingBreak = false;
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
/// Start and end piece of each part of [media] between discontinuities.
List<(int, int)> streamRuns(HlsMedia media) {
  final runs = <(int, int)>[];
  var start = 0;
  for (var i = 1; i < media.segments.length; i++) {
    if (media.segments[i].discontinuity) {
      runs.add((start, i));
      start = i;
    }
  }
  runs.add((start, media.segments.length));
  return runs;
}

/// Whether the copy into MP4 worked: the muxer answers `ok:<microseconds>`
/// (or null from older code and tests). A copy much shorter than the
/// playlist means the writer stopped early, so the file would be cut.
bool muxWorked(String? why, double playlistSeconds) {
  if (why == null) return true;
  if (!why.startsWith('ok:')) return false;
  final us = int.tryParse(why.substring(3));
  if (us == null) return true;
  if (playlistSeconds < 30) return true;
  return us / 1e6 >= playlistSeconds * 0.97 - 5;
}

class HlsDownloader {
  HlsDownloader({
    required this.task,
    required this.client,
    required this.limiter,
    required this.connections,
    required this.workDir,
    required this.onBytes,
    this.maxRetries = 6,
    this.muxer,
  });

  /// Copies picture (+ sound) into one MP4: (video, audio, out) → null when
  /// it worked. Null in tests and when not available.
  final Future<String?> Function(String video, String? audio, String out)? muxer;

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
    final video = await _loadMain();
    final audio = await _loadAudio();
    for (final m in [video, ?audio]) {
      if (!m.endList) throw HlsError('live');
      if (m.hasUnsupportedKey) throw HlsError('drm');
      if (m.segments.isEmpty) throw HlsError('empty');
    }
    final subtitle = video.isSubtitle || task.mime == 'text/vtt';

    await workDir.create(recursive: true);
    final audioDir = Directory('${workDir.path}/a');
    if (audio != null) await audioDir.create(recursive: true);
    // Picture pieces keep their old names, so downloads paused by an older
    // version continue.
    String name(Directory d, int i) => '${d.path}/${i.toString().padLeft(6, '0')}.seg';
    final jobs = <(HlsSegment, String)>[
      for (var i = 0; i < video.segments.length; i++) (video.segments[i], name(workDir, i)),
      if (audio != null)
        for (var i = 0; i < audio.segments.length; i++) (audio.segments[i], name(audioDir, i)),
    ];
    task.hlsTotal = jobs.length;

    var done = 0;
    var bytes = 0;
    for (final j in jobs) {
      final f = File(j.$2);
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
          if (next >= jobs.length) return;
          i = next++;
        } while (File(jobs[i].$2).existsSync());
        task.activeConnections++;
        try {
          final data = await _piece(jobs[i].$1);
          if (_cancelled) return;
          final tmp = File('${jobs[i].$2}.tmp');
          await tmp.writeAsBytes(data, flush: true);
          await tmp.rename(jobs[i].$2);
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

    final out = File(task.partPath);
    await out.parent.create(recursive: true);
    if (subtitle) {
      final texts = [
        for (var i = 0; i < video.segments.length; i++)
          utf8.decode(await File(name(workDir, i)).readAsBytes(), allowMalformed: true),
      ];
      await out.writeAsString(mergeWebVtt(texts), flush: true);
      return _done(out);
    }

    // Copy into an MP4 when there is separate sound, or the pieces are
    // MPEG-TS (many players cannot seek in .ts).
    final mux = muxer;
    final wantMux = mux != null && (audio != null || !video.isFmp4);
    // A retry after a failed copy into MP4 had its name changed to .ts.
    if (wantMux && !task.fileName.toLowerCase().endsWith('.mp4')) task.fileName = _withExt(task.fileName, 'mp4');
    if (!wantMux) {
      if (!await _join(video, (i) => name(workDir, i), File(task.partPath))) return false;
      if (audio != null) {
        final audioJoin = File('${workDir.path}/audio.join');
        if (!await _join(audio, (i) => name(audioDir, i), audioJoin)) return false;
        await _keepAudioBeside(audioJoin, audio);
      }
      return _done(out);
    }

    // The parts between discontinuities are copied one after another: their
    // time stamps start again, which one long file would hide from the MP4
    // writer (it then silently stops at the first such place).
    var videoRuns = streamRuns(video);
    var audioRuns = audio == null ? null : streamRuns(audio);
    if (audioRuns != null && audioRuns.length != videoRuns.length) {
      videoRuns = [(0, video.segments.length)];
      audioRuns = [(0, audio!.segments.length)];
    }
    final videoJoins = <File>[];
    for (final (k, (from, to)) in videoRuns.indexed) {
      final f = File('${workDir.path}/video.$k.join');
      if (!await _join(video, (i) => name(workDir, i), f, from: from, to: to)) return false;
      videoJoins.add(f);
    }
    final audioJoins = <File>[];
    for (final (k, (from, to)) in (audioRuns ?? const <(int, int)>[]).indexed) {
      final f = File('${workDir.path}/audio.$k.join');
      if (!await _join(audio!, (i) => name(audioDir, i), f, from: from, to: to)) return false;
      audioJoins.add(f);
    }

    task.merging = true;
    onBytes(0);
    String? why;
    try {
      why = await mux(
        videoJoins.map((f) => f.path).join('\n'),
        audio == null ? null : audioJoins.map((f) => f.path).join('\n'),
        task.partPath,
      );
    } catch (e) {
      why = 'error:$e';
    } finally {
      task.merging = false;
    }
    if (_cancelled) return false;
    final merged = File(task.partPath);
    bool good() => muxWorked(why, video.duration) && merged.existsSync() && merged.lengthSync() > 0;
    if (good()) return _done(merged);
    // It came out short: Android's reader stopped somewhere (a broken or
    // differently made piece). Read each piece on its own, so a bad one
    // costs only itself. Pieces with an init part (fMP4) cannot be read alone.
    if (why != null && why.startsWith('ok:') && video.initUri == null &&
        (audio == null || (audio.initUri == null && audio.segments.length == video.segments.length))) {
      try {
        if (merged.existsSync()) await merged.delete();
      } catch (_) {}
      task.merging = true;
      onBytes(0);
      try {
        why = await mux(
          [for (var i = 0; i < video.segments.length; i++) name(workDir, i)].join('\n'),
          audio == null ? null : [for (var i = 0; i < audio.segments.length; i++) name(audioDir, i)].join('\n'),
          task.partPath,
        );
      } catch (e) {
        why = 'error:$e';
      } finally {
        task.merging = false;
      }
      if (_cancelled) return false;
      if (good()) return _done(merged);
    }
    try {
      if (merged.existsSync()) await merged.delete();
    } catch (_) {}

    // Could not copy into MP4 (an unusual codec, or the copy came out short):
    // keep the joined pieces as they are, and the sound as its own file next
    // to the picture.
    task.fileName = _withExt(task.fileName, video.isFmp4 ? 'mp4' : 'ts');
    final fallback = File(task.partPath);
    if (!await _concat(videoJoins, fallback)) return false;
    task.note = 'notmp4';
    if (audio != null) {
      final audioJoin = File('${workDir.path}/audio.join');
      if (!await _concat(audioJoins, audioJoin)) return false;
      await _keepAudioBeside(audioJoin, audio);
      task.note = 'audioapart';
    }
    return _done(fallback);
  }

  Future<HlsMedia> _loadMain() async {
    if (task.kind == TaskKind.dash) {
      final m = await loadDash(client, task.url, task.headers);
      if (m.live) throw HlsError('live');
      final rep = m.byId(task.rep, 'video') ?? m.byId(task.rep, 'audio') ?? m.byId(task.rep, 'text') ??
          (m.videos.isNotEmpty ? m.videos.first : (m.audios.isNotEmpty ? m.audios.first : null));
      if (rep == null) throw HlsError(m.drm ? 'drm' : 'empty');
      return rep.toMedia(client, task.headers, m.duration);
    }
    final playlist = await loadPlaylist(client, task.url, task.headers);
    if (playlist.isMaster) {
      // Should not happen (the quality is chosen when adding); take the best.
      if (playlist.variants.isEmpty) throw HlsError('empty');
      final best = playlist.variants.first;
      task.url = best.uri.toString();
      task.audioUrl ??= playlist.audioFor(best)?.toString();
      return _loadMain();
    }
    return playlist.media!;
  }

  Future<HlsMedia?> _loadAudio() async {
    if (task.kind == TaskKind.dash) {
      if (task.audioRep == null) return null;
      final m = await loadDash(client, task.url, task.headers);
      final rep = m.byId(task.audioRep, 'audio');
      return rep?.toMedia(client, task.headers, m.duration);
    }
    final a = task.audioUrl;
    if (a == null) return null;
    final pl = await loadPlaylist(client, a, task.headers);
    return pl.media;
  }

  /// [init piece] + every piece in order → [out].
  Future<bool> _join(HlsMedia media, String Function(int) piece, File out, {int from = 0, int? to}) async {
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
      for (var i = from; i < (to ?? media.segments.length); i++) {
        if (_cancelled) return false;
        await sink.addStream(File(piece(i)).openRead());
      }
    } finally {
      await sink.close();
    }
    return !_cancelled;
  }

  Future<void> _keepAudioBeside(File audioJoin, HlsMedia audio) async {
    final dot = task.fileName.lastIndexOf('.');
    final base = dot > 0 ? task.fileName.substring(0, dot) : task.fileName;
    final ext = audio.isFmp4 ? 'm4a' : (audio.segments.first.uri.path.toLowerCase().endsWith('.aac') ? 'aac' : 'ts');
    final target = uniqueFileName(task.dir, '$base - audio.$ext');
    await _move(audioJoin, '${task.dir}/$target');
  }

  /// The work folder and the downloads folder are on different file
  /// systems on Android, where rename fails: copy then.
  /// The run files one after another in [out] (moved when there is one).
  Future<bool> _concat(List<File> parts, File out) async {
    if (parts.length == 1) {
      await _move(parts.single, out.path);
      return true;
    }
    final sink = out.openWrite();
    try {
      for (final p in parts) {
        if (_cancelled) return false;
        await sink.addStream(p.openRead());
      }
    } finally {
      await sink.close();
    }
    for (final p in parts) {
      try {
        await p.delete();
      } catch (_) {}
    }
    return !_cancelled;
  }

  Future<void> _move(File from, String to) async {
    try {
      await from.rename(to);
    } on FileSystemException {
      await from.copy(to);
      await from.delete();
    }
  }

  Future<bool> _done(File out) async {
    task.total = await out.length();
    task.received = task.total;
    try {
      await workDir.delete(recursive: true);
    } catch (_) {}
    return true;
  }

  static String _withExt(String name, String ext) {
    final dot = name.lastIndexOf('.');
    return '${dot > 0 ? name.substring(0, dot) : name}.$ext';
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
