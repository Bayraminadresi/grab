import 'package:flutter_test/flutter_test.dart';
import 'package:grab/engine/hls.dart';
import 'package:grab/engine/http_util.dart';
import 'package:grab/services/media_sniffer.dart';

void main() {
  test('subtitle tracks of a master playlist are listed', () {
    const text = '''#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Türkçe",LANGUAGE="tr",URI="subs/tr.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",URI="subs/en.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,SUBTITLES="subs"
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,SUBTITLES="subs"
360/index.m3u8
''';
    final pl = parsePlaylist(text, Uri.parse('https://cdn.example/v/master.m3u8'));
    expect(pl.isMaster, true);
    expect(pl.subtitles.map((s) => s.name), ['Türkçe', 'English']);
    expect(pl.subtitles.first.uri.toString(), 'https://cdn.example/v/subs/tr.m3u8');
    expect(pl.subtitles.first.label, 'Türkçe (tr)');
    // 5 Mbit/s for 10 minutes ≈ 375 MB.
    expect(estimateHlsSize(pl.variants.first, 600), 375000000);
  });

  test('a playlist of .vtt pieces is a subtitle', () {
    const text = '''#EXTM3U
#EXT-X-TARGETDURATION:60
#EXTINF:60,
seg-0.vtt
#EXTINF:60,
seg-1.vtt
#EXT-X-ENDLIST
''';
    final pl = parsePlaylist(text, Uri.parse('https://cdn.example/subs/tr.m3u8'));
    expect(pl.media!.isSubtitle, true);
  });

  test('WebVTT pieces are joined into one file without repeats', () {
    const a = 'WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000\n\n00:00:01.000 --> 00:00:02.000\nMerhaba\n\n00:00:59.000 --> 00:01:01.000\nSınırda\n';
    const b = 'WEBVTT\r\n\r\n00:00:59.000 --> 00:01:01.000\r\nSınırda\r\n\r\n00:01:05.000 --> 00:01:06.000\r\nGüle güle\r\n';
    final out = mergeWebVtt([a, b]);
    expect(out.startsWith('WEBVTT\n\n'), true);
    expect('WEBVTT'.allMatches(out).length, 1);
    expect('Sınırda'.allMatches(out).length, 1);
    expect(out.contains('Merhaba'), true);
    expect(out.contains('Güle güle'), true);
    expect(out.contains('X-TIMESTAMP-MAP'), false);
  });

  test('subtitle files are found, their pieces are not', () {
    final srt = classifyRequest('https://cdn.example/film.tr.srt', 'https://site.example/');
    expect(srt?.isSubtitle, true);
    final vtt = classifyRequest('https://cdn.example/subs/en.vtt?token=1', 'https://site.example/');
    expect(vtt?.isSubtitle, true);
    expect(classifyRequest('https://cdn.example/subs/seg-12.vtt', 'https://site.example/'), isNull);
  });

  test('numbered pieces of a stream are not listed', () {
    for (final u in [
      'https://cdn.example/a/fileSequence12.aac',
      'https://cdn.example/a/seg-3.mp4',
      'https://cdn.example/a/chunk_7.m4a',
      'https://cdn.example/s/fileSequence4.webvtt',
    ]) {
      expect(classifyRequest(u, 'https://site.example/'), isNull, reason: u);
    }
    expect(classifyRequest('https://cdn.example/a/film.mp4', 'https://site.example/'), isNotNull);
  });

  test('a master playlist knows its own parts', () {
    const text = '''#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",URI="a/prog_index.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720,AUDIO="aud"
v720/prog_index.m3u8
''';
    final pl = parsePlaylist(text, Uri.parse('https://cdn.example/m/master.m3u8'));
    expect(pl.audio.single.toString(), 'https://cdn.example/m/a/prog_index.m3u8');
    expect(pl.variants.single.uri.toString(), 'https://cdn.example/m/v720/prog_index.m3u8');
  });

  test('a dot inside a title is not an extension', () {
    expect(stripMediaExt('hls.js demo'), 'hls.js demo');
    expect(stripMediaExt('film.mp4'), 'film');
    expect(stripMediaExt('index.m3u8'), 'index');
  });

  test('DASH manifests are found, their init pieces are not', () {
    final m = classifyRequest('https://cdn.example/v/manifest.mpd', 'https://site.example/');
    expect(m?.isDash, true);
    expect(m?.isStream, true);
    for (final u in ['https://cdn.example/v/init.mp4', 'https://cdn.example/v/video_init.mp4', 'https://cdn.example/v/init-stream0.m4s']) {
      expect(classifyRequest(u, 'https://site.example/'), isNull, reason: u);
    }
    expect(sniffBytes('<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011">'.codeUnits), ContentKind.dash);
  });
}
