import 'dart:io';
import 'dart:math';

import 'package:xml/xml.dart';

import 'hls.dart';
import 'http_util.dart';

/// MPEG-DASH (.mpd): a manifest that lists picture and sound separately,
/// each in several qualities. A chosen picture and sound are turned into
/// [HlsMedia] (init piece + pieces), so the HLS downloader fetches them.

class DashRep {
  DashRep({
    required this.id,
    required this.kind,
    required this.bandwidth,
    required this.width,
    required this.height,
    required this.mime,
    required this.codecs,
    required this.lang,
    required this.label,
    required this.source,
  });

  final String id;

  /// 'video', 'audio' or 'text'.
  final String kind;
  final int bandwidth;
  final int width;
  final int height;
  final String mime;
  final String codecs;
  final String? lang;
  final String? label;
  /// Where its pieces are.
  final DashSource source;

  /// A text track that is one plain file (WebVTT/SRT), not pieces.
  Uri? get singleFile => source.single;

  bool get isFmp4 => mime.contains('mp4');

  String get qualityLabel {
    final kbps = (bandwidth / 1000).round();
    if (kind == 'video') {
      final s = min(width, height);
      return s > 0 ? '${s}p · $kbps kbps' : '$kbps kbps';
    }
    final l = label ?? lang;
    return l == null ? '$kbps kbps' : '$l · $kbps kbps';
  }

  /// Pieces of this track. A track that is one big file is split into
  /// byte ranges so it downloads over several connections.
  Future<HlsMedia> toMedia(HttpClient client, Map<String, String> headers, double duration) async {
    final s = source;
    if (s.single != null && s.segments.isEmpty) {
      final p = await probe(client, s.single.toString(), headers);
      const chunk = 4 * 1024 * 1024;
      final segs = <HlsSegment>[];
      if (p.total > 0 && p.ranges) {
        for (var o = 0, i = 0; o < p.total; o += chunk, i++) {
          segs.add(HlsSegment(
            uri: s.single!,
            sequence: i,
            byteOffset: o,
            byteLength: min(chunk, p.total - o),
          ));
        }
      } else {
        segs.add(HlsSegment(uri: s.single!, sequence: 0));
      }
      return HlsMedia(segments: segs, endList: true, duration: duration);
    }
    return HlsMedia(
      segments: s.segments,
      endList: true,
      duration: duration,
      initUri: s.init,
      initOffset: s.initOffset,
      initLength: s.initLength,
    );
  }
}

/// Where a track's pieces are: an init piece and pieces, or one file.
class DashSource {
  Uri? init;
  int? initOffset;
  int? initLength;
  Uri? single;
  List<HlsSegment> segments = [];
}

class DashManifest {
  DashManifest({
    required this.videos,
    required this.audios,
    required this.texts,
    required this.duration,
    required this.live,
    required this.drm,
  });

  /// Best first.
  final List<DashRep> videos;
  final List<DashRep> audios;
  final List<DashRep> texts;

  /// Seconds.
  final double duration;
  final bool live;
  final bool drm;

  DashRep? byId(String? id, String kind) {
    if (id == null) return null;
    for (final r in [...videos, ...audios, ...texts]) {
      if (r.id == id && r.kind == kind) return r;
    }
    return null;
  }

  /// Sound to go with a picture: same language as the first, best quality.
  DashRep? get bestAudio => audios.isEmpty ? null : audios.first;
}

class DashError implements Exception {
  DashError(this.code);
  final String code;
  @override
  String toString() => 'DashError($code)';
}

Future<DashManifest> loadDash(HttpClient client, String url, Map<String, String> headers) async {
  final uri = Uri.parse(url);
  return parseDash(await fetchText(client, uri, headers), uri);
}

/// "PT1H2M3.5S" → 3723.5
double parseIsoDuration(String? s) {
  if (s == null) return 0;
  final m = RegExp(r'^P(?:(\d+(?:\.\d+)?)D)?T?(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?$')
      .firstMatch(s.trim());
  if (m == null) return 0;
  double g(int i) => double.tryParse(m.group(i) ?? '') ?? 0;
  return g(1) * 86400 + g(2) * 3600 + g(3) * 60 + g(4);
}

bool looksLikeDash(String text) {
  final head = text.length > 2000 ? text.substring(0, 2000) : text;
  return head.contains('<MPD');
}

XmlElement? _child(XmlElement e, String name) {
  for (final c in e.childElements) {
    if (c.name.local == name) return c;
  }
  return null;
}

