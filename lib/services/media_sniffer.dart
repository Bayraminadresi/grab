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
    this.headers = const {},
    this.guessed = false,
  });

  final String url;

  /// The page (or frame) that asked for it, used as Referer.
  final String pageUrl;
  final bool isHls;

  /// Request headers the player sent (Referer, Origin, …).
  final Map<String, String> headers;

  /// Found only by its Range header; the type is checked when adding.
  final bool guessed;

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

const _notMediaExt = [
  'js', 'mjs', 'css', 'json', 'html', 'htm', 'xml', 'svg', 'png', 'jpg', 'jpeg', 'gif',
  'webp', 'avif', 'ico', 'bmp', 'woff', 'woff2', 'ttf', 'otf', 'eot', 'wasm', 'vtt', 'srt',
  'mpd', 'key', 'php',
];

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
  if (_pieceExt.contains(ext)) return null;
  // Ranged chunks of one file in the query (Facebook, Instagram): skip.
  if (u.queryParameters.containsKey('bytestart') || u.queryParameters.containsKey('range')) {
    return null;
  }
  if (_mediaExt.contains(ext) || RegExp(r'\.(mp4|webm|m4v|mkv|mov|mp3|m4a)/').hasMatch(path)) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers);
  }
  if (query.contains('mime=video') || query.contains('mime=audio')) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers);
  }
  // <video>/<audio> requests ask for "bytes=0-" first.
  final range = _header(headers, 'range');
  if (range != null && range.replaceAll(' ', '').startsWith('bytes=0-') && !_notMediaExt.contains(ext)) {
    return FoundMedia(url: url, pageUrl: pageUrl, isHls: false, headers: headers, guessed: true);
  }
  return null;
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
  function report(u){
    try {
      if (!u || typeof u !== 'string') return;
      u = new URL(u, location.href).href;
      if (u.indexOf('http') !== 0) return;
      window.flutter_inappwebview.callHandler('grabMedia', {url: u, page: location.href, hls: true});
    } catch(e) {}
  }
  function isPlaylist(t){ return typeof t === 'string' && t.slice(0, 7) === '#EXTM3U'; }
  try {
    var open = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function(m, u){ this.__grabUrl = u; return open.apply(this, arguments); };
    var send = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.send = function(){
      var x = this;
      x.addEventListener('load', function(){
        try {
          if ((x.responseType === '' || x.responseType === 'text') && isPlaylist(x.responseText)) report(x.responseURL || x.__grabUrl);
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
          if (!len || len < 5000000) r.clone().text().then(function(t){ if (isPlaylist(t)) report(r.url); }).catch(function(){});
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
  document.addEventListener('play', scan, true);
  document.addEventListener('loadedmetadata', scan, true);
})();
''';
