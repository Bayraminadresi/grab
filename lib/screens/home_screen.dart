import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/models.dart';
import '../main.dart';
import '../services/native_bridge.dart';
import '../strings.dart';
import '../widgets/app_logo.dart';
import 'add_link_sheet.dart';
import 'browser_screen.dart';
import 'settings_screen.dart';

bool _bridgeReady = false;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  StreamSubscription<String>? _links;
  String? _clipLink;
  String? _dismissedClip;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _links = bridge.links.listen(_openLink);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!_bridgeReady) {
        _bridgeReady = true;
        final first = await bridge.ready();
        if (first != null) _openLink(first);
      }
      _checkClipboard();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _links?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkClipboard();
  }

  /// Android lets an app read the clipboard only while it is on screen,
  /// so we look each time the app comes back.
  Future<void> _checkClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final m = RegExp(r'https?://\S+').firstMatch(data?.text ?? '');
    final link = m?.group(0);
    final known = link != null && manager.tasks.any((t) => t.url == link);
    if (!mounted) return;
    setState(() => _clipLink = link == null || known || link == _dismissedClip ? null : link);
  }

  void _openLink(String url) {
    final ctx = navigatorKey.currentContext ?? context;
    showAddLink(ctx, url: url);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(S.appName),
        actions: [
          IconButton(
            tooltip: S.browser,
            icon: const Icon(Icons.public),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BrowserScreen()),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'pause':
                  manager.pauseAll();
                case 'resume':
                  manager.resumeAll();
                case 'clear':
                  manager.clearCompleted();
                case 'settings':
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
                  );
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'pause', child: Text(S.pauseAll)),
              PopupMenuItem(value: 'resume', child: Text(S.resumeAll)),
              PopupMenuItem(value: 'clear', child: Text(S.clearDone)),
              PopupMenuItem(value: 'settings', child: Text(S.settings)),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showAddLink(context),
        icon: const Icon(Icons.add_link),
        label: Text(S.addLink),
      ),
      body: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final tasks = manager.tasks;
          return CustomScrollView(
            slivers: [
              if (_clipLink != null)
                SliverToBoxAdapter(child: _ClipboardBanner(
                  link: _clipLink!,
                  onDownload: () {
                    final l = _clipLink!;
                    setState(() {
                      _dismissedClip = l;
                      _clipLink = null;
                    });
                    showAddLink(context, url: l);
                  },
                  onDismiss: () => setState(() {
                    _dismissedClip = _clipLink;
                    _clipLink = null;
                  }),
                )),
              if (tasks.isEmpty)
                const SliverFillRemaining(hasScrollBody: false, child: _Empty())
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                  sliver: SliverList.separated(
                    itemCount: tasks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => TaskTile(task: tasks[i]),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ClipboardBanner extends StatelessWidget {
  const _ClipboardBanner({required this.link, required this.onDownload, required this.onDismiss});
  final String link;
  final VoidCallback onDownload;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(S.clipboardFound, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(link, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onDismiss, child: Text(S.close)),
                FilledButton.tonal(onPressed: onDownload, child: Text(S.download)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const AppLogo(size: 88),
          const SizedBox(height: 24),
          Text(S.emptyTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            S.emptyText,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Text(S.savedIn, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}

IconData _iconFor(DownloadTask t) {
  final m = mimeFor(t) ?? '';
  if (t.kind == TaskKind.hls || m.startsWith('video/')) return Icons.movie_outlined;
  if (m.startsWith('audio/')) return Icons.music_note_outlined;
  if (m.startsWith('image/')) return Icons.image_outlined;
  if (m == 'application/pdf') return Icons.picture_as_pdf_outlined;
  if (m.contains('zip') || m.contains('rar') || m.contains('7z')) return Icons.folder_zip_outlined;
  if (m.contains('android')) return Icons.android;
  return Icons.insert_drive_file_outlined;
}

class TaskTile extends StatelessWidget {
  const TaskTile({super.key, required this.task});
  final DownloadTask task;

  String _status() {
    final t = task;
    final parts = <String>[];
    switch (t.status) {
      case TaskStatus.running:
        if (t.kind == TaskKind.hls) {
          parts.add(S.pieces(t.hlsDone, t.hlsTotal));
          parts.add(formatBytes(t.received));
        } else {
          parts.add(t.total > 0
              ? '${formatBytes(t.received)} / ${formatBytes(t.total)}'
              : formatBytes(t.received));
        }
        parts.add(formatSpeed(t.speed));
        final eta = t.etaSeconds;
        if (eta != null) parts.add(S.left(formatDuration(eta)));
        if (t.activeConnections > 1) parts.add(S.connections(t.activeConnections));
      case TaskStatus.queued:
        parts.add(S.queued);
        if (t.received > 0) parts.add(formatBytes(t.received));
      case TaskStatus.paused:
        parts.add(S.paused);
        if (t.kind == TaskKind.hls && t.hlsTotal > 0) {
          parts.add(S.pieces(t.hlsDone, t.hlsTotal));
        } else if (t.total > 0) {
          parts.add('${formatBytes(t.received)} / ${formatBytes(t.total)}');
        }
        if (t.kind == TaskKind.file && !t.resumable && t.received == 0) parts.add(S.notResumable);
      case TaskStatus.failed:
        parts.add(S.error(t.error));
      case TaskStatus.completed:
        parts.add(formatBytes(t.total > 0 ? t.total : t.received));
        final at = t.completedAt;
        if (at != null) {
          final d = DateTime.fromMillisecondsSinceEpoch(at);
          String two(int n) => n.toString().padLeft(2, '0');
          parts.add('${two(d.day)}.${two(d.month)} ${two(d.hour)}:${two(d.minute)}');
        }
    }
    return parts.join(' · ');
  }

  Future<void> _open(BuildContext context) async {
    if (!File(task.path).existsSync()) {
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(S.fileGone)));
      return;
    }
    final ok = await bridge.open(task.path, mimeFor(task));
    if (!ok) messengerKey.currentState?.showSnackBar(SnackBar(content: Text(S.noAppToOpen)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = task;
    final failed = t.status == TaskStatus.failed;
    Widget action;
    switch (t.status) {
      case TaskStatus.running:
      case TaskStatus.queued:
        action = IconButton(tooltip: S.pause, icon: const Icon(Icons.pause), onPressed: () => manager.pause(t.id));
      case TaskStatus.paused:
        action = IconButton(tooltip: S.resume, icon: const Icon(Icons.play_arrow), onPressed: () => manager.resume(t.id));
      case TaskStatus.failed:
        action = IconButton(tooltip: S.retry, icon: const Icon(Icons.refresh), onPressed: () => manager.resume(t.id));
      case TaskStatus.completed:
        action = IconButton(tooltip: S.open, icon: const Icon(Icons.open_in_new), onPressed: () => _open(context));
    }
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: t.status == TaskStatus.completed ? () => _open(context) : () => _menu(context),
        onLongPress: () => _menu(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            children: [
              Icon(_iconFor(t), color: failed ? theme.colorScheme.error : theme.colorScheme.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.fileName, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                    if (t.note != null)
                      Text(t.note!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary)),
                    if (t.status != TaskStatus.completed) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: t.status == TaskStatus.running ? t.progress : (t.progress ?? 0),
                        borderRadius: BorderRadius.circular(4),
                        color: failed ? theme.colorScheme.error : null,
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      _status(),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: failed ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              action,
            ],
          ),
        ),
      ),
    );
  }

  void _menu(BuildContext context) {
    final t = task;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(t.fileName, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(ctx).textTheme.titleMedium),
            ),
            if (t.status == TaskStatus.completed) ...[
              ListTile(leading: const Icon(Icons.open_in_new), title: Text(S.open), onTap: () {
                Navigator.pop(ctx);
                _open(context);
              }),
              ListTile(leading: const Icon(Icons.share), title: Text(S.share), onTap: () {
                Navigator.pop(ctx);
                bridge.share(t.path, mimeFor(t));
              }),
            ],
            if (t.status == TaskStatus.running || t.status == TaskStatus.queued)
              ListTile(leading: const Icon(Icons.pause), title: Text(S.pause), onTap: () {
                Navigator.pop(ctx);
                manager.pause(t.id);
              }),
            if (t.status == TaskStatus.paused || t.status == TaskStatus.failed)
              ListTile(leading: const Icon(Icons.play_arrow), title: Text(t.status == TaskStatus.failed ? S.retry : S.resume), onTap: () {
                Navigator.pop(ctx);
                manager.resume(t.id);
              }),
            ListTile(leading: const Icon(Icons.link), title: Text(S.copyLink), onTap: () {
              Navigator.pop(ctx);
              Clipboard.setData(ClipboardData(text: t.url));
              messengerKey.currentState?.showSnackBar(SnackBar(content: Text(S.linkCopied)));
            }),
            ListTile(leading: const Icon(Icons.delete_outline), title: Text(S.remove), onTap: () {
              Navigator.pop(ctx);
              _confirmRemove(context);
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmRemove(BuildContext context) async {
    var deleteFile = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(S.removeTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(task.fileName),
              if (task.status == TaskStatus.completed)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: deleteFile,
                  title: Text(S.alsoDeleteFile),
                  onChanged: (v) => set(() => deleteFile = v ?? false),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(S.cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(S.remove)),
          ],
        ),
      ),
    );
    if (ok == true) await manager.remove(task.id, deleteFile: deleteFile);
  }
}
