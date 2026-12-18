// Finds video and audio among the requests a web page makes.
//
// A page can load its video in three ways, and each is caught differently:
// 1. <video src="film.mp4">: the browser asks for the file with a
//    `Range: bytes=0-` header, so a ranged request that is not an image,
//    script or font is almost surely media, whatever its URL looks like.
// 2. HLS players (hls.js, video.js, JW Player) download an .m3u8 playlist
//    with XHR/fetch. Many sites hide the playlist behind URLs without
//    ".m3u8" (for example .txt or no extension), so a script inside every
//    frame also checks the answers: a playlist always starts with #EXTM3U.
// 3. Players usually run in an <iframe> from another site. Requests are
//    therefore watched at the network level (shouldInterceptRequest), which
//    sees every frame, not only the main page.

/// A video or audio file (or HLS playlist) a page loaded.
class FoundMedia {
  FoundMedia({
    required this.url,
    required this.pageUrl,
    required this.isHls,
    this.isDash = false,
    this.headers = const {},
    this.guessed = false,
    this.isSubtitle = false,
    this.name,
  });

  final String url;

  /// The page (or frame) that asked for it, used as Referer.
  final String pageUrl;
  final bool isHls;

  /// A DASH manifest (.mpd): picture and sound come separately.
  final bool isDash;

  /// A stream (HLS or DASH), not one file.
  bool get isStream => isHls || isDash;

  /// Request headers the player sent (Referer, Origin, …).
  final Map<String, String> headers;

  /// Not sure from the URL alone: its first bytes are checked before it is
  /// shown.
  final bool guessed;

  /// A subtitle file or subtitle playlist, not a video.
  bool isSubtitle;

  /// Name given by the playlist (for example the subtitle language).
  String? name;

  /// Title of the page, a better name than "index.m3u8".
  String? title;

  /// "1080p · ~1.2 GB", "245 MB", … filled in after a quick check.
  String? detail;

  /// The quick check is done (or running).
  bool inspected = false;

  /// Size found by the check, for sorting (-1 unknown).
  int bytes = -1;

  /// When the page asked for it; finds from before a video change are dropped.
  final DateTime foundAt = DateTime.now();

  /// What to show in the list.
  String get displayName {
    final l = label;
    final hasExt = RegExp(r'\.[A-Za-z0-9]{2,4}$').hasMatch(l);
    if (name != null && name!.isNotEmpty) return name!;
    final t = title?.trim();
    if (!isSubtitle && t != null && t.isNotEmpty && (isStream || !hasExt || l.length > 60)) return t;
    return l;
  }

  String get label {
    final u = Uri.tryParse(url);
    final seg = u?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const [];
    if (seg.isEmpty) return url;
    try {
      return Uri.decodeComponent(seg.last);
    } catch (_) {
      return seg.last;
    }
  }

  String get host => Uri.tryParse(url)?.host ?? '';
}

const _mediaExt = ['mp4', 'm4v', 'webm', 'mkv', 'mov', 'mp3', 'm4a', 'ogg', 'oga', 'flac', 'wav', 'aac', 'avi', 'flv', '3gp'];

// Pieces of a stream: alone they are only a few seconds.
const _pieceExt = ['ts', 'm4s', 'cmfv', 'cmfa', 'fmp4'];

/// Init pieces of DASH/fMP4 streams: init.mp4, init-stream0.m4s, v1_init.mp4…
final _initPiece = RegExp(r'(^|[-_])init(ialization)?([-_.][\w-]+)?\.(mp4|m4v|m4a|m4s|cmfv|cmfa)$');

final _numberedPiece = RegExp(
  r'^(file)?(sequence|segment|seg|chunk|frag|fragment|part|media|piece)[-_]?\d+\.(aac|ac3|ec3|mp3|m4a|mp4|m4v|webm|vtt|webvtt)$',
);

const _notMediaExt = [
  'js', 'mjs', 'css', 'json', 'html', 'htm', 'xml', 'svg', 'png', 'jpg', 'jpeg', 'gif',
  'webp', 'avif', 'ico', 'bmp', 'woff', 'woff2', 'ttf', 'otf', 'eot', 'wasm',
  'key', 'php',
];

