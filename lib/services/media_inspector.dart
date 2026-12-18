import 'dart:io';

import '../engine/hls.dart';
import '../engine/http_util.dart';

/// What a quick look at a found video tells: quality, size, subtitles.
class MediaInfo {
  /// "1080p" for the best quality of an HLS video.
  String? resolution;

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
}

/// Look at [url] without downloading it: one or two small requests.
Future<MediaInfo> inspectMedia(
  HttpClient client,
  String url, {
  required bool hls,
  Map<String, String> headers = const {},
}) async {
  final info = MediaInfo();
  if (!hls) {
    final p = await probe(client, url, headers);
    info.size = p.total;
    return info;
  }
  final pl = await loadPlaylist(client, url, headers);
  if (pl.isMaster) {
    info.subtitles = pl.subtitles;
    // The same picture size is often listed again for other sound or codecs.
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
  return info;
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
