import 'package:flutter_test/flutter_test.dart';
import 'dart:typed_data';

import 'package:grab/engine/hls.dart';
import 'package:grab/services/media_sniffer.dart';

void main() {
  const page = 'https://site.test/film';
  FoundMedia? c(String url, [Map<String, String> h = const {}]) => classifyRequest(url, page, headers: h);

  test('playlists, with or without query', () {
    expect(c('https://cdn.test/a/master.m3u8')!.isHls, isTrue);
    expect(c('https://cdn.test/a/index.m3u8?token=abc&e=1')!.isHls, isTrue);
    expect(c('https://cdn.test/hls/x.m3u8/index')!.isHls, isTrue);
  });

  test('whole files', () {
    expect(c('https://cdn.test/v/film.mp4')!.isHls, isFalse);
    expect(c('https://cdn.test/v/film.mp4?sig=1'), isNotNull);
    expect(c('https://cdn.test/v/film.mp4/chunk')!.guessed, isTrue);
    expect(c('https://cdn.test/get?id=4&mime=video%2Fmp4')!.guessed, isTrue);
  });

  test('a player asking for bytes=0- is media even without an extension', () {
    final m = c('https://stream.test/v/8f3a9c', {'Range': 'bytes=0-'});
    expect(m, isNotNull);
    expect(m!.guessed, isTrue);
    expect(c('https://site.test/logo.png', {'Range': 'bytes=0-'}), isNull);
  });

  test('pieces, scripts and ads are ignored', () {
    expect(c('https://cdn.test/seg-12.ts'), isNull);
    expect(c('https://cdn.test/chunk-3.m4s'), isNull);
    expect(c('https://site.test/app.js'), isNull);
    expect(c('https://rr1.googlevideo.com/videoplayback?mime=video%2Fmp4'), isNull);
    expect(c('https://video.fbcdn.test/v.mp4?bytestart=0&byteend=1000'), isNull);
  });

  test('the player frame becomes the Referer', () {
    final m = c('https://cdn.test/a.m3u8', {'Referer': 'https://player.test/embed/1', 'Origin': 'https://player.test'})!;
    final h = downloadHeaders(m, userAgent: 'UA', cookies: 'a=1');
    expect(h['Referer'], 'https://player.test/embed/1');
    expect(h['Origin'], 'https://player.test');
    expect(h['User-Agent'], 'UA');
    expect(h['Cookie'], 'a=1');
    final h2 = downloadHeaders(c('https://cdn.test/a.m3u8')!);
    expect(h2['Referer'], page);
  });

  test('thumbnails of a video are not the video', () {
    expect(c('https://cdn.test/thumb/film.mp4/thumb-1000.jpg'), isNull);
    expect(c('https://cdn.test/hls/film.mp4/poster.webp'), isNull);
    expect(c('https://cdn.test/img/cover.jpg?mime=video'), isNull);
    expect(c('https://cdn.test/img/cover.png', {'Range': 'bytes=0-'}), isNull);
  });

  test('first bytes tell what a file really is', () {
    expect(sniffBytes('#EXTM3U\n#EXT-X-VERSION:3'.codeUnits), ContentKind.hls);
    expect(sniffBytes([0xEF, 0xBB, 0xBF, ...'#EXTM3U'.codeUnits]), ContentKind.hls);
    expect(sniffBytes([0, 0, 0, 0x20, ...'ftypisom'.codeUnits]), ContentKind.media);
    expect(sniffBytes([0x1A, 0x45, 0xDF, 0xA3, 1]), ContentKind.media);
    expect(sniffBytes([0xFF, 0xD8, 0xFF, 0xE0]), ContentKind.image);
    expect(sniffBytes([0x89, 0x50, 0x4E, 0x47, 0x0D]), ContentKind.image);
    expect(sniffBytes([0, 0, 0, 0x1C, ...'ftypavif'.codeUnits]), ContentKind.image);
    expect(sniffBytes('<html>'.codeUnits), ContentKind.other);
  });

  test('a fake PNG header in front of a TS piece is removed', () {
    final ts = Uint8List(188 * 4);
    for (var i = 0; i < 4; i++) {
      ts[i * 188] = 0x47;
      ts[i * 188 + 1] = i;
    }
    final fake = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, ...ts]);
    expect(stripFakeHeader(fake), ts);
    expect(stripFakeHeader(ts), ts);
    final other = Uint8List.fromList([1, 2, 3, 4]);
    expect(stripFakeHeader(other), other);
  });
}
