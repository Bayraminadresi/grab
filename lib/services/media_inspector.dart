import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../engine/dash.dart';
import '../engine/hls.dart';
import '../engine/http_util.dart';
import '../engine/video_size.dart';

/// What a quick look at a found video tells: quality, size, subtitles.
class MediaInfo {
  /// "1080p" for the best quality of an HLS video.
  String? resolution;

  /// Exact picture size when it could be read (1920×1080).
  VideoSize? picture;

  /// Bytes, -1 when unknown.
  int size = -1;

  /// [size] is an estimate (bit rate × length).
  bool approx = false;
  double seconds = 0;

  /// The playlist turned out to be a subtitle track.
  bool isSubtitle = false;

  /// Subtitle tracks listed next to the video in a master playlist.
  List<HlsSubtitle> subtitles = const [];

  /// Playlists that are only a part of this video (its qualities and its
  /// separate sound); they are not listed on their own.
  Set<String> parts = const {};

  /// Number of qualities of a master playlist.
  int qualities = 0;

  /// Picture heights of those qualities, biggest first.
  List<int> heights = const [];
}

/// Look at [url] without downloading it: one or two small requests.
Future<MediaInfo> inspectMedia(
  HttpClient client,
  String url, {
  required bool hls,
  bool dash = false,
  Map<String, String> headers = const {},
}) async {
  final info = MediaInfo();
  if (dash) {
    final m = await loadDash(client, url, headers);
    info.seconds = m.duration;
    info.heights = ({for (final v in m.videos) if (min(v.width, v.height) > 0) min(v.width, v.height)}.toList()
      ..sort((a, b) => b - a));
    info.qualities = info.heights.length;
    if (m.videos.isNotEmpty) {
      final best = m.videos.first;
      final s = min(best.width, best.height);
      if (s > 0) info.resolution = '${s}p';
      info.size = estimateDashSize(best, m.bestAudio, m.duration);
    } else if (m.audios.isNotEmpty) {
      info.size = estimateDashSize(m.audios.first, null, m.duration);
    }
    info.approx = true;
    // The tracks' own files are part of this video, not videos of their own.
    info.parts = {
      for (final r in [...m.videos, ...m.audios]) ...[
        if (r.source.single != null) r.source.single.toString(),
        if (r.source.init != null) r.source.init.toString(),
      ],
    };
    info.subtitles = [
      for (final t in m.texts)
        HlsSubtitle(uri: t.singleFile!, name: t.label ?? t.lang ?? 'Subtitle', language: t.lang),
    ];
    return info;
  }
  if (!hls) {
    final p = await probe(client, url, headers);
    info.size = p.total;
    final path = Uri.parse(url).path.toLowerCase();
    // Sound files have no picture.
    if (!RegExp(r'\.(mp3|m4a|aac|ogg|oga|opus|flac|wav)$').hasMatch(path)) {
      info.picture = await fileVideoSize(client, Uri.parse(url), headers, p.total);
    }
    info.resolution = info.picture?.label;
    return info;
  }
  final pl = await loadPlaylist(client, url, headers);
  if (pl.isMaster) {
    info.subtitles = pl.subtitles;
    // The same picture size is often listed again for other sound or codecs.
    info.heights = ({for (final v in pl.variants) if (v.height > 0) v.height}.toList()..sort((a, b) => b - a));
    info.qualities = {for (final v in pl.variants) v.height}.length;
    info.parts = {
      for (final v in pl.variants) v.uri.toString(),
      for (final a in pl.audio) a.toString(),
    };
    if (pl.variants.isEmpty) return info;
    final best = pl.variants.first;
    if (best.height > 0) info.resolution = '${best.height}p';
    final media = (await loadPlaylist(client, best.uri.toString(), headers)).media;
    if (media != null) {
      info.seconds = media.duration;
      info.size = estimateHlsSize(best, media.duration);
      info.approx = true;
      if (info.resolution == null) {
        info.picture = await hlsVideoSize(client, media, headers);
        info.resolution = info.picture?.label;
      }
    }
    return info;
  }
  final media = pl.media!;
  info.seconds = media.duration;
  if (media.isSubtitle) {
    info.isSubtitle = true;
    return info;
  }
  info.size = await estimateMediaSize(client, media, headers);
  info.approx = true;
  info.picture = await hlsVideoSize(client, media, headers);
  info.resolution = info.picture?.label;
  return info;
}

/// A video file: the size is in the moov box (MP4) or the Tracks (WebM),
/// at the start or, for some MP4 files, at the end.
Future<VideoSize?> fileVideoSize(HttpClient client, Uri uri, Map<String, String> headers, int total) async {
  try {
    final head = await fetchBytes(client, uri, headers, offset: 0, length: 256 * 1024);
    final v = videoSizeOf(head);
    if (v != null || total <= head.length) return v;
    final n = total < 1024 * 1024 ? total : 1024 * 1024;
    return mp4VideoSize(await fetchBytes(client, uri, headers, offset: total - n, length: n));
  } catch (_) {
    return null;
  }
}

/// A stream: the init piece (fMP4) or the start of the first piece (TS).
Future<VideoSize?> hlsVideoSize(HttpClient client, HlsMedia media, Map<String, String> headers) async {
  try {
    if (media.initUri != null) {
      final init = await fetchBytes(client, media.initUri!, headers,
          offset: media.initOffset, length: media.initLength);
      return mp4VideoSize(init);
    }
    if (media.segments.isEmpty) return null;
    final s = media.segments.first;
    final key = s.key;
    Uint8List data;
    if (key != null && key.method == 'AES-128' && key.uri != null) {
      // Encrypted: the whole piece is needed to decrypt it.
      data = await fetchBytes(client, s.uri, headers, offset: s.byteOffset, length: s.byteLength);
      final k = await fetchBytes(client, key.uri!, headers);
      data = decryptAes128(data, k, key.iv ?? ivFromSequence(s.sequence));
    } else if (key != null && key.method != 'NONE') {
      return null;
    } else {
      final len = s.byteLength == null || s.byteLength! > 256 * 1024 ? 256 * 1024 : s.byteLength!;
      data = await fetchBytes(client, s.uri, headers, offset: s.byteOffset ?? 0, length: len);
    }
    return videoSizeOf(stripFakeHeader(data));
  } catch (_) {
    return null;
  }
}

/// A media playlist has no bit rate: measure the first piece and multiply.
Future<int> estimateMediaSize(HttpClient client, HlsMedia media, Map<String, String> headers) async {
  final segs = media.segments;
  if (segs.isEmpty) return -1;
  if (segs.every((s) => s.byteLength != null)) {
    return segs.fold<int>(0, (a, s) => a + s.byteLength!);
  }
  try {
    final p = await probe(client, segs.first.uri.toString(), headers);
    if (p.total <= 0) return -1;
    return p.total * segs.length;
  } catch (_) {
    return -1;
  }
}