Iterable<XmlElement> _children(XmlElement e, String name) =>
    e.childElements.where((c) => c.name.local == name);

String? _attr(XmlElement? e, String name) => e?.getAttribute(name);

Uri _base(Uri parent, XmlElement e) {
  final b = _child(e, 'BaseURL');
  final t = b?.innerText.trim();
  return t == null || t.isEmpty ? parent : parent.resolve(t);
}

/// Fill a `$RepresentationID$/$Number%05d$/…` template.
String fillTemplate(String t, {required String id, required int bandwidth, int? number, int? time}) {
  return t.replaceAllMapped(RegExp(r'\$(RepresentationID|Number|Time|Bandwidth|)(%0(\d+)d)?\$'), (m) {
    final name = m.group(1)!;
    if (name.isEmpty) return r'$';
    String v;
    switch (name) {
      case 'RepresentationID':
        return id;
      case 'Number':
        v = '${number ?? 0}';
      case 'Time':
        v = '${time ?? 0}';
      default:
        v = '$bandwidth';
    }
    final w = int.tryParse(m.group(3) ?? '');
    return w == null ? v : v.padLeft(w, '0');
  });
}

DashManifest parseDash(String text, Uri url) {
  final doc = XmlDocument.parse(text);
  final mpd = doc.rootElement;
  if (mpd.name.local != 'MPD') throw DashError('format');
  final live = _attr(mpd, 'type') == 'dynamic';
  var duration = parseIsoDuration(_attr(mpd, 'mediaPresentationDuration'));
  final mpdBase = _base(url, mpd);
  final periods = _children(mpd, 'Period').toList();
  if (periods.isEmpty) throw DashError('empty');
  // Video on demand: the first period is the film (later ones are rare).
  final period = periods.first;
  final pDur = parseIsoDuration(_attr(period, 'duration'));
  if (duration <= 0) duration = pDur;
  final periodDuration = pDur > 0 ? pDur : duration;
  final pBase = _base(mpdBase, period);

  final videos = <DashRep>[], audios = <DashRep>[], texts = <DashRep>[];
  var drm = false;
  for (final set in _children(period, 'AdaptationSet')) {
    final setProtected = _children(set, 'ContentProtection').isNotEmpty;
    final sBase = _base(pBase, set);
    final setMime = _attr(set, 'mimeType') ?? '';
    final setType = _attr(set, 'contentType');
    final lang = _attr(set, 'lang');
    final label = _child(set, 'Label')?.innerText.trim();
    for (final rep in _children(set, 'Representation')) {
      if (setProtected || _children(rep, 'ContentProtection').isNotEmpty) {
        drm = true;
        continue;
      }
      final mime = _attr(rep, 'mimeType') ?? setMime;
      final codecs = _attr(rep, 'codecs') ?? _attr(set, 'codecs') ?? '';
      final kind = setType ??
          (mime.startsWith('video')
              ? 'video'
              : mime.startsWith('audio')
                  ? 'audio'
                  : (mime.startsWith('text') || mime.contains('ttml') || codecs.contains('wvtt') || codecs.contains('stpp'))
                      ? 'text'
                      : 'other');
      if (kind != 'video' && kind != 'audio' && kind != 'text') continue;
      final id = _attr(rep, 'id') ?? '${videos.length + audios.length + texts.length}';
      final bw = int.tryParse(_attr(rep, 'bandwidth') ?? '') ?? 0;
      final rBase = _base(sBase, rep);
      final source = _sourceOf(set, rep, rBase, id: id, bandwidth: bw, periodDuration: periodDuration);
      final r = DashRep(
        id: id,
        kind: kind,
        bandwidth: bw,
        width: int.tryParse(_attr(rep, 'width') ?? _attr(set, 'width') ?? '') ?? 0,
        height: int.tryParse(_attr(rep, 'height') ?? _attr(set, 'height') ?? '') ?? 0,
        mime: mime,
        codecs: codecs,
        lang: _attr(rep, 'lang') ?? lang,
        label: label == null || label.isEmpty ? null : label,
        source: source,
      );
      switch (kind) {
        case 'video':
          videos.add(r);
        case 'audio':
          audios.add(r);
        default:
          // Only plain subtitle files can be saved as they are.
          if (r.singleFile != null && source.segments.isEmpty) texts.add(r);
      }
    }
  }
  videos.sort((a, b) {
    final h = min(b.width, b.height).compareTo(min(a.width, a.height));
    return h != 0 ? h : b.bandwidth.compareTo(a.bandwidth);
  });
  audios.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
  return DashManifest(
    videos: videos,
    audios: audios,
    texts: texts,
    duration: duration,
    live: live,
    drm: drm && videos.isEmpty && audios.isEmpty,
  );
}

