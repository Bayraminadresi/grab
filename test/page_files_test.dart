import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grab/screens/page_files_sheet.dart';
import 'package:grab/services/clip_watcher.dart';

void main() {
  test('page links are sorted into groups, pages are left out', () {
    final json = jsonEncode([
      {'u': 'https://s.example/docs/Ders%20Notu.pdf', 't': 'Ders notu', 'k': 'a'},
      {'u': 'https://s.example/app.apk', 't': '', 'k': 'a'},
      {'u': 'https://s.example/photo.JPG', 't': '', 'k': 'a'},
      {'u': 'https://img.example/abc123', 't': 'kapak', 'k': 'img'},
      {'u': 'https://s.example/about', 't': 'Hakkında', 'k': 'a'},
      {'u': 'https://s.example/v.mp4', 't': '', 'k': 'media'},
      {'u': 'https://s.example/dir.v2/page', 't': '', 'k': 'a'},
    ]);
    final files = parsePageFiles(json);
    expect({for (final f in files) f.name: f.group}, {
      'Ders Notu.pdf': FileGroup.document,
      'app.apk': FileGroup.archive,
      'photo.JPG': FileGroup.image,
      'abc123': FileGroup.image,
      'v.mp4': FileGroup.video,
    });
  });

  test('the first link of copied text', () {
    expect(linkIn('Şuna bak: https://x.example/a.mp4, çok iyi.'), 'https://x.example/a.mp4');
    expect(linkIn('(https://x.example/dosya.zip)'), 'https://x.example/dosya.zip');
    expect(linkIn('bağlantı yok'), isNull);
    expect(linkIn(null), isNull);
  });
}
