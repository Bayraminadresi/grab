import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../engine/http_util.dart';
import '../main.dart';
import '../strings.dart';

/// A file a page links to or shows.
class PageFile {
  PageFile(this.url, this.text, this.group);
  final String url;
  final String text;
  final FileGroup group;

  String get name {
    final u = Uri.tryParse(url);
    final last = u == null || u.pathSegments.isEmpty ? url : u.pathSegments.last;
    try {
      return Uri.decodeComponent(last);
    } catch (_) {
      return last;
    }
  }
}

enum FileGroup { video, audio, image, document, archive }

const _groupExt = {
  FileGroup.video: ['mp4', 'm4v', 'mkv', 'webm', 'mov', 'avi', '3gp', 'flv', 'wmv'],
  FileGroup.audio: ['mp3', 'm4a', 'aac', 'flac', 'wav', 'ogg', 'oga', 'opus', 'wma'],
  FileGroup.image: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'avif', 'heic', 'tif', 'tiff'],
  FileGroup.document: [
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'odp', 'txt', 'csv', 'rtf', 'epub', 'mobi',
  ],
  FileGroup.archive: ['zip', 'rar', '7z', 'tar', 'gz', 'tgz', 'bz2', 'xz', 'apk', 'iso', 'exe', 'msi', 'dmg'],
};

/// Links (<a>), pictures (<img>) and media of the page, as JSON.
const pageFilesJs = r'''
(function(){
  var out = [], seen = {};
  function add(u, t, k){
    try { u = new URL(u, location.href).href; } catch(e) { return; }
    if (u.indexOf('http') !== 0 || seen[u]) return;
    seen[u] = 1;
    out.push({u: u, t: (t || '').replace(/\s+/g, ' ').trim().slice(0, 120), k: k});
  }
  document.querySelectorAll('a[href]').forEach(function(a){ add(a.href, a.textContent || a.title, 'a'); });
  document.querySelectorAll('img').forEach(function(i){
    if (i.naturalWidth && i.naturalWidth < 100 && i.naturalHeight < 100) return; // icons
    add(i.currentSrc || i.src, i.alt, 'img');
  });
  document.querySelectorAll('video,audio,source').forEach(function(e){ add(e.currentSrc || e.src, '', 'media'); });
  return JSON.stringify(out.slice(0, 3000));
})();
''';

/// Sort the page's links into groups; links to other pages are left out.
List<PageFile> parsePageFiles(String json) {
  final list = <PageFile>[];
  for (final e in (jsonDecode(json) as List)) {
    final m = e as Map;
    final url = m['u'] as String;
    final uri = Uri.tryParse(url);
    if (uri == null) continue;
    final path = uri.path.toLowerCase();
    final dot = path.lastIndexOf('.');
    final ext = dot < 0 || dot < path.lastIndexOf('/') ? '' : path.substring(dot + 1);
    FileGroup? group;
    for (final g in _groupExt.entries) {
      if (g.value.contains(ext)) group = g.key;
    }
    // Pictures often come from servers without an extension in the address.
    if (group == null && m['k'] == 'img' && ext.isEmpty) group = FileGroup.image;
    if (group == null) continue;
    list.add(PageFile(url, m['t'] as String? ?? '', group));
  }
  return list;
}

Future<void> showPageFiles(
  BuildContext context, {
  required List<PageFile> files,
  required Future<Map<String, String>> Function(String url) headersFor,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _PageFilesSheet(files: files, headersFor: headersFor),
  );
}

class _PageFilesSheet extends StatefulWidget {
  const _PageFilesSheet({required this.files, required this.headersFor});
  final List<PageFile> files;
  final Future<Map<String, String>> Function(String url) headersFor;

  @override
  State<_PageFilesSheet> createState() => _PageFilesSheetState();
}

class _PageFilesSheetState extends State<_PageFilesSheet> {
  final Set<String> _picked = {};
  bool _busy = false;
  int _done = 0;

