import 'package:flutter_test/flutter_test.dart';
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
    expect(c('https://cdn.test/v/film.mp4/chunk'), isNotNull);
    expect(c('https://cdn.test/get?id=4&mime=video%2Fmp4'), isNotNull);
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
}
