import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:grab/engine/download_manager.dart';
import 'package:grab/engine/file_downloader.dart';
import 'package:grab/engine/hls.dart';
import 'package:grab/engine/http_util.dart';
import 'package:grab/engine/models.dart';

/// A small local web server that behaves like the ones on the internet.
class TestServer {
  late HttpServer server;
  final Uint8List data = Uint8List.fromList(
    List.generate(5 * 1024 * 1024 + 123, (i) => (i * 31 + (i >> 9)) & 0xff),
  );
  String etag = '"v1"';
  int rangeRequests = 0;

  /// Bytes per write for /slow (with a pause after each).
  int slowChunk = 64 * 1024;

  // HLS: 12 encrypted pieces.
  final key = Uint8List.fromList(List.generate(16, (i) => i * 7 + 1));
  final pieces = List.generate(
    12,
    (i) => Uint8List.fromList(List.generate(40000 + i * 333, (j) => (i + j) & 0xff)),
  );

  String get base => 'http://127.0.0.1:${server.port}';

  Uint8List encrypt(Uint8List plain, Uint8List iv) {
    final c = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(
        true,
        PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
          null,
        ),
      );
    return c.process(plain);
  }

  Uint8List ivFor(int seq) {
    final iv = Uint8List(16);
    iv[15] = seq & 0xff;
    iv[14] = (seq >> 8) & 0xff;
    return iv;
  }

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> _sendRange(HttpRequest req, {bool ranges = true, bool slow = false}) async {
    final res = req.response;
    final range = req.headers.value('range');
    final ifRange = req.headers.value('if-range');
    var start = 0, end = data.length - 1;
    var partial = false;
    if (ranges && range != null && (ifRange == null || ifRange == etag)) {
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
      start = int.parse(m.group(1)!);
      if (m.group(2)!.isNotEmpty) end = min(int.parse(m.group(2)!), data.length - 1);
      partial = true;
      rangeRequests++;
    }
    res.headers.set('etag', etag);
    res.headers.contentType = ContentType('application', 'octet-stream');
    if (ranges) res.headers.set('accept-ranges', 'bytes');
    if (partial) {
      res.statusCode = 206;
      res.headers.set('content-range', 'bytes $start-$end/${data.length}');
    }
    res.contentLength = end - start + 1;
    try {
      if (slow) {
        for (var p = start; p <= end; p += slowChunk) {
          res.add(data.sublist(p, min(p + slowChunk, end + 1)));
          await res.flush();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      } else {
        res.add(data.sublist(start, end + 1));
      }
      await res.close();
    } catch (_) {}
  }

  Future<void> _handle(HttpRequest req) async {
    final p = req.uri.path;
    final res = req.response;
    if (p == '/file.bin') return _sendRange(req);
    if (p == '/slow.bin') return _sendRange(req, slow: true);
    if (p == '/norange.bin') return _sendRange(req, ranges: false);
    if (p == '/chunked') {
      // No Content-Length: the size is only known at the end.
      res.headers.chunkedTransferEncoding = true;
      for (var i = 0; i < data.length; i += 100000) {
        res.add(data.sublist(i, min(i + 100000, data.length)));
      }
      return res.close();
    }
    if (p == '/named') {
      res.headers.set('content-disposition', "attachment; filename*=UTF-8''r%C3%BCzgar%20notlar%C4%B1.pdf");
      res.add([1, 2, 3]);
      return res.close();
    }
    if (p == '/missing') {
      res.statusCode = 404;
      return res.close();
    }
    if (p == '/hls/master.m3u8') {
      res.headers.set('content-type', 'application/vnd.apple.mpegurl');
      res.write('#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow/media.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2"\nmedia.m3u8\n');
      return res.close();
    }
    if (p == '/hls/media.m3u8') {
      final b = StringBuffer('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:5\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n');
      for (var i = 0; i < pieces.length; i++) {
        b.write('#EXTINF:4.0,\nseg$i.ts\n');
      }
      b.write('#EXT-X-ENDLIST\n');
      res.write(b);
      return res.close();
    }
    if (p == '/hls/live.m3u8') {
      res.write('#EXTM3U\n#EXTINF:4,\nseg0.ts\n');
      return res.close();
    }
    if (p == '/hls/key.bin') {
      res.add(key);
      return res.close();
    }
    final m = RegExp(r'^/hls/seg(\d+)\.ts$').firstMatch(p);
    if (m != null) {
      final i = int.parse(m.group(1)!);
      res.add(encrypt(pieces[i], ivFor(5 + i)));
      return res.close();
    }
    res.statusCode = 404;
    await res.close();
  }
}

String sha(List<int> b) => sha256.convert(b).toString();

