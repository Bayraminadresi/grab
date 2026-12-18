import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import 'add_link_sheet.dart';

/// A video or audio file the page loaded.
class FoundMedia {
  FoundMedia(this.url, this.pageUrl, this.isHls);
  final String url;
  final String pageUrl;
  final bool isHls;

  String get label {
    final u = Uri.tryParse(url);
    final seg = u?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const [];
    return seg.isEmpty ? url : Uri.decodeComponent(seg.last);
  }

  String get host => Uri.tryParse(url)?.host ?? '';
}

const _mediaExt = ['.mp4', '.m4v', '.webm', '.mkv', '.mov', '.mp3', '.m4a', '.ogg', '.flac', '.wav'];

/// Decides from a URL whether it is a whole media file or an HLS playlist.
/// Pieces of a stream (.ts, .m4s) and ranged chunks are left out: alone they
/// are only a few seconds of video.
FoundMedia? classifyMedia(String url, String pageUrl) {
  final u = Uri.tryParse(url);
  if (u == null || !(u.scheme == 'http' || u.scheme == 'https')) return null;
  final path = u.path.toLowerCase();
  if (path.endsWith('.m3u8')) return FoundMedia(url, pageUrl, true);
  if (u.host.contains('googlevideo.com')) return null; // YouTube: split streams
  if (u.queryParameters.containsKey('range') || u.queryParameters.containsKey('bytestart')) return null;
  for (final e in _mediaExt) {
    if (path.endsWith(e)) return FoundMedia(url, pageUrl, false);
  }
  return null;
}

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key, this.initialUrl});
  final String? initialUrl;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  InAppWebViewController? _web;
  final _address = TextEditingController();
  final _focus = FocusNode();
  final Map<String, FoundMedia> _found = {};
  String _pageUrl = '';
  int _progress = 100;
  bool _canBack = false;
  String? _userAgent;

  static const _home = 'https://duckduckgo.com/';

  // Finds <video>/<audio> sources that are real URLs (not blob:).
  static const _scanJs = '''
(function(){
  var out=[];
  document.querySelectorAll('video,audio,source').forEach(function(e){
    [e.currentSrc,e.src].forEach(function(s){ if(s && s.indexOf('http')===0) out.push(s); });
  });
  return JSON.stringify(out);
})();
''';

  @override
  void dispose() {
    _address.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go(String text) {
    var t = text.trim();
    if (t.isEmpty) return;
    final looksUrl = !t.contains(' ') && (t.startsWith('http') || RegExp(r'^[\w-]+(\.[\w-]+)+(/.*)?$').hasMatch(t));
    if (looksUrl && !t.startsWith('http')) t = 'https://$t';
    final url = looksUrl ? t : 'https://duckduckgo.com/?q=${Uri.encodeQueryComponent(t)}';
    _web?.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    _focus.unfocus();
  }

  void _add(String url) {
    final m = classifyMedia(url, _pageUrl);
    if (m == null || _found.containsKey(url)) return;
    setState(() => _found[url] = m);
  }

  Future<void> _scan() async {
    final r = await _web?.evaluateJavascript(source: _scanJs);
    if (r is String) {
      try {
        for (final s in (jsonDecode(r) as List).cast<String>()) {
          _add(s);
        }
      } catch (_) {}
    }
  }

  /// Referer, User-Agent and the site's cookies: without them many video
  /// servers answer 403.
  Future<Map<String, String>> _headersFor(String url, String pageUrl) async {
    _userAgent ??= await _web?.evaluateJavascript(source: 'navigator.userAgent') as String?;
    final cookies = await CookieManager.instance().getCookies(url: WebUri(url));
    return {
      'User-Agent': ?_userAgent,
      if (pageUrl.isNotEmpty) 'Referer': pageUrl,
      if (cookies.isNotEmpty) 'Cookie': cookies.map((c) => '${c.name}=${c.value}').join('; '),
    };
  }

  Future<void> _download(FoundMedia m) async {
    final headers = await _headersFor(m.url, m.pageUrl);
    if (!mounted) return;
    await showAddLink(context, url: m.url, headers: headers);
  }

  Future<void> _showFound() async {
    await _scan();
    if (!mounted) return;
    final items = _found.values.toList().reversed.toList();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(S.foundMedia, style: theme.textTheme.titleMedium),
                ),
                if (items.isEmpty)
                  Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 8), child: Text(S.noMedia)),
                for (final m in items)
                  ListTile(
                    leading: Icon(m.isHls ? Icons.live_tv_outlined : Icons.movie_outlined),
                    title: Text(m.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${m.isHls ? 'HLS · ' : ''}${m.host}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: const Icon(Icons.download),
                    onTap: () {
                      Navigator.pop(ctx);
                      _download(m);
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: Text(S.mediaHint, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_canBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _web?.goBack();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: TextField(
            controller: _address,
            focusNode: _focus,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            decoration: InputDecoration(
              hintText: S.searchOrUrl,
              border: InputBorder.none,
              isDense: true,
            ),
            onTap: () => _address.selection = TextSelection(baseOffset: 0, extentOffset: _address.text.length),
            onSubmitted: _go,
          ),
          actions: [
            IconButton(icon: const Icon(Icons.refresh), onPressed: () => _web?.reload()),
          ],
          bottom: _progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(value: _progress / 100, minHeight: 2),
                )
              : null,
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _showFound,
          backgroundColor: _found.isEmpty ? theme.colorScheme.surfaceContainerHighest : null,
          icon: Badge(
            isLabelVisible: _found.isNotEmpty,
            label: Text('${_found.length}'),
            child: const Icon(Icons.video_library_outlined),
          ),
          label: Text(S.videosFound(_found.length)),
        ),
        body: InAppWebView(
          initialUrlRequest: URLRequest(url: WebUri(widget.initialUrl ?? _home)),
          initialSettings: InAppWebViewSettings(
            useOnLoadResource: true,
            useOnDownloadStart: true,
            javaScriptEnabled: true,
            mediaPlaybackRequiresUserGesture: true,
            supportMultipleWindows: false,
            allowsInlineMediaPlayback: true,
          ),
          onWebViewCreated: (c) => _web = c,
          onLoadStart: (c, url) {
            final u = url?.toString() ?? '';
            setState(() {
              if (Uri.tryParse(u)?.host != Uri.tryParse(_pageUrl)?.host) _found.clear();
              _pageUrl = u;
              if (!_focus.hasFocus) _address.text = u;
            });
          },
          onLoadStop: (c, url) async {
            _canBack = await c.canGoBack();
            if (mounted) setState(() {});
            await _scan();
          },
          onUpdateVisitedHistory: (c, url, _) async {
            _pageUrl = url?.toString() ?? _pageUrl;
            if (!_focus.hasFocus) _address.text = _pageUrl;
            _canBack = await c.canGoBack();
            if (mounted) setState(() {});
          },
          onProgressChanged: (c, p) => setState(() => _progress = p),
          onLoadResource: (c, r) {
            final u = r.url?.toString();
            if (u != null) _add(u);
          },
          onDownloadStarting: (c, req) async {
            final url = req.url.toString();
            final headers = await _headersFor(url, _pageUrl);
            if (req.userAgent != null) headers['User-Agent'] = req.userAgent!;
            if (context.mounted) {
              await showAddLink(context, url: url, headers: headers, suggestedName: req.suggestedFilename);
            }
            return DownloadStartResponse(handled: true);
          },
        ),
      ),
    );
  }
}
