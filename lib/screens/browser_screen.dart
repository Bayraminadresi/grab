import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/hls.dart';
import '../main.dart';
import '../services/media_inspector.dart';
import '../services/media_sniffer.dart';
import '../strings.dart';
import '../widgets/app_logo.dart';
import 'add_link_sheet.dart';
import 'page_files_sheet.dart';

/// One browser tab: its web view, address and the media it found.
class BrowserTab extends ChangeNotifier {
  BrowserTab(this.id, [this.pendingUrl]);

  final int id;
  InAppWebViewController? web;
  final GlobalKey key = GlobalKey();

  /// Address shown in the bar; '' while nothing was opened.
  String url = '';
  String title = '';
  int progress = 100;
  bool canBack = false;
  bool canForward = false;

  /// A page was opened at least once, so the tab has a web view.
  bool started = false;

  /// Shows the start page on top of the web view (new tab, Home button).
  bool showStart = true;

  /// Address to load when the web view is created.
  String? pendingUrl;

  final Map<String, FoundMedia> found = {};
  final Set<String> checking = {};

  /// Qualities and sound tracks of a found master playlist: hidden, the
  /// master entry stands for them.
  final Set<String> parts = {};

  /// Videos, biggest first; full playlists before single qualities.
  List<FoundMedia> get videos {
    final list = found.values.where((m) => !m.isSubtitle && !parts.contains(m.url)).toList().reversed.toList();
    // Stable: same size keeps the newest first.
    final order = {for (var i = 0; i < list.length; i++) list[i]: i};
    list.sort((a, b) {
      final c = b.bytes.compareTo(a.bytes);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
    return list;
  }

  List<FoundMedia> get subtitles => found.values.where((m) => m.isSubtitle).toList();

  void changed() => notifyListeners();

  /// The page shows something else now: forget what was found before.
  /// Finds of the last few seconds stay, they belong to the new video.
  void reset({bool keepRecent = false}) {
    final since = DateTime.now().subtract(const Duration(seconds: 4));
    found.removeWhere((_, m) => !keepRecent || m.foundAt.isBefore(since));
    parts.clear();
    checking.clear();
    generation++;
    notifyListeners();
  }

  /// Changes on every reset; work started before it is thrown away.
  int generation = 0;
}

// Tabs live as long as the app: leaving the browser and coming back keeps
// them (the pages reload).
final List<String> _savedTabs = [];
int _savedActive = 0;

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key});

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  final List<BrowserTab> _tabs = [];
  int _active = 0;
  int _nextId = 0;
  final _address = TextEditingController();
  final _focus = FocusNode();
  String? _userAgent;
  int _inspecting = 0;
  final List<(BrowserTab, FoundMedia)> _inspectQueue = [];

  BrowserTab get _tab => _tabs[_active];

  // <video>/<audio> sources that are real URLs (not blob:), and <track>
  // subtitle files.
  static const _scanJs = '''
(function(){
  var out=[];
  document.querySelectorAll('video,audio,source,track').forEach(function(e){
    [e.currentSrc,e.src].forEach(function(s){ if(s && s.indexOf('http')===0) out.push(s); });
  });
  return JSON.stringify(out);
})();
''';

  @override
  void initState() {
    super.initState();
    if (_savedTabs.isEmpty) {
      _tabs.add(BrowserTab(_nextId++));
    } else {
      for (final u in _savedTabs) {
        final t = BrowserTab(_nextId++, u.isEmpty ? null : u);
        if (u.isNotEmpty) {
          t
            ..url = u
            ..started = true
            ..showStart = false;
        }
        _tabs.add(t);
      }
      _active = _savedActive.clamp(0, _tabs.length - 1);
    }
    _focus.addListener(() {
      if (_focus.hasFocus) {
        // Select once when the bar gets focus; later taps move the cursor.
        _address.selection = TextSelection(baseOffset: 0, extentOffset: _address.text.length);
      } else {
        _syncAddress();
      }
      if (mounted) setState(() {});
    });
    _address.addListener(() {
      if (_focus.hasFocus && mounted) setState(() {}); // show/hide the clear button
    });
    _syncAddress();
  }

  @override
  void dispose() {
    _savedTabs
      ..clear()
      ..addAll(_tabs.map((t) => t.showStart ? '' : t.url));
    _savedActive = _active;
    for (final t in _tabs) {
      t.dispose();
    }
    _address.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Put the active tab's address in the bar, unless the user is typing.
  void _syncAddress() {
    if (_focus.hasFocus) return;
    final t = _tab;
    final text = t.showStart ? '' : t.url;
    if (_address.text != text) _address.text = text;
  }

  String _toUrl(String text) {
    final t = text.trim();
    final looksUrl =
        !t.contains(' ') &&
        (t.startsWith('http://') ||
            t.startsWith('https://') ||
            RegExp(r'^[\w-]+(\.[\w-]+)+(:\d+)?(/.*)?$').hasMatch(t));
    if (looksUrl) return t.startsWith('http') ? t : 'https://$t';
    return 'https://duckduckgo.com/?q=${Uri.encodeQueryComponent(t)}';
  }

  void _go(String text, [BrowserTab? tab]) {
    if (text.trim().isEmpty) return;
    final t = tab ?? _tab;
    final url = _toUrl(text);
    _focus.unfocus();
    setState(() {
      t.showStart = false;
      t.url = url;
      if (t.web != null) {
        t.web!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
      } else {
        t.pendingUrl = url;
        t.started = true;
      }
    });
    _address.text = url;
  }

  // ---------- tabs ----------

  int _newTab() {
    setState(() {
      _tabs.add(BrowserTab(_nextId++));
      _active = _tabs.length - 1;
    });
    _syncAddress();
    return _active;
  }

  void _closeTab(BrowserTab t) {
    final i = _tabs.indexOf(t);
    if (i < 0) return;
    setState(() {
      _tabs.removeAt(i);
      if (_tabs.isEmpty) _tabs.add(BrowserTab(_nextId++));
      if (i < _active || _active >= _tabs.length) _active = (_active - 1).clamp(0, _tabs.length - 1);
    });
    t.dispose();
    _syncAddress();
  }

  Future<void> _openTabs() async {
    _focus.unfocus();
    final picked = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) => _TabSwitcher(tabs: _tabs, active: _active, onClose: _closeTab, onNew: _newTab),
      ),
    );
    if (picked != null && picked >= 0 && picked < _tabs.length) {
      setState(() => _active = picked);
    }
    _syncAddress();
  }

  // ---------- finding media ----------

  void _add(
    BrowserTab tab,
    String url, {
    String? page,
    Map<String, String> headers = const {},
    bool hls = false,
    bool dash = false,
  }) {
    final known = tab.found[url];
    if (known != null && (!(hls || dash) || known.isStream)) return;
    var m = classifyRequest(url, page ?? tab.url, headers: headers);
    if (hls || dash) {
      // The answer was a playlist / manifest, whatever the URL says.
      m = FoundMedia(
        url: url,
        pageUrl: page ?? tab.url,
        isHls: hls && !dash,
        isDash: dash,
        headers: m?.headers ?? headers,
      );
    }
    if (m == null || !mounted) return;
    if (m.guessed) {
      _verify(tab, m);
      return;
    }
    _show(tab, m);
  }

  void _show(BrowserTab tab, FoundMedia m) {
    if (!mounted) return;
    final known = tab.found[m.url];
    if (known != null && known.isStream == m.isStream) return;
    m.title = tab.title.isEmpty ? null : tab.title;
    tab.found[m.url] = m;
    tab.changed();
    if (tab == _tab) setState(() {});
    if (!m.inspected) _queueInspect(tab, m);
  }

  /// Download the first bytes and keep the entry only if it really is video,
  /// sound or a playlist. Thumbnails and other pictures are dropped.
  Future<void> _verify(BrowserTab tab, FoundMedia m) async {
    if (tab.checking.contains(m.url) || tab.checking.length > 8) return;
    tab.checking.add(m.url);
    final gen = tab.generation;
    try {
      final headers = await _headersOf(tab, m);
      final bytes = await fetchBytes(
        manager.client,
        Uri.parse(m.url),
        headers,
        offset: 0,
        length: 512,
      ).timeout(const Duration(seconds: 12));
      if (gen != tab.generation && m.foundAt.isBefore(DateTime.now().subtract(const Duration(seconds: 4)))) return;
      switch (sniffBytes(bytes)) {
        case ContentKind.hls:
          _show(tab, FoundMedia(url: m.url, pageUrl: m.pageUrl, isHls: true, headers: m.headers));
        case ContentKind.dash:
          _show(tab, FoundMedia(url: m.url, pageUrl: m.pageUrl, isHls: false, isDash: true, headers: m.headers));
        case ContentKind.media:
          _show(tab, FoundMedia(url: m.url, pageUrl: m.pageUrl, isHls: false, headers: m.headers));
        case ContentKind.image:
        case ContentKind.other:
          break;
      }
    } catch (_) {
      // Could not check it: leave it out rather than show a wrong entry.
    } finally {
      tab.checking.remove(m.url);
    }
  }

  void _queueInspect(BrowserTab tab, FoundMedia m) {
    m.inspected = true;
    _inspectQueue.add((tab, m));
    _pumpInspect();
  }

  void _pumpInspect() {
    while (_inspecting < 3 && _inspectQueue.isNotEmpty) {
      final (tab, m) = _inspectQueue.removeAt(0);
      _inspecting++;
      _inspect(tab, m).whenComplete(() {
        _inspecting--;
        _pumpInspect();
      });
    }
  }

  /// Size, quality and subtitle tracks, shown under each entry.
  Future<void> _inspect(BrowserTab tab, FoundMedia m) async {
    try {
      final headers = await _headersOf(tab, m);
      final info = await inspectMedia(
        manager.client,
        m.url,
        hls: m.isHls,
        dash: m.isDash,
        headers: headers,
      ).timeout(const Duration(seconds: 20));
      if (tab.found[m.url] != m) return; // the page moved on
      if (info.isSubtitle) m.isSubtitle = true;
      m.detail = _detail(m, info);
      m.bytes = info.size;
      tab.parts.addAll(info.parts);
      for (final s in info.subtitles) {
        final url = s.uri.toString();
        final known = tab.found[url];
        if (known != null) {
          known
            ..isSubtitle = true
            ..name = s.label
            ..detail = S.subtitleInVideo;
          continue;
        }
        tab.found[url] =
            FoundMedia(
                url: url,
                pageUrl: m.pageUrl,
                isHls: !m.isDash,
                headers: m.headers,
                isSubtitle: true,
                name: s.label,
              )
              ..title = m.title
              ..inspected = true
              ..detail = S.subtitleInVideo;
      }
    } catch (_) {
      m.detail ??= '';
    }
    tab.changed();
    if (mounted && tab == _tab) setState(() {});
  }

  String _detail(FoundMedia m, MediaInfo info) {
    final parts = <String>[];
    final many = info.heights.length > 1;
    if (!many && info.resolution != null) parts.add(info.resolution!);
    if (info.size > 0) {
      final size = '${info.approx ? '~' : ''}${formatBytes(info.size)}';
      parts.add(many ? '$size (${info.resolution})' : size);
    }
    if (info.seconds >= 1 && !m.isSubtitle) parts.add(formatDuration(info.seconds.round()));
    final line = parts.join(' · ');
    if (!many) return line;
    return '${S.qualitiesList(info.heights.map((h) => '${h}p').join(', '))}\n$line';
  }

  Future<void> _scan(BrowserTab tab) async {
    final r = await tab.web?.evaluateJavascript(source: _scanJs);
    if (r is String) {
      try {
        for (final s in (jsonDecode(r) as List).cast<String>()) {
          _add(tab, s);
        }
      } catch (_) {}
    }
  }

  Future<Map<String, String>> _headersOf(BrowserTab tab, FoundMedia m) async {
    _userAgent ??= await tab.web?.evaluateJavascript(source: 'navigator.userAgent') as String?;
    final cookies = await CookieManager.instance().getCookies(url: WebUri(m.url));
    return downloadHeaders(m, userAgent: _userAgent, cookies: cookies.map((c) => '${c.name}=${c.value}').join('; '));
  }

  Future<void> _download(BrowserTab tab, FoundMedia m) async {
    final headers = await _headersOf(tab, m);
    if (!mounted) return;
    final t = (m.title ?? tab.title).trim();
    String? name;
    if (m.isSubtitle && t.isNotEmpty && m.name != null) {
      name = '$t - ${m.name}';
    } else if (m.isStream && !m.isSubtitle && t.isNotEmpty) {
      name = t;
    }
    await showAddLink(context, url: m.url, headers: headers, suggestedName: name);
  }

  Future<void> _showFound() async {
    final tab = _tab;
    await _scan(tab);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _FoundSheet(
        tab: tab,
        onPick: (m) {
          Navigator.pop(ctx);
          _download(tab, m);
        },
      ),
    );
  }

  /// Every file the page links to: pick some and download them together.
  Future<void> _showPageFiles() async {
    final tab = _tab;
    final r = await tab.web?.evaluateJavascript(source: pageFilesJs);
    if (!mounted) return;
    var files = <PageFile>[];
    if (r is String) {
      try {
        files = parsePageFiles(r);
      } catch (_) {}
    }
    await showPageFiles(
      context,
      files: files,
      headersFor: (url) => _headersOf(tab, FoundMedia(url: url, pageUrl: tab.url, isHls: false)),
    );
  }

  // ---------- web view ----------

  Widget _webView(BrowserTab tab) {
    return InAppWebView(
      key: tab.key,
      initialUrlRequest: tab.pendingUrl == null ? null : URLRequest(url: WebUri(tab.pendingUrl!)),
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
        tab.web = c;
        tab.pendingUrl = null;
        c.addJavaScriptHandler(
          handlerName: 'grabMedia',
          callback: (args) {
            if (args.isEmpty || args.first is! Map) return null;
            final a = args.first as Map;
            final url = a['url'] as String?;
            if (url != null) {
              _add(tab, url, page: a['page'] as String?, hls: a['hls'] == true, dash: a['dash'] == true);
            }
            return null;
          },
        );
        c.addJavaScriptHandler(
          handlerName: 'grabReset',
          callback: (_) {
            tab.reset(keepRecent: true);
            if (mounted && tab == _tab) setState(() {});
            return null;
          },
        );
      },
      // Sees every request of every frame, including players in iframes.
      shouldInterceptRequest: (c, req) async {
        final url = req.url.toString();
        final headers = req.headers ?? const <String, String>{};
        if (classifyRequest(url, tab.url, headers: headers) != null) {
          _add(tab, url, headers: headers);
        }
        return null;
      },
      onLoadStart: (c, url) {
        // A new page: only what this page loads is listed.
        tab.reset();
        tab.url = url?.toString() ?? '';
        if (mounted && tab == _tab) {
          _syncAddress();
          setState(() {});
        }
      },
      onTitleChanged: (c, title) {
        tab.title = title ?? '';
        for (final m in tab.found.values) {
          m.title ??= tab.title;
        }
        if (mounted && tab == _tab) setState(() {});
      },
      onLoadStop: (c, url) async {
        await _history(tab, c);
        await _scan(tab);
      },
      onUpdateVisitedHistory: (c, url, _) async {
        final u = url?.toString() ?? tab.url;
        // Sites that change the video without loading a new page (only the
        // address changes): forget the old video. A new #part is the same page.
        if (_withoutFragment(u) != _withoutFragment(tab.url)) tab.reset(keepRecent: true);
        tab.url = u;
        if (mounted && tab == _tab) _syncAddress();
        await _history(tab, c);
      },
      onProgressChanged: (c, p) {
        tab.progress = p;
        if (mounted && tab == _tab) setState(() {});
      },
      onLoadResource: (c, r) {
        final u = r.url?.toString();
        if (u != null) _add(tab, u);
      },
      onDownloadStarting: (c, req) async {
        final url = req.url.toString();
        final m = FoundMedia(url: url, pageUrl: tab.url, isHls: false);
        final headers = await _headersOf(tab, m);
        if (req.userAgent != null) headers['User-Agent'] = req.userAgent!;
        if (mounted) {
          await showAddLink(context, url: url, headers: headers, suggestedName: req.suggestedFilename);
        }
        return DownloadStartResponse(handled: true);
      },
    );
  }

  static String _withoutFragment(String u) {
    final i = u.indexOf('#');
    return i < 0 ? u : u.substring(0, i);
  }

  Future<void> _history(BrowserTab tab, InAppWebViewController c) async {
    tab.canBack = await c.canGoBack();
    tab.canForward = await c.canGoForward();
    if (mounted && tab == _tab) setState(() {});
  }

  void _back() {
    final t = _tab;
    if (t.showStart && t.started) {
      // Home was pressed: Back returns to the page.
      setState(() => t.showStart = false);
      _syncAddress();
    } else if (t.canBack) {
      t.web?.goBack();
    }
  }

  void _home() {
    _focus.unfocus();
    setState(() => _tab.showStart = true);
    _syncAddress();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tab = _tab;
    final typing = _focus.hasFocus;
    final hasFinds = tab.found.isNotEmpty;
    return PopScope(
      canPop: !(tab.canBack && !tab.showStart),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) tab.web?.goBack();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 8,
          automaticallyImplyLeading: !typing,
          title: Container(
            height: 44,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(22),
            ),
            child: TextField(
              controller: _address,
              focusNode: _focus,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              autocorrect: false,
              enableSuggestions: false,
              style: theme.textTheme.bodyMedium,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                hintText: S.searchOrUrl,
                border: InputBorder.none,
                isCollapsed: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                suffixIcon: typing && _address.text.isNotEmpty
                    ? IconButton(tooltip: S.clear, icon: const Icon(Icons.close, size: 20), onPressed: _address.clear)
                    : null,
              ),
              onSubmitted: _go,
            ),
          ),
          actions: [
            if (typing)
              TextButton(onPressed: _focus.unfocus, child: Text(S.cancel))
            else
              IconButton(
                tooltip: S.tabs,
                onPressed: _openTabs,
                icon: Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.colorScheme.onSurface, width: 2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _tabs.length > 99 ? '∞' : '${_tabs.length}',
                    style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            const SizedBox(width: 4),
          ],
          bottom: !tab.showStart && tab.progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(value: tab.progress / 100, minHeight: 2),
                )
              : null,
        ),
        body: IndexedStack(
          index: _active,
          children: [
            for (final t in _tabs)
              Stack(
                key: ValueKey(t.id),
                children: [
                  if (t.started) Positioned.fill(child: _webView(t)),
                  if (t.showStart) Positioned.fill(child: _StartPage(onSearch: (q) => _go(q, t))),
                ],
              ),
          ],
        ),
        bottomNavigationBar: BottomAppBar(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: S.back,
                onPressed: (tab.canBack && !tab.showStart) || (tab.showStart && tab.started) ? _back : null,
                icon: const Icon(Icons.arrow_back),
              ),
              IconButton(
                tooltip: S.forward,
                onPressed: tab.canForward && !tab.showStart ? () => tab.web?.goForward() : null,
                icon: const Icon(Icons.arrow_forward),
              ),
              IconButton(
                tooltip: tab.progress < 100 ? S.stop : S.reload,
                onPressed: tab.showStart || tab.web == null
                    ? null
                    : () => tab.progress < 100 ? tab.web?.stopLoading() : tab.web?.reload(),
                icon: Icon(tab.progress < 100 && !tab.showStart ? Icons.close : Icons.refresh),
              ),
              IconButton(tooltip: S.home, onPressed: _home, icon: const Icon(Icons.home_outlined)),
              IconButton(
                tooltip: S.pageFiles,
                onPressed: tab.showStart || tab.web == null ? null : _showPageFiles,
                icon: const Icon(Icons.library_add_check_outlined),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _showFound,
                    style: hasFinds
                        ? null
                        : FilledButton.styleFrom(
                            backgroundColor: theme.colorScheme.surfaceContainerHighest,
                            foregroundColor: theme.colorScheme.onSurfaceVariant,
                          ),
                    icon: const Icon(Icons.video_library_outlined),
                    label: Text(S.videosFound(tab.videos.length), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// Plain start page of a new tab. Searching goes to DuckDuckGo.
class _StartPage extends StatefulWidget {
  const _StartPage({required this.onSearch});
  final void Function(String) onSearch;

  @override
  State<_StartPage> createState() => _StartPageState();
}

class _StartPageState extends State<_StartPage> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surface,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppLogo(size: 72),
              const SizedBox(height: 16),
              Text(S.appName, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 28),
              TextField(
                controller: _c,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.search,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: S.searchOrUrl,
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
                ),
                onSubmitted: (v) {
                  widget.onSearch(v);
                  _c.clear();
                },
              ),
              const SizedBox(height: 20),
              Text(
                S.startHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabSwitcher extends StatefulWidget {
  const _TabSwitcher({required this.tabs, required this.active, required this.onClose, required this.onNew});
  final List<BrowserTab> tabs;
  final int active;
  final void Function(BrowserTab) onClose;
  final int Function() onNew;

  @override
  State<_TabSwitcher> createState() => _TabSwitcherState();
}

class _TabSwitcherState extends State<_TabSwitcher> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tabs = widget.tabs;
    return Scaffold(
      appBar: AppBar(title: Text(S.tabsCount(tabs.length))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.pop(context, widget.onNew()),
        icon: const Icon(Icons.add),
        label: Text(S.newTab),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        itemCount: tabs.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final t = tabs[i];
          final blank = t.showStart || t.url.isEmpty;
          return Card(
            margin: EdgeInsets.zero,
            color: i == widget.active ? theme.colorScheme.secondaryContainer : null,
            child: ListTile(
              leading: Icon(blank ? Icons.home_outlined : Icons.public),
              title: Text(
                blank ? S.newTab : (t.title.isEmpty ? t.url : t.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: blank
                  ? null
                  : Text(Uri.tryParse(t.url)?.host ?? t.url, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: S.closeTab,
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => widget.onClose(t)),
              ),
              onTap: () => Navigator.pop(context, i),
            ),
          );
        },
      ),
    );
  }
}