  String _groupName(FileGroup g) => switch (g) {
    FileGroup.video => S.videos,
    FileGroup.audio => S.groupAudio,
    FileGroup.image => S.groupImages,
    FileGroup.document => S.groupDocuments,
    FileGroup.archive => S.groupArchives,
  };

  IconData _icon(FileGroup g) => switch (g) {
    FileGroup.video => Icons.movie_outlined,
    FileGroup.audio => Icons.music_note_outlined,
    FileGroup.image => Icons.image_outlined,
    FileGroup.document => Icons.description_outlined,
    FileGroup.archive => Icons.folder_zip_outlined,
  };

  /// Check every chosen file and add it; four at a time.
  Future<void> _downloadPicked() async {
    final urls = widget.files.where((f) => _picked.contains(f.url)).map((f) => f.url).toList();
    setState(() {
      _busy = true;
      _done = 0;
    });
    var added = 0, failed = 0, next = 0;
    Future<void> worker() async {
      while (next < urls.length) {
        final url = urls[next++];
        try {
          final headers = await widget.headersFor(url);
          final info = await probe(manager.client, url, headers).timeout(const Duration(seconds: 20));
          manager.addFile(url: url, info: info, dir: downloadsDir, headers: headers);
          added++;
        } catch (_) {
          failed++;
        }
        if (mounted) setState(() => _done++);
      }
    }

    await Future.wait(List.generate(4, (_) => worker()));
    if (!mounted) return;
    Navigator.of(context).pop();
    messengerKey.currentState?.showSnackBar(SnackBar(content: Text(S.filesAdded(added, failed))));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final groups = <FileGroup, List<PageFile>>{};
    for (final f in widget.files) {
      (groups[f.group] ??= []).add(f);
    }
    final order = FileGroup.values.where(groups.containsKey).toList();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Row(
                children: [
                  Expanded(child: Text(S.pageFiles, style: theme.textTheme.titleMedium)),
                  if (widget.files.isNotEmpty)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              if (_picked.length == widget.files.length) {
                                _picked.clear();
                              } else {
                                _picked.addAll(widget.files.map((f) => f.url));
                              }
                            }),
                      child: Text(_picked.length == widget.files.length ? S.selectNone : S.selectAll),
                    ),
                ],
              ),
            ),
            if (widget.files.isEmpty)
              Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 24), child: Text(S.noPageFiles, style: muted)),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final g in order) ...[
                    CheckboxListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                      tristate: true,
                      value: groups[g]!.every((f) => _picked.contains(f.url))
                          ? true
                          : groups[g]!.any((f) => _picked.contains(f.url))
                              ? null
                              : false,
                      onChanged: _busy
                          ? null
                          : (_) => setState(() {
                              final all = groups[g]!.every((f) => _picked.contains(f.url));
                              for (final f in groups[g]!) {
                                all ? _picked.remove(f.url) : _picked.add(f.url);
                              }
                            }),
                      secondary: Icon(_icon(g), color: theme.colorScheme.primary),
                      title: Text(
                        '${_groupName(g)} (${groups[g]!.length})',
                        style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
                      ),
                    ),
                    for (final f in groups[g]!)
                      CheckboxListTile(
                        contentPadding: const EdgeInsets.only(left: 40, right: 24),
                        dense: true,
                        value: _picked.contains(f.url),
                        onChanged: _busy
                            ? null
                            : (v) => setState(() => v == true ? _picked.add(f.url) : _picked.remove(f.url)),
                        title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          f.text.isNotEmpty && f.text != f.name ? f.text : (Uri.tryParse(f.url)?.host ?? ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: muted,
                        ),
                      ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: Row(
                children: [
                  if (_busy)
                    Expanded(child: Text(S.checkingFiles(_done, _picked.length), style: muted))
                  else
                    const Spacer(),
                  FilledButton.icon(
                    onPressed: _picked.isEmpty || _busy ? null : _downloadPicked,
                    icon: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download),
                    label: Text(S.downloadN(_picked.length)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
