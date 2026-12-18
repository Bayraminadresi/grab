import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/dash.dart';
import '../engine/hls.dart';
import '../engine/http_util.dart';
import '../engine/video_size.dart';
import '../main.dart';
import '../services/media_inspector.dart';
import '../strings.dart';

/// Opens the "add a download" sheet. [headers] carry the browser's
/// Referer, User-Agent and cookies, which many servers require.
Future<void> showAddLink(
  BuildContext context, {
  String? url,
  Map<String, String> headers = const {},
  String? suggestedName,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => AddLinkSheet(url: url, headers: headers, suggestedName: suggestedName),
  );
}

enum _Stage { input, checking, file, hls, dash, error }

class AddLinkSheet extends StatefulWidget {
  const AddLinkSheet({super.key, this.url, this.headers = const {}, this.suggestedName});

  final String? url;
  final Map<String, String> headers;
  final String? suggestedName;

  @override
  State<AddLinkSheet> createState() => _AddLinkSheetState();
}

class _AddLinkSheetState extends State<AddLinkSheet> {
  final _url = TextEditingController();
  final _name = TextEditingController();
  _Stage _stage = _Stage.input;
  String? _error;
  ProbeResult? _info;
  List<HlsVariant> _variants = const [];
  HlsVariant? _variant;
  HlsMedia? _media; // when the link is already a media playlist
  HlsPlaylist? _master; // to find the separate sound of a quality
  DashManifest? _dash;
  List<DashRep> _reps = const []; // DASH pictures (or sounds, if no picture)
  DashRep? _rep;
  double _seconds = 0; // length of a master playlist's video, for sizes
  int _mediaSize = -1; // estimated size of a media playlist
  VideoSize? _picture; // read from the video's own bytes
  bool _busy = false;
  int _check = 0;