const subtitleExt = ['vtt', 'webvtt', 'srt', 'ass', 'ssa', 'ttml', 'dfxp', 'sbv'];

String _ext(String path) {
  final last = path.split('/').last;
  final dot = last.lastIndexOf('.');
  return dot < 0 ? '' : last.substring(dot + 1).toLowerCase();
}

bool _blockedHost(String host) =>
    host.contains('googlevideo.com') || // YouTube: separate sound and picture
    host.contains('doubleclick.net') ||
    host.contains('googlesyndication.com') ||
    host.contains('google-analytics.com');

/// Decide from a request whether it is media worth offering.
FoundMedia? classifyRequest(
  String url,
  String pageUrl, {
  Map<String, String> headers = const {},
}) {
  final u = Uri.tryParse(url);
  if (u == null || !(u.scheme == 'http' || u.scheme == 'https')) return null;
  if (_blockedHost(u.host)) return null;
  final path = u.path.toLowerCase();
  final ext = _ext(path);
  final query = u.query.toLowerCase();

  if (ext == 'm3u8' || ext == 'm3u' || path.contains('.m3u8/')) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: true, headers: headers);
  }
  if (ext == 'mpd') {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, isDash: true, headers: headers);
  }
  final file = path.substring(path.lastIndexOf('/') + 1);
  // Numbered pieces of a stream: fileSequence12.aac, seg-3.mp4, chunk_7.vtt…
  // The playlist that lists them is found as .m3u8.
  if (_numberedPiece.hasMatch(file) || _initPiece.hasMatch(file)) return null;
  if (subtitleExt.contains(ext)) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers, isSubtitle: true);
  }
  if (_pieceExt.contains(ext)) return null;
  // Images, scripts and fonts are never the video, even when their path
  // contains ".mp4/" (thumbnails like /video.mp4/thumb-1000.jpg).
  if (_notMediaExt.contains(ext)) return null;
  // Ranged chunks of one file in the query (Facebook, Instagram): skip.
  if (u.queryParameters.containsKey('bytestart') || u.queryParameters.containsKey('range')) {
    return null;
  }
  if (_mediaExt.contains(ext)) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers);
  }
  // Less certain: checked by its first bytes before it is shown.
  if (RegExp(r'\.(mp4|webm|m4v|mkv|mov|mp3|m4a)/').hasMatch(path) ||
      query.contains('mime=video') ||
      query.contains('mime=audio')) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers, guessed: true);
  }
  // <video>/<audio> requests ask for "bytes=0-" first.
  final range = _header(headers, 'range');
  if (range != null && range.replaceAll(' ', '').startsWith('bytes=0-') && !_notMediaExt.contains(ext)) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers, guessed: true);
  }
  return null;
}

enum ContentKind { hls, dash, media, image, other }

/// What a file really is, from its first bytes ("magic numbers"). URLs and
/// even Content-Type headers lie; the bytes do not.
ContentKind sniffBytes(List<int> b) {
  if (b.length >= 16) {
    final head = String.fromCharCodes(b.take(b.length < 2000 ? b.length : 2000));
    if (head.contains('<MPD')) return ContentKind.dash;
  }
  bool at(int o, List<int> sig) {
    if (b.length < o + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (b[o + i] != sig[i]) return false;
    }
    return true;
  }

  bool ascii(int o, String t) => at(o, t.codeUnits);
  var start = 0;
  if (at(0, [0xEF, 0xBB, 0xBF])) start = 3; // UTF-8 BOM
  if (ascii(start, '#EXTM3U')) return ContentKind.hls;
  if (at(0, [0xFF, 0xD8, 0xFF]) ||
      at(0, [0x89, 0x50, 0x4E, 0x47]) ||
      ascii(0, 'GIF8') ||
      (ascii(0, 'RIFF') && ascii(8, 'WEBP')) ||
      ascii(4, 'ftypavif') ||
      ascii(4, 'ftypheic')) {
    return ContentKind.image;
  }
  if (ascii(4, 'ftyp') || ascii(4, 'moov') || ascii(4, 'moof') || ascii(4, 'styp') ||
      at(0, [0x1A, 0x45, 0xDF, 0xA3]) || // WebM / MKV
      (b.isNotEmpty && b[0] == 0x47 && (b.length < 189 || b[188] == 0x47)) || // MPEG-TS
      ascii(0, 'ID3') ||
      (b.length > 1 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) || // MP3/AAC
      ascii(0, 'OggS') ||
      ascii(0, 'fLaC') ||
      (ascii(0, 'RIFF') && (ascii(8, 'WAVE') || ascii(8, 'AVI ')))) {
    return ContentKind.media;
  }
  return ContentKind.other;
}

