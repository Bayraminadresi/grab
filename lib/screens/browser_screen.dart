import 'dart:collection';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/hls.dart';
import '../main.dart';
import '../services/media_sniffer.dart';
import '../strings.dart';
import 'add_link_sheet.dart';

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

  final Set<String> _checking = {};

  void _add(String url, {String? page, Map<String, String> headers = const {}, bool hls = false}) {
    if (_found.containsKey(url) && (!hls || _found[url]!.isHls)) return;
    var m = classifyRequest(url, page ?? _pageUrl, headers: headers);
    if (hls) {
      // The answer started with #EXTM3U: a playlist, whatever the URL says.
      m = FoundMedia(url: url, pageUrl: page ?? _pageUrl, isHls: true, headers: m?.headers ?? headers);
    }
    if (m == null || !mounted) return;
    if (m.guessed) {
      _verify(m);
      return;
    }
    _show(m);
  }

  Future<void> _show(FoundMedia m) async {
    if (!mounted) return;
    setState(() => _found[m.url] = m);
    m.title = await _web?.getTitle();
    if (mounted) setState(() {});
  }

  /// Download the first bytes and keep the entry only if it really is video
  /// or sound (or a playlist). Thumbnails and other pictures are dropped.
  Future<void> _verify(FoundMedia m) async {
    if (_checking.contains(m.url) || _checking.length > 8) return;
    _checking.add(m.url);
    try {
      final headers = await _headersOf(m);
      final bytes = await fetchBytes(manager.client, Uri.parse(m.url), headers, offset: 0, length: 512)
          .timeout(const Duration(seconds: 12));
      switch (sniffBytes(bytes)) {
        case ContentKind.hls:
          await _show(FoundMedia(url: m.url, pageUrl: m.pageUrl, isHls: true, headers: m.headers));
        case ContentKind.media:
          await _show(FoundMedia(url: m.url, pageUrl: m.pageUrl, isHls: false, headers: m.headers));
        case ContentKind.image:
        case ContentKind.other:
          break;
      }
    } catch (_) {
      // Could not check it: leave it out rather than show a wrong entry.
    } finally {
      _checking.remove(m.url);
    }
  }

  Future<Map<String, String>> _headersOf(FoundMedia m) async {
    _userAgent ??= await _web?.evaluateJavascript(source: 'navigator.userAgent') as String?;
    final cookies = await CookieManager.instance().getCookies(url: WebUri(m.url));
    return downloadHeaders(
      m,
      userAgent: _userAgent,
      cookies: cookies.map((c) => '${c.name}=${c.value}').join('; '),
    );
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
    final headers = await _headersOf(m);
    if (!mounted) return;
    final t = m.title?.trim();
    await showAddLink(
      context,
      url: m.url,
      headers: headers,
      suggestedName: m.isHls && t != null && t.isNotEmpty ? t : null,
    );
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
                    title: Text(m.displayName, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${m.isHls ? S.hlsVideo : S.videoFile} · ${m.host}', maxLines: 1, overflow: TextOverflow.ellipsis),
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
          initialUserScripts: UnmodifiableListView([
            UserScript(
              source: sniffScript,
              injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
              forMainFrameOnly: false,
            ),
          ]),
          initialSettings: InAppWebViewSettings(
            useOnLoadResource: true,
            useShouldInterceptRequest: true,
            useOnDownloadStart: true,
            javaScriptEnabled: true,
            mediaPlaybackRequiresUserGesture: true,
            supportMultipleWindows: false,
            allowsInlineMediaPlayback: true,
          ),
          onWebViewCreated: (c) {
            _web = c;
            c.addJavaScriptHandler(
              handlerName: 'grabMedia',
              callback: (args) {
                if (args.isEmpty || args.first is! Map) return null;
                final a = args.first as Map;
                final url = a['url'] as String?;
                if (url != null) _add(url, page: a['page'] as String?, hls: a['hls'] == true);
                return null;
              },
            );
          },
          // Sees every request of every frame, including players in iframes.
          shouldInterceptRequest: (c, req) async {
            final url = req.url.toString();
            final headers = req.headers ?? const <String, String>{};
            if (classifyRequest(url, _pageUrl, headers: headers) != null) {
              _add(url, headers: headers);
            }
            return null;
          },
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