  @override
  void initState() {
    super.initState();
    if (widget.url != null) {
      _url.text = widget.url!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _probe());
    } else {
      _pasteFromClipboard();
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final m = RegExp(r'https?://\S+').firstMatch(data?.text ?? '');
    if (m != null && mounted && _url.text.isEmpty) {
      _url.text = m.group(0)!;
      _probe();
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  bool _looksHls(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.endsWith('.m3u8') || path.endsWith('.m3u');
  }

  /// Many sites hide playlists behind .txt, .png or no extension. A
  /// playlist starts with "#EXTM3U", a DASH manifest has "<MPD" near the
  /// top: look at the first bytes. Returns 'hls', 'dash' or null.
  Future<String?> _sniffKind(String url, ProbeResult info) async {
    final m = info.mime ?? '';
    if (m.contains('dash+xml')) return 'dash';
    if (m.startsWith('video/') || m.startsWith('audio/') || m.contains('zip')) return null;
    if (info.total > 5 * 1024 * 1024) return null;
    try {
      final b = await fetchBytes(manager.client, Uri.parse(url), widget.headers, offset: 0, length: 2048);
      final t = String.fromCharCodes(b);
      if (t.startsWith('#EXTM3U') || t.startsWith('\uFEFF#EXTM3U')) return 'hls';
      if (looksLikeDash(t)) return 'dash';
    } catch (_) {}
    return null;
  }

  bool _looksDash(String url) => (Uri.tryParse(url)?.path.toLowerCase() ?? '').endsWith('.mpd');

  String _baseName(String name) => stripMediaExt(name);

  bool get _isSubtitle => _media?.isSubtitle ?? false;

  Future<void> _probe() async {
    final url = _url.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      setState(() {
        _stage = _Stage.error;
        _error = S.notALink;
      });
      return;
    }
    final id = ++_check;
    setState(() {
      _stage = _Stage.checking;
      _error = null;
    });
    try {
      ProbeResult? info;
      var hls = _looksHls(url);
      var dash = !hls && _looksDash(url);
      if (!hls && !dash) {
        info = await probe(manager.client, url, widget.headers);
        if (info.isHls) {
          hls = true;
        } else {
          final kind = await _sniffKind(url, info);
          hls = kind == 'hls';
          dash = kind == 'dash';
        }
      }
      if (id != _check || !mounted) return;
      if (dash) {
        final m = await loadDash(manager.client, url, widget.headers);
        if (id != _check || !mounted) return;
        _name.text = _baseName(sanitizeFileName(widget.suggestedName ??
            'video ${DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-')}'));
        final reps = m.videos.isNotEmpty ? m.videos : m.audios;
        setState(() {
          _stage = _Stage.dash;
          _dash = m;
          _reps = reps;
          _rep = reps.isEmpty ? null : reps.first;
        });
        if (m.live) {
          _fail(S.error('live'));
        } else if (reps.isEmpty) {
          _fail(S.error(m.drm ? 'drm' : 'empty'));
        }
        return;
      }
      if (hls) {
        final pl = await loadPlaylist(manager.client, url, widget.headers);
        if (id != _check || !mounted) return;
        final name = widget.suggestedName ??
            (info?.fileName ?? fileNameFrom(null, uri, null));
        _name.text = _baseName(sanitizeFileName(name == 'download' || name.endsWith('.m3u8')
            ? 'video ${DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-')}'
            : name));
        setState(() {
          _stage = _Stage.hls;
          _seconds = 0;
          _mediaSize = -1;
          _picture = null;
          _master = pl.isMaster ? pl : null;
          if (pl.isMaster) {
            _variants = pl.variants;
            _variant = pl.variants.isEmpty ? null : pl.variants.first;
            _media = null;
          } else {
            _variants = const [];
            _media = pl.media;
          }
        });
        _sizes(pl, id);
        if (pl.isMaster && pl.variants.isEmpty) _fail(S.error('empty'));
        if (!pl.isMaster && !pl.media!.endList) _fail(S.error('live'));
        if (!pl.isMaster && pl.media!.hasUnsupportedKey) _fail(S.error('drm'));
      } else {
        _name.text = widget.suggestedName != null
            ? sanitizeFileName(widget.suggestedName!)
            : info!.fileName;
        setState(() {
          _info = info;
          _stage = _Stage.file;
          _picture = null;
        });
        final name = info!.fileName.toLowerCase();
        if (RegExp(r'\.(mp4|m4v|mov|webm|mkv|ts|3gp)$').hasMatch(name)) {
          unawaited(fileVideoSize(manager.client, uri, widget.headers, info.total).then((v) {
            if (id == _check && mounted && v != null) setState(() => _picture = v);
          }));
        }
      }
    } catch (e) {
      if (id != _check || !mounted) return;
      _fail('${S.checkFailed}: ${S.error(_code(e))}');
    }
  }

  String _code(Object e) {
    if (e is HttpStatusError) return 'http:${e.code}';
    if (e is FormatException) return 'empty';
    return 'net';
  }

  void _fail(String msg) => setState(() {
    _stage = _Stage.error;
    _error = msg;
  });

  Future<void> _start() async {
    setState(() => _busy = true);
    try {
      if (_stage == _Stage.file) {
        manager.addFile(
          url: _url.text.trim(),
          info: _info!,
          dir: downloadsDir,
          fileName: _name.text.trim().isEmpty ? null : _name.text.trim(),
          headers: widget.headers,
        );
      } else if (_stage == _Stage.dash) {
        final r = _rep!;
        final audioOnly = r.kind == 'audio';
        manager.addDash(
          mpdUrl: _url.text.trim(),
          rep: r.id,
          audioRep: audioOnly ? null : _dash!.bestAudio?.id,
          audioOnly: audioOnly,
          dir: downloadsDir,
          fileName: _name.text.trim().isEmpty ? 'video' : _name.text.trim(),
          headers: widget.headers,
        );
      } else {
        var mediaUrl = _url.text.trim();
        var media = _media;
        String? audioUrl;
        if (_variant != null) {
          mediaUrl = _variant!.uri.toString();
          final pl = await loadPlaylist(manager.client, mediaUrl, widget.headers);
          media = pl.media;
          audioUrl = _master?.audioFor(_variant!)?.toString();
        }
        if (media == null) throw const FormatException();
        if (!media.endList) throw HlsError('live');
        if (media.hasUnsupportedKey) throw HlsError('drm');
        manager.addHls(
          mediaUrl: mediaUrl,
          dir: downloadsDir,
          fileName: _name.text.trim().isEmpty ? 'video' : _name.text.trim(),
          headers: widget.headers,
          fmp4: media.isFmp4,
          subtitle: media.isSubtitle,
          audioUrl: media.isSubtitle ? null : audioUrl,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _fail(e is HlsError ? S.error(e.code) : '${S.checkFailed}: ${S.error(_code(e))}');
    }
  }

  /// Length of the video (from the best quality) so every quality can show
  /// its size; for a media playlist, the size from its first piece.
  Future<void> _sizes(HlsPlaylist pl, int id) async {
    try {
      if (pl.isMaster) {
        if (pl.variants.isEmpty) return;
        final m = (await loadPlaylist(manager.client, pl.variants.first.uri.toString(), widget.headers)).media;
        if (m != null && id == _check && mounted) setState(() => _seconds = m.duration);
      } else {
        final size = await estimateMediaSize(manager.client, pl.media!, widget.headers);
        if (id == _check && mounted) setState(() => _mediaSize = size);
        if (pl.media!.isSubtitle) return;
        final v = await hlsVideoSize(manager.client, pl.media!, widget.headers);
        if (id == _check && mounted && v != null) setState(() => _picture = v);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(S.addLink, style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              autofocus: widget.url == null,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(
                hintText: S.linkHint,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.content_paste),
                  onPressed: () async {
                    final d = await Clipboard.getData(Clipboard.kTextPlain);
                    if (d?.text != null) {
                      _url.text = d!.text!.trim();
                      _probe();
                    }
                  },
                ),
              ),
              onSubmitted: (_) => _probe(),
            ),
            const SizedBox(height: 16),
            if (_stage == _Stage.checking)
              Row(children: [
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 12),
                Text(S.checking),
              ]),
            if (_stage == _Stage.error)
              Text(_error ?? S.checkFailed, style: TextStyle(color: theme.colorScheme.error)),
            if (_stage == _Stage.file || _stage == _Stage.hls || _stage == _Stage.dash) ...[
              TextField(
                controller: _name,
                decoration: InputDecoration(
                  labelText: S.fileName,
                  border: const OutlineInputBorder(),
                  suffixText: _stage == _Stage.dash
                      ? (_rep?.kind == 'audio' ? '.m4a' : '.mp4')
                      : _stage == _Stage.hls
                          ? (_isSubtitle ? '.vtt' : (manager.muxer != null ? '.mp4' : '.ts / .mp4'))
                          : null,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_stage == _Stage.file) ...[
              Text('${S.size}: ${_info!.total > 0 ? formatBytes(_info!.total) : S.unknown}', style: muted),
              if (_picture != null) Text(S.resolution(_picture!.label, '$_picture'), style: muted),
              const SizedBox(height: 4),
              Row(children: [
                Icon(_info!.ranges ? Icons.check_circle_outline : Icons.info_outline, size: 18,
                    color: _info!.ranges ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(child: Text(_info!.ranges ? S.resumableYes : S.resumableNo, style: muted)),
              ]),
            ],
            if (_stage == _Stage.hls) ...[
              Text(_isSubtitle ? S.subtitle : S.hlsVideo, style: muted),
              if (_media != null) ...[
                const SizedBox(height: 4),
                Text(S.duration(formatDuration(_media!.duration.round())), style: muted),
                if (_mediaSize > 0) Text('${S.size}: ~${formatBytes(_mediaSize)}', style: muted),
                if (_picture != null) Text(S.resolution(_picture!.label, '$_picture'), style: muted),
              ],
              if (_variants.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(S.quality, style: theme.textTheme.titleSmall),
                RadioGroup<HlsVariant>(
                  groupValue: _variant,
                  onChanged: (v) => setState(() => _variant = v),
                  child: Column(
                    children: [
                      for (final v in _variants)
                        RadioListTile<HlsVariant>(
                          value: v,
                          contentPadding: EdgeInsets.zero,
                          title: Text(v.label),
                          secondary: _seconds > 0 && v.bandwidth > 0
                              ? Text('~${formatBytes(estimateHlsSize(v, _seconds))}',
                                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600))
                              : null,
                          subtitle: v.audioGroup != null
                              ? Text(manager.muxer != null ? S.soundJoined : S.videoOnly)
                              : null,
                        ),
                    ],
                  ),
                ),
              ],
            ],
            if (_stage == _Stage.dash && _dash != null) ...[
              Text(S.dashVideo, style: muted),
              const SizedBox(height: 4),
              if (_dash!.duration > 0) Text(S.duration(formatDuration(_dash!.duration.round())), style: muted),
              if (_dash!.bestAudio != null && _dash!.videos.isNotEmpty)
                Text(S.soundTrack(_dash!.bestAudio!.qualityLabel), style: muted),
              const SizedBox(height: 12),
              Text(S.quality, style: theme.textTheme.titleSmall),
              RadioGroup<DashRep>(
                groupValue: _rep,
                onChanged: (v) => setState(() => _rep = v),
                child: Column(
                  children: [
                    for (final r in _reps)
                      RadioListTile<DashRep>(
                        value: r,
                        contentPadding: EdgeInsets.zero,
                        title: Text(r.qualityLabel),
                        subtitle: r.kind == 'video' && r.width > 0 ? Text('${r.width}×${r.height}') : null,
                        secondary: _dash!.duration > 0 && r.bandwidth > 0
                            ? Text(
                                '~${formatBytes(estimateDashSize(r, r.kind == 'video' ? _dash!.bestAudio : null, _dash!.duration))}',
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(S.cancel)),
                const SizedBox(width: 8),
                if (_stage == _Stage.input || _stage == _Stage.error)
                  FilledButton(onPressed: _probe, child: Text(S.check))
                else
                  FilledButton.icon(
                    onPressed: (_stage == _Stage.file || _stage == _Stage.hls || _stage == _Stage.dash) && !_busy
                        ? _start
                        : null,
                    icon: const Icon(Icons.download),
                    label: Text(S.download),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