DashSource _sourceOf(
  XmlElement set,
  XmlElement rep,
  Uri base, {
  required String id,
  required int bandwidth,
  required double periodDuration,
}) {
  final src = DashSource();
  final tpl = _child(rep, 'SegmentTemplate') ?? _child(set, 'SegmentTemplate');
  final outerTpl = _child(rep, 'SegmentTemplate') != null ? _child(set, 'SegmentTemplate') : null;
  String? ta(String n) => _attr(tpl, n) ?? _attr(outerTpl, n);
  if (tpl != null) {
    final timescale = int.tryParse(ta('timescale') ?? '') ?? 1;
    final startNumber = int.tryParse(ta('startNumber') ?? '') ?? 1;
    final media = ta('media');
    final init = ta('initialization');
    if (init != null) src.init = base.resolve(fillTemplate(init, id: id, bandwidth: bandwidth));
    if (media == null) return src;
    final timeline = _child(tpl, 'SegmentTimeline') ?? (outerTpl == null ? null : _child(outerTpl, 'SegmentTimeline'));
    var n = startNumber;
    if (timeline != null) {
      var t = 0;
      final ss = _children(timeline, 'S').toList();
      for (var k = 0; k < ss.length; k++) {
        final s = ss[k];
        if (_attr(s, 't') != null) t = int.parse(_attr(s, 't')!);
        final dur = int.tryParse(_attr(s, 'd') ?? '') ?? 0;
        var r = int.tryParse(_attr(s, 'r') ?? '') ?? 0;
        if (r < 0) {
          // Repeat until the next S or the end of the period.
          final end = k + 1 < ss.length && _attr(ss[k + 1], 't') != null
              ? int.parse(_attr(ss[k + 1], 't')!)
              : (periodDuration * timescale).round();
          r = dur <= 0 ? 0 : max(0, ((end - t) / dur).ceil() - 1);
        }
        for (var i = 0; i <= r; i++) {
          src.segments.add(HlsSegment(
            uri: base.resolve(fillTemplate(media, id: id, bandwidth: bandwidth, number: n, time: t)),
            sequence: n,
          ));
          n++;
          t += dur;
        }
      }
    } else {
      final d = int.tryParse(ta('duration') ?? '') ?? 0;
      if (d <= 0 || periodDuration <= 0) throw DashError('format');
      final count = (periodDuration * timescale / d).ceil();
      for (var i = 0; i < count; i++) {
        src.segments.add(HlsSegment(
          uri: base.resolve(fillTemplate(media, id: id, bandwidth: bandwidth, number: n, time: i * d)),
          sequence: n,
        ));
        n++;
      }
    }
    return src;
  }
  final list = _child(rep, 'SegmentList') ?? _child(set, 'SegmentList');
  if (list != null) {
    final ini = _child(list, 'Initialization');
    if (ini != null) {
      src.init = _attr(ini, 'sourceURL') != null ? base.resolve(_attr(ini, 'sourceURL')!) : base;
      final range = _range(_attr(ini, 'range'));
      if (range != null) {
        src.initOffset = range.$1;
        src.initLength = range.$2;
      }
    }
    var i = 0;
    for (final s in _children(list, 'SegmentURL')) {
      final r = _range(_attr(s, 'mediaRange'));
      src.segments.add(HlsSegment(
        uri: _attr(s, 'media') != null ? base.resolve(_attr(s, 'media')!) : base,
        sequence: i++,
        byteOffset: r?.$1,
        byteLength: r?.$2,
      ));
    }
    return src;
  }
  // SegmentBase or nothing: the track is one file at its BaseURL.
  src.single = base;
  return src;
}

/// "100-299" → (100, 200)
(int, int)? _range(String? s) {
  if (s == null) return null;
  final p = s.split('-');
  if (p.length != 2) return null;
  final a = int.tryParse(p[0]), b = int.tryParse(p[1]);
  if (a == null || b == null || b < a) return null;
  return (a, b - a + 1);
}

/// Rough size of a quality: bit rate × length.
int estimateDashSize(DashRep v, DashRep? a, double seconds) {
  final bw = v.bandwidth + (a?.bandwidth ?? 0);
  return bw <= 0 || seconds <= 0 ? -1 : (bw * seconds / 8).round();
}