String? _header(Map<String, String> h, String name) {
  for (final e in h.entries) {
    if (e.key.toLowerCase() == name) return e.value;
  }
  return null;
}

/// Headers to send when downloading [m]: the player's own Referer/Origin
/// when known, else the page, plus the browser's User-Agent and cookies.
Map<String, String> downloadHeaders(
  FoundMedia m, {
  String? userAgent,
  String? cookies,
}) {
  final out = <String, String>{};
  final referer = _header(m.headers, 'referer');
  final origin = _header(m.headers, 'origin');
  if (referer != null) {
    out['Referer'] = referer;
  } else if (m.pageUrl.isNotEmpty) {
    out['Referer'] = m.pageUrl;
  }
  if (origin != null) out['Origin'] = origin;
  final ua = _header(m.headers, 'user-agent') ?? userAgent;
  if (ua != null) out['User-Agent'] = ua;
  if (cookies != null && cookies.isNotEmpty) out['Cookie'] = cookies;
  return out;
}

/// Runs in every frame. Wraps XHR and fetch and reports any answer that is
/// an HLS playlist, plus <video>/<audio> sources that are real URLs.
const sniffScript = r'''
(function(){
  if (window.__grabSniff) return; window.__grabSniff = true;
  function report(u, dash){
    try {
      if (!u || typeof u !== 'string') return;
      u = new URL(u, location.href).href;
      if (u.indexOf('http') !== 0) return;
      window.flutter_inappwebview.callHandler('grabMedia', {url: u, page: location.href, hls: !dash, dash: !!dash});
    } catch(e) {}
  }
  function isPlaylist(t){ return typeof t === 'string' && t.slice(0, 7) === '#EXTM3U'; }
  function isDash(t){ return typeof t === 'string' && t.slice(0, 2000).indexOf('<MPD') >= 0; }
  try {
    var open = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function(m, u){ this.__grabUrl = u; return open.apply(this, arguments); };
    var send = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.send = function(){
      var x = this;
      x.addEventListener('load', function(){
        try {
          if (x.responseType === '' || x.responseType === 'text') {
            var t = x.responseText;
            if (isPlaylist(t)) report(x.responseURL || x.__grabUrl);
            else if (isDash(t)) report(x.responseURL || x.__grabUrl, true);
          }
        } catch(e) {}
      });
      return send.apply(this, arguments);
    };
  } catch(e) {}
  try {
    var f = window.fetch;
    if (f) window.fetch = function(){
      return f.apply(this, arguments).then(function(r){
        try {
          var len = parseInt(r.headers.get('content-length') || '0', 10);
          if (!len || len < 5000000) r.clone().text().then(function(t){ if (isPlaylist(t)) report(r.url); else if (isDash(t)) report(r.url, true); }).catch(function(){});
        } catch(e) {}
        return r;
      });
    };
  } catch(e) {}
  function scan(){
    try {
      document.querySelectorAll('video,audio,source').forEach(function(e){
        [e.currentSrc, e.src].forEach(function(s){
          if (s && s.indexOf('http') === 0) window.flutter_inappwebview.callHandler('grabMedia', {url: s, page: location.href, hls: false});
        });
      });
    } catch(e) {}
  }
  // A player that drops its video for another one empties the element:
  // the old finds are no longer what the page shows.
  document.addEventListener('emptied', function(){
    try { window.flutter_inappwebview.callHandler('grabReset', {page: location.href}); } catch(e) {}
  }, true);
  document.addEventListener('play', scan, true);
  document.addEventListener('loadedmetadata', scan, true);
})();
''';