/// Videos on top, subtitles below; size and quality under each.
class _FoundSheet extends StatelessWidget {
  const _FoundSheet({required this.tab, required this.onPick});
  final BrowserTab tab;
  final void Function(FoundMedia) onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 4),
      child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
    Widget tile(FoundMedia m) {
      final kind = m.isSubtitle ? S.subtitle : (m.isDash ? S.dashVideo : (m.isHls ? S.hlsVideo : S.videoFile));
      final d = m.detail;
      return ListTile(
        leading: Icon(
          m.isSubtitle ? Icons.subtitles_outlined : (m.isStream ? Icons.live_tv_outlined : Icons.movie_outlined),
        ),
        title: Text(m.displayName, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (d == null)
              Text(S.checkingSize, style: muted)
            else if (d.isNotEmpty)
              Text(d, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            Text('$kind · ${m.host}', maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
          ],
        ),
        trailing: const Icon(Icons.download),
        onTap: () => onPick(m),
      );
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: ListenableBuilder(
          listenable: tab,
          builder: (context, _) {
            final videos = tab.videos;
            final subs = tab.subtitles;
            return ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
                  child: Text(S.foundMedia, style: theme.textTheme.titleMedium),
                ),
                header(S.videos),
                if (videos.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                    child: Text(S.noMedia, style: muted),
                  ),
                for (final m in videos) tile(m),
                if (subs.isNotEmpty) ...[
                  const Divider(indent: 24, endIndent: 24),
                  header(S.subtitles),
                  for (final m in subs) tile(m),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                  child: Text(S.mediaHint, style: muted),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
