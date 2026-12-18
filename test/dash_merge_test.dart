import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grab/engine/dash.dart';
import 'package:grab/engine/download_manager.dart';
import 'package:grab/engine/models.dart';

/// Serves fixed files, with byte ranges.
class _Files {
  final Map<String, Uint8List> files = {};
  late HttpServer server;
  String get base => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = files[req.uri.path];
      final res = req.response;
      if (body == null) {
        res.statusCode = 404;
        await res.close();
        return;
      }
      res.headers.set('accept-ranges', 'bytes');
      var start = 0, end = body.length - 1;
      final range = req.headers.value('range');
      if (range != null) {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
        start = int.parse(m.group(1)!);
        if (m.group(2)!.isNotEmpty) end = min(int.parse(m.group(2)!), body.length - 1);
        res.statusCode = 206;
        res.headers.set('content-range', 'bytes $start-$end/${body.length}');
      }
      res.contentLength = end - start + 1;
      if (req.method != 'HEAD') res.add(Uint8List.sublistView(body, start, end + 1));
      await res.close();
    });
  }

  void text(String path, String t) => files[path] = Uint8List.fromList(t.codeUnits);
  Uint8List bytes(String path, int n, int seed) =>
      files[path] = Uint8List.fromList(List.generate(n, (i) => (i * 7 + seed) & 0xff));
}

