import 'dart:typed_data';

/// Picture size of a video, read from its own bytes.
class VideoSize {
  const VideoSize(this.width, this.height);
  final int width;
  final int height;

  /// "1080p" for 1920×1080; the short side counts for portrait videos.
  String get label {
    final s = width < height ? width : height;
    return '${s}p';
  }

  @override
  String toString() => '$width×$height';

  static VideoSize? _ok(int w, int h) => w >= 16 && h >= 16 && w <= 16384 && h <= 16384 ? VideoSize(w, h) : null;
}

int _u16(Uint8List b, int o) => (b[o] << 8) | b[o + 1];
int _u32(Uint8List b, int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

bool _at(Uint8List b, int o, String s) {
  if (o < 0 || o + s.length > b.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (b[o + i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

const _sampleEntries = ['avc1', 'avc3', 'hvc1', 'hev1', 'vp09', 'av01', 'mp4v', 'dvh1', 'dvhe'];

/// MP4 / MOV / fMP4 init piece: the video sample entry (avc1, hvc1, …)
/// holds the picture size; tkhd is the fallback. Works on any part of the
/// file that contains the moov box.
VideoSize? mp4VideoSize(Uint8List b) {
  for (var i = 4; i + 36 <= b.length; i++) {
    // A sample entry: size(4) type(4) reserved(6) data-ref(2) 16 bytes, then width, height.
    for (final t in _sampleEntries) {
      if (b[i] == t.codeUnitAt(0) && _at(b, i, t)) {
        final size = _u32(b, i - 4);
        if (size < 86 || size > 1 << 20) continue;
        final v = VideoSize._ok(_u16(b, i + 4 + 24), _u16(b, i + 4 + 26));
        if (v != null) return v;
      }
    }
  }
  for (var i = 4; i + 92 <= b.length; i++) {
    if (b[i] != 0x74 || !_at(b, i, 'tkhd')) continue;
    final version = b[i + 4];
    final o = i + 4 + (version == 1 ? 88 : 76);
    if (o + 8 > b.length) continue;
    final v = VideoSize._ok(_u32(b, o) >> 16, _u32(b, o + 4) >> 16);
    if (v != null) return v;
  }
  return null;
}

/// MPEG-TS: join each stream's payloads and read the H.264 SPS.
VideoSize? tsVideoSize(Uint8List b) {
  var start = 0;
  while (start < 188 && start < b.length && b[start] != 0x47) {
    start++;
  }
  final streams = <int, BytesBuilder>{};
  for (var o = start; o + 188 <= b.length; o += 188) {
    if (b[o] != 0x47) break;
    final pid = ((b[o + 1] & 0x1f) << 8) | b[o + 2];
    final afc = (b[o + 3] >> 4) & 3;
    var p = o + 4;
    if (afc == 2 || afc == 0) continue; // no payload
    if (afc == 3) p += 1 + b[o + 4];
    if (p >= o + 188) continue;
    (streams[pid] ??= BytesBuilder(copy: false)).add(Uint8List.sublistView(b, p, o + 188));
  }
  for (final s in streams.values) {
    final v = h264VideoSize(s.takeBytes());
    if (v != null) return v;
  }
  return null;
}

/// Find an H.264 SPS (NAL type 7) after a start code and read its size.
VideoSize? h264VideoSize(Uint8List b) {
  for (var i = 0; i + 4 < b.length; i++) {
    if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 && (b[i + 3] & 0x1f) == 7) {
      final end = b.length < i + 4 + 256 ? b.length : i + 4 + 256;
      try {
        final v = _parseSps(_unescape(Uint8List.sublistView(b, i + 4, end)));
        if (v != null) return v;
      } catch (_) {}
    }
  }
  return null;
}

Uint8List _unescape(Uint8List b) {
  final out = BytesBuilder();
  var zeros = 0;
  for (final x in b) {
    if (zeros >= 2 && x == 3) {
      zeros = 0;
      continue;
    }
    out.addByte(x);
    zeros = x == 0 ? zeros + 1 : 0;
  }
  return out.takeBytes();
}

class _Bits {
  _Bits(this.b);
  final Uint8List b;
  int pos = 0;

  int bit() {
    if (pos >> 3 >= b.length) throw const FormatException('end');
    final v = (b[pos >> 3] >> (7 - (pos & 7))) & 1;
    pos++;
    return v;
  }

  int bits(int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 1) | bit();
    }
    return v;
  }

  int ue() {
    var zeros = 0;
    while (bit() == 0) {
      if (++zeros > 31) throw const FormatException('ue');
    }
    return (1 << zeros) - 1 + bits(zeros);
  }

  int se() {
    final k = ue();
    return k.isOdd ? (k + 1) >> 1 : -(k >> 1);
  }
}

VideoSize? _parseSps(Uint8List b) {
  final r = _Bits(b);
  final profile = r.bits(8);
  r.bits(16); // constraint flags, level
  r.ue(); // sps id
  var chroma = 1;
  if (const [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile)) {
    chroma = r.ue();
    if (chroma == 3) r.bit();
    r.ue();
    r.ue();
    r.bit();
    if (r.bit() == 1) {
      for (var i = 0; i < (chroma != 3 ? 8 : 12); i++) {
        if (r.bit() == 1) {
          final n = i < 6 ? 16 : 64;
          var last = 8, next = 8;
          for (var j = 0; j < n; j++) {
            if (next != 0) next = (last + r.se() + 256) % 256;
            last = next == 0 ? last : next;
          }
        }
      }
    }
  }
  r.ue(); // log2_max_frame_num
  final poc = r.ue();
  if (poc == 0) {
    r.ue();
  } else if (poc == 1) {
    r.bit();
    r.se();
    r.se();
    final n = r.ue();
    for (var i = 0; i < n; i++) {
      r.se();
    }
  }
  r.ue(); // max refs
  r.bit();
  final w = r.ue() + 1;
  final h = r.ue() + 1;
  final frameOnly = r.bit();
  if (frameOnly == 0) r.bit();
  r.bit();
  var cl = 0, cr = 0, ct = 0, cb = 0;
  if (r.bit() == 1) {
    cl = r.ue();
    cr = r.ue();
    ct = r.ue();
    cb = r.ue();
  }
  final cx = chroma == 0 ? 1 : (chroma == 3 ? 1 : 2);
  final cy = (chroma == 1 ? 2 : 1) * (2 - frameOnly);
  final width = w * 16 - (cl + cr) * cx;
  final height = (2 - frameOnly) * h * 16 - (ct + cb) * cy;
  return VideoSize._ok(width, height);
}

/// WebM / Matroska: PixelWidth (B0) and PixelHeight (BA) inside Video (E0).
VideoSize? webmVideoSize(Uint8List b) {
  int? vint(int o, List<int> len) {
    if (o >= b.length) return null;
    final first = b[o];
    var n = 1;
    while (n <= 8 && (first & (0x80 >> (n - 1))) == 0) {
      n++;
    }
    if (n > 8 || o + n > b.length) return null;
    var v = first & ((0x80 >> (n - 1)) - 1);
    for (var i = 1; i < n; i++) {
      v = (v << 8) | b[o + i];
    }
    len[0] = n;
    return v;
  }

  final len = [0];
  for (var i = 0; i + 2 < b.length; i++) {
    if (b[i] != 0xE0) continue;
    final size = vint(i + 1, len);
    if (size == null || size > 512) continue;
    var o = i + 1 + len[0];
    final end = o + size;
    if (end > b.length) continue;
    int? w, h;
    while (o + 2 <= end) {
      final id = b[o];
      final s = vint(o + 1, len);
      if (s == null || s > 8) break;
      final dataAt = o + 1 + len[0];
      var v = 0;
      for (var k = 0; k < s && dataAt + k < b.length; k++) {
        v = (v << 8) | b[dataAt + k];
      }
      if (id == 0xB0) w = v;
      if (id == 0xBA) h = v;
      o = dataAt + s;
    }
    if (w != null && h != null) {
      final r = VideoSize._ok(w, h);
      if (r != null) return r;
    }
  }
  return null;
}

/// Try every format on these bytes.
VideoSize? videoSizeOf(Uint8List b) {
  if (b.length > 8 && _at(b, 4, 'ftyp') || _at(b, 4, 'moov') || _at(b, 4, 'styp') || _at(b, 4, 'moof')) {
    return mp4VideoSize(b);
  }
  if (b.length > 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3) return webmVideoSize(b);
  return tsVideoSize(b) ?? mp4VideoSize(b);
}