void main() {
  late TestServer srv;
  late Directory tmp;
  late HttpClient client;

  setUp(() async {
    srv = TestServer();
    await srv.start();
    tmp = await Directory.systemTemp.createTemp('qf_test');
    client = newHttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await srv.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  DownloadTask taskFor(String url, ProbeResult info) => DownloadTask(
    id: 't',
    url: url,
    fileName: info.fileName,
    dir: tmp.path,
    total: info.total,
    resumable: info.ranges,
    etag: info.etag,
  );

  test('probe reads size, ranges and file name', () async {
    final info = await probe(client, '${srv.base}/file.bin', {});
    expect(info.total, srv.data.length);
    expect(info.ranges, isTrue);
    expect(info.fileName, 'file.bin');
    expect(info.etag, '"v1"');

    final named = await probe(client, '${srv.base}/named', {});
    expect(named.fileName, 'rüzgar notları.pdf');
    expect(named.ranges, isFalse);

    expect(() => probe(client, '${srv.base}/missing', {}), throwsA(isA<HttpStatusError>()));
  });

  test('8 connections give the exact same file', () async {
    final info = await probe(client, '${srv.base}/file.bin', {});
    final t = taskFor('${srv.base}/file.bin', info);
    final d = FileDownloader(task: t, client: client, limiter: RateLimiter(), connections: 8, onBytes: (_) {});
    expect(await d.run(), isTrue);
    expect(t.segments.length, greaterThanOrEqualTo(8));
    expect(sha(File(t.partPath).readAsBytesSync()), sha(srv.data));
  });

  test('pause and continue from the saved ranges', () async {
    final info = await probe(client, '${srv.base}/slow.bin', {});
    final t = taskFor('${srv.base}/slow.bin', info);
    final d1 = FileDownloader(task: t, client: client, limiter: RateLimiter(), connections: 4, onBytes: (_) {});
    final run1 = d1.run();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    d1.cancel();
    expect(await run1, isFalse);
    final half = t.received;
    expect(half, greaterThan(0));
    expect(half, lessThan(srv.data.length));

    // Saved and loaded again, like after closing the app.
    final again = DownloadTask.fromJson(t.toJson());
    final d2 = FileDownloader(task: again, client: client, limiter: RateLimiter(), connections: 4, onBytes: (_) {});
    expect(await d2.run(), isTrue);
    expect(sha(File(again.partPath).readAsBytesSync()), sha(srv.data));
  });

  test('a finished connection takes over half of a slow range', () async {
    srv.slowChunk = 256 * 1024;
    final info = await probe(client, '${srv.base}/slow.bin', {});
    final t = taskFor('${srv.base}/slow.bin', info);
    // Start with a single range, then allow 4 connections: three must split.
    t.segments = [Segment(0, srv.data.length - 1)];
    final d = FileDownloader(task: t, client: client, limiter: RateLimiter(), connections: 4, onBytes: (_) {}, minSplitBytes: 256 * 1024);
    expect(await d.run(), isTrue);
    expect(t.segments.length, greaterThan(1));
    expect(sha(File(t.partPath).readAsBytesSync()), sha(srv.data));
  });

  test('server without ranges uses one connection', () async {
    final info = await probe(client, '${srv.base}/norange.bin', {});
    expect(info.ranges, isFalse);
    final t = taskFor('${srv.base}/norange.bin', info);
    final d = FileDownloader(task: t, client: client, limiter: RateLimiter(), connections: 8, onBytes: (_) {});
    expect(await d.run(), isTrue);
    expect(sha(File(t.partPath).readAsBytesSync()), sha(srv.data));
  });

  test('unknown size (chunked) still downloads', () async {
    final info = await probe(client, '${srv.base}/chunked', {});
    final t = taskFor('${srv.base}/chunked', info);
    final d = FileDownloader(task: t, client: client, limiter: RateLimiter(), connections: 8, onBytes: (_) {});
    expect(await d.run(), isTrue);
    expect(t.total, srv.data.length);
    expect(sha(File(t.partPath).readAsBytesSync()), sha(srv.data));
  });

  test('speed limit slows the download', () async {
    final info = await probe(client, '${srv.base}/file.bin', {});
    final t = taskFor('${srv.base}/file.bin', info);
    final watch = Stopwatch()..start();
    final d = FileDownloader(task: t, client: client, limiter: RateLimiter(4 * 1024 * 1024), connections: 4, onBytes: (_) {});
    expect(await d.run(), isTrue);
    // 5 MB at 4 MB/s, with a full first second of tokens: at least ~0.9 s.
    expect(watch.elapsedMilliseconds, greaterThan(800));
  });

  test('manager: changed file on the server starts again and finishes', () async {
    final mgr = DownloadManager(stateFile: File('${tmp.path}/state.json'), workRoot: Directory('${tmp.path}/work'));
    mgr.connections = 4;
    final info = await probe(client, '${srv.base}/slow.bin', {});
    final t = mgr.addFile(url: '${srv.base}/slow.bin', info: info, dir: tmp.path);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    mgr.pause(t.id);
    while (t.status == TaskStatus.running) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(t.status, TaskStatus.paused);
    srv.etag = '"v2"'; // the server now has "another" file
    mgr.resume(t.id);
    while (t.status != TaskStatus.completed && t.status != TaskStatus.failed) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(t.status, TaskStatus.completed, reason: t.error);
    expect(t.etag, '"v2"');
    expect(sha(File(t.path).readAsBytesSync()), sha(srv.data));
    expect(File(t.partPath).existsSync(), isFalse);

    // State survives a restart.
    await mgr.save();
    final mgr2 = DownloadManager(stateFile: File('${tmp.path}/state.json'), workRoot: Directory('${tmp.path}/work'));
    await mgr2.load();
    expect(mgr2.tasks.single.status, TaskStatus.completed);
    mgr.dispose();
    mgr2.dispose();
  });

  test('manager: 404 fails with a clear code', () async {
    final mgr = DownloadManager(stateFile: File('${tmp.path}/state.json'), workRoot: Directory('${tmp.path}/work'));
    final info = ProbeResult(total: 100, ranges: true, fileName: 'x.bin');
    final t = mgr.addFile(url: '${srv.base}/missing', info: info, dir: tmp.path);
    while (t.status != TaskStatus.failed) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(t.error, 'http:404');
    await mgr.save();
    mgr.dispose();
  });

  test('file names', () {
    expect(fileNameFrom('attachment; filename="a b.zip"', Uri.parse('http://x/y'), null), 'a b.zip');
    expect(fileNameFrom(null, Uri.parse('http://x/dir/video'), 'video/mp4'), 'video.mp4');
    expect(fileNameFrom(null, Uri.parse('http://x/'), null), 'download');
    expect(sanitizeFileName('a/b:c?.txt'), 'a_b_c_.txt');
    File('${tmp.path}/n.txt').writeAsStringSync('x');
    expect(uniqueFileName(tmp.path, 'n.txt'), 'n (1).txt');
  });

  group('HLS', () {
    test('master playlist lists qualities, best first', () async {
      final pl = await loadPlaylist(client, '${srv.base}/hls/master.m3u8', {});
      expect(pl.isMaster, isTrue);
      expect(pl.variants.map((v) => v.height), [720, 360]);
      expect(pl.variants.first.uri.toString(), '${srv.base}/hls/media.m3u8');
      expect(pl.variants.last.uri.toString(), '${srv.base}/hls/low/media.m3u8');
    });

    test('media playlist: key, sequence, byte ranges, init piece', () {
      final pl = parsePlaylist(
        '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:10\n#EXT-X-MAP:URI="init.mp4",BYTERANGE="700@0"\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="k",IV=0x000102030405060708090a0b0c0d0e0f\n'
        '#EXTINF:2.5,\n#EXT-X-BYTERANGE:1000@700\nall.mp4\n'
        '#EXTINF:2.5,\n#EXT-X-BYTERANGE:500\nall.mp4\n#EXT-X-ENDLIST\n',
        Uri.parse('https://cdn.test/v/index.m3u8'),
      );
      final m = pl.media!;
      expect(m.endList, isTrue);
      expect(m.duration, 5.0);
      expect(m.initUri.toString(), 'https://cdn.test/v/init.mp4');
      expect(m.initLength, 700);
      expect(m.segments[0].sequence, 10);
      expect(m.segments[0].byteOffset, 700);
      expect(m.segments[1].byteOffset, 1700);
      expect(m.segments[1].byteLength, 500);
      expect(m.segments[0].key!.iv!.last, 15);
    });

    test('downloads, decrypts and joins the pieces', () async {
      final t = DownloadTask(id: 'h', url: '${srv.base}/hls/media.m3u8', fileName: 'v.ts', dir: tmp.path, kind: TaskKind.hls);
      final d = HlsDownloader(task: t, client: client, limiter: RateLimiter(), connections: 4, workDir: Directory('${tmp.path}/w'), onBytes: (_) {});
      expect(await d.run(), isTrue);
      final expected = srv.pieces.expand((p) => p).toList();
      expect(sha(File(t.partPath).readAsBytesSync()), sha(expected));
      expect(t.hlsDone, 12);
      expect(Directory('${tmp.path}/w').existsSync(), isFalse);
    });

    test('live streams are refused', () async {
      final t = DownloadTask(id: 'l', url: '${srv.base}/hls/live.m3u8', fileName: 'v.ts', dir: tmp.path, kind: TaskKind.hls);
      final d = HlsDownloader(task: t, client: client, limiter: RateLimiter(), connections: 2, workDir: Directory('${tmp.path}/w2'), onBytes: (_) {});
      expect(d.run(), throwsA(isA<HlsError>()));
    });
  });
}