Uint8List _cat(List<Uint8List> parts) {
  final b = BytesBuilder();
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

Future<void> _wait(DownloadManager m, DownloadTask t) async {
  for (var i = 0; i < 400; i++) {
    if (t.status == TaskStatus.completed || t.status == TaskStatus.failed) break;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  await m.save();
}

void main() {
  late _Files srv;
  late Directory tmp;
  late DownloadManager manager;
  final calls = <(String, String?, String)>[];

  setUp(() async {
    srv = _Files();
    await srv.start();
    tmp = await Directory.systemTemp.createTemp('grab_dash');
    manager = DownloadManager(stateFile: File('${tmp.path}/state.json'), workRoot: Directory('${tmp.path}/work'));
    calls.clear();
  });

  tearDown(() async {
    manager.dispose();
    await srv.server.close(force: true);
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  // Fake muxer: writes picture bytes, then sound bytes, so the test can
  // check that both were joined in order.
  Future<String?> fakeMux(String v, String? a, String out) async {
    calls.add((v, a, out));
    await File(out).writeAsBytes(_cat([
      await File(v).readAsBytes(),
      if (a != null) await File(a).readAsBytes(),
    ]));
    return null;
  }

  test('DASH manifest: templates, timelines, one-file tracks, subtitles', () {
    const mpd = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT0H0M10.0S">
  <BaseURL>media/</BaseURL>
  <Period>
    <AdaptationSet mimeType="video/mp4" contentType="video">
      <SegmentTemplate timescale="1000" duration="4000" startNumber="1"
        initialization="\$RepresentationID\$/init.mp4" media="\$RepresentationID\$/seg-\$Number%03d\$.m4s"/>
      <Representation id="v720" bandwidth="2000000" width="1280" height="720" codecs="avc1.64001f"/>
      <Representation id="v1080" bandwidth="5000000" width="1920" height="1080" codecs="avc1.640028"/>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4" lang="tr">
      <Label>Türkçe</Label>
      <Representation id="a1" bandwidth="128000">
        <SegmentTemplate timescale="10" initialization="a/init.mp4" media="a/\$Time\$.m4s">
          <SegmentTimeline><S t="0" d="40" r="1"/><S d="20"/></SegmentTimeline>
        </SegmentTemplate>
      </Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4">
      <Representation id="a2" bandwidth="64000"><BaseURL>sound.m4a</BaseURL><SegmentBase indexRange="0-99"/></Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="text/vtt" lang="en">
      <Representation id="s1" bandwidth="100"><BaseURL>subs/en.vtt</BaseURL></Representation>
    </AdaptationSet>
  </Period>
</MPD>''';
    final m = parseDash(mpd, Uri.parse('https://cdn.example/film/manifest.mpd'));
    expect(m.duration, 10);
    expect(m.live, false);
    expect(m.videos.map((r) => r.id), ['v1080', 'v720']);
    expect(m.videos.first.qualityLabel, '1080p · 5000 kbps');
    expect(m.bestAudio!.id, 'a1');
    expect(m.texts.single.singleFile.toString(), 'https://cdn.example/film/media/subs/en.vtt');

    final v = m.videos.first.source;
    expect(v.init.toString(), 'https://cdn.example/film/media/v1080/init.mp4');
    // 10 s / 4 s → 3 pieces, numbered from 1 with three digits.
    expect(v.segments.map((s) => s.uri.pathSegments.last), ['seg-001.m4s', 'seg-002.m4s', 'seg-003.m4s']);

    final a = m.bestAudio!.source;
    expect(a.segments.map((s) => s.uri.pathSegments.last), ['0.m4s', '40.m4s', '80.m4s']);
    expect(m.audios.last.source.single.toString(), 'https://cdn.example/film/media/sound.m4a');
    expect(estimateDashSize(m.videos.first, m.bestAudio, 10), ((5000000 + 128000) * 10 / 8).round());
  });

  test('DASH: protected tracks are refused, live is noticed', () {
    const drm = '''<MPD type="dynamic"><Period><AdaptationSet mimeType="video/mp4">
      <ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/>
      <Representation id="v" bandwidth="1"/></AdaptationSet></Period></MPD>''';
    final m = parseDash(drm, Uri.parse('https://x.example/a.mpd'));
    expect(m.drm, true);
    expect(m.live, true);
    expect(m.videos, isEmpty);
    expect(parseIsoDuration('PT1H2M3.5S'), 3723.5);
    expect(looksLikeDash('<?xml version="1.0"?>\n<MPD xmlns="x">'), true);
  });

  test('HLS with separate sound: both tracks are downloaded and joined', () async {
    final v = [for (var i = 0; i < 3; i++) srv.bytes('/v/$i.ts', 30000 + i, i)];
    final a = [for (var i = 0; i < 3; i++) srv.bytes('/a/$i.aac', 5000 + i, 50 + i)];
    String pl(String dir, String ext) =>
        '#EXTM3U\n#EXT-X-TARGETDURATION:4\n${[for (var i = 0; i < 3; i++) '#EXTINF:4,\n$i.$ext'].join('\n')}\n#EXT-X-ENDLIST\n';
    srv.text('/v/index.m3u8', pl('v', 'ts'));
    srv.text('/a/index.m3u8', pl('a', 'aac'));
    manager.muxer = fakeMux;
    final t = manager.addHls(
      mediaUrl: '${srv.base}/v/index.m3u8',
      audioUrl: '${srv.base}/a/index.m3u8',
      dir: tmp.path,
      fileName: 'film',
    );
    expect(t.fileName, 'film.mp4');
    await _wait(manager, t);
    expect(t.status, TaskStatus.completed, reason: '${t.error}');
    expect(calls.single.$2, isNotNull);
    expect(await File(t.path).readAsBytes(), _cat([...v, ...a]));
    expect(t.hlsTotal, 6);
  });

  test('when joining fails the picture and the sound are both kept', () async {
    final v = [for (var i = 0; i < 2; i++) srv.bytes('/v/$i.ts', 20000, i)];
    final a = [for (var i = 0; i < 2; i++) srv.bytes('/a/$i.aac', 3000, 9 + i)];
    String pl(String ext) => '#EXTM3U\n#EXTINF:4,\n0.$ext\n#EXTINF:4,\n1.$ext\n#EXT-X-ENDLIST\n';
    srv.text('/v/index.m3u8', pl('ts'));
    srv.text('/a/index.m3u8', pl('aac'));
    manager.muxer = (v, a, out) async => 'codec:video/x-unknown';
    final t = manager.addHls(
      mediaUrl: '${srv.base}/v/index.m3u8',
      audioUrl: '${srv.base}/a/index.m3u8',
      dir: tmp.path,
      fileName: 'film',
    );
    await _wait(manager, t);
    expect(t.status, TaskStatus.completed, reason: '${t.error}');
    expect(t.fileName, 'film.ts');
    expect(t.note, 'audioapart');
    expect(await File(t.path).readAsBytes(), _cat(v));
    expect(await File('${tmp.path}/film - audio.aac').readAsBytes(), _cat(a));
  });

  test('DASH download: a one-file track in ranges plus template pieces', () async {
    final video = srv.bytes('/d/video.mp4', 9 * 1024 * 1024 + 17, 3);
    final init = srv.bytes('/d/a/init.mp4', 700, 1);
    final segs = [for (var i = 1; i <= 3; i++) srv.bytes('/d/a/$i.m4s', 4000 + i, i)];
    srv.text('/d/manifest.mpd', '''<MPD type="static" mediaPresentationDuration="PT12S"><Period>
  <AdaptationSet mimeType="video/mp4"><Representation id="v" bandwidth="1000000" width="640" height="360">
    <BaseURL>video.mp4</BaseURL><SegmentBase/></Representation></AdaptationSet>
  <AdaptationSet mimeType="audio/mp4"><SegmentTemplate duration="4" initialization="a/init.mp4" media="a/\$Number\$.m4s"/>
    <Representation id="a" bandwidth="64000"/></AdaptationSet>
</Period></MPD>''');
    manager.muxer = fakeMux;
    final t = manager.addDash(
      mpdUrl: '${srv.base}/d/manifest.mpd',
      rep: 'v',
      audioRep: 'a',
      dir: tmp.path,
      fileName: 'dash film',
    );
    await _wait(manager, t);
    expect(t.status, TaskStatus.completed, reason: '${t.error}');
    expect(t.fileName, 'dash film.mp4');
    // 9 MB in 4 MB ranges = 3 pieces, plus 3 sound pieces.
    expect(t.hlsTotal, 6);
    expect(await File(t.path).readAsBytes(), _cat([video, init, ...segs]));
  });

  test('without a muxer, TS stays TS and nothing is joined', () async {
    final v = [for (var i = 0; i < 2; i++) srv.bytes('/v/$i.ts', 10000, i)];
    srv.text('/v/index.m3u8', '#EXTM3U\n#EXTINF:4,\n0.ts\n#EXTINF:4,\n1.ts\n#EXT-X-ENDLIST\n');
    final t = manager.addHls(mediaUrl: '${srv.base}/v/index.m3u8', dir: tmp.path, fileName: 'x');
    await _wait(manager, t);
    expect(t.fileName, 'x.ts');
    expect(await File(t.path).readAsBytes(), _cat(v));
  });
}
