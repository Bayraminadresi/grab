import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grab/engine/video_size.dart';

Uint8List _f(String name) => File('test/fixtures/$name').readAsBytesSync();

void main() {
  test('MP4 picture size, moov at the start or the end', () {
    expect('${videoSizeOf(_f('a720.mp4'))}', '1280×720');
    final end = _f('end720.mp4');
    // Only the last part of the file, as Grab reads it when moov is at the end.
    expect('${mp4VideoSize(Uint8List.sublistView(end, end.length ~/ 2))}', '1280×720');
  });

  test('MPEG-TS picture size from the H.264 SPS', () {
    final v = videoSizeOf(_f('b1080.ts'))!;
    expect('$v', '1920×1080');
    expect(v.label, '1080p');
  });

  test('WebM picture size', () {
    expect('${videoSizeOf(_f('c480.webm'))}', '854×480');
  });

  test('fMP4 init piece of a portrait stream', () {
    final v = mp4VideoSize(_f('init.mp4'))!;
    expect('$v', '720×1280');
    expect(v.label, '720p');
  });

  test('pictures and noise give no size', () {
    expect(videoSizeOf(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5, 6])), isNull);
    expect(videoSizeOf(Uint8List(4000)), isNull);
  });
}
