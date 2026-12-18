// Data kept for every download. Everything here is saved to disk as JSON,
// so a download can continue after the app or the phone restarts.

enum TaskStatus { queued, running, paused, completed, failed }

/// file: one URL. hls: an HLS media playlist. dash: tracks of a DASH manifest.
enum TaskKind { file, hls, dash }

/// One byte range of a file, downloaded by one connection.
///
/// [start] and [end] are inclusive. [end] is -1 when the server did not say
/// how big the file is; then the range simply runs until the server stops.
class Segment {
  Segment(this.start, this.end, [this.done = 0]);

  final int start;
  int end;

  /// Bytes already written, counted from [start].
  int done;

  /// Next byte to ask for.
  int get pos => start + done;

  /// Bytes still missing, or -1 when the length is unknown.
  int get remaining => end < 0 ? -1 : end - pos + 1;

  bool get finished => end >= 0 && pos > end;

  Map<String, dynamic> toJson() => {'s': start, 'e': end, 'd': done};

  static Segment fromJson(Map<String, dynamic> j) =>
      Segment(j['s'] as int, j['e'] as int, j['d'] as int);
}

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.url,
    required this.fileName,
    required this.dir,
    this.kind = TaskKind.file,
    this.headers = const {},
    this.status = TaskStatus.queued,
    this.total = -1,
    this.received = 0,
    this.resumable = false,
    this.etag,
    this.lastModified,
    this.mime,
    List<Segment>? segments,
    this.hlsDone = 0,
    this.hlsTotal = 0,
    this.error,
    this.note,
    this.audioUrl,
    this.rep,
    this.audioRep,
    int? createdAt,
    this.completedAt,
  }) : segments = segments ?? [],
       createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String url;
  Map<String, String> headers;
  String fileName;

  /// Folder the finished file goes into.
  String dir;
  TaskKind kind;
  TaskStatus status;

  /// File size in bytes, -1 when unknown.
  int total;
  int received;

  /// The server answers byte-range requests, so the file can be split into
  /// parts and a stopped download can continue.
  bool resumable;
  String? etag;
  String? lastModified;
  String? mime;
  List<Segment> segments;

  // HLS video: how many pieces of the playlist are done.
  int hlsDone;
  int hlsTotal;

  String? error;

  /// Extra information shown under the name (for example "video only").
  String? note;

  /// Separate sound: the HLS sound playlist ([TaskKind.hls]); joined with
  /// the picture into one MP4 when the download ends.
  String? audioUrl;

  /// DASH: ids of the chosen picture and sound tracks in the manifest [url].
  String? rep;
  String? audioRep;

  /// Not saved: picture and sound are being joined.
  bool merging = false;
  final int createdAt;
  int? completedAt;

  // Not saved: filled in while the download runs.
  double speed = 0;
  int activeConnections = 0;

  String get path => '$dir/$fileName';

  /// The file while it is still downloading (hidden, so galleries skip it).
  String get partPath => '$dir/.$fileName.part';

  /// 0..1, or null when the size is unknown.
  double? get progress {
    if (status == TaskStatus.completed) return 1;
    if (kind != TaskKind.file) {
      return hlsTotal > 0 ? hlsDone / hlsTotal : null;
    }
    if (total > 0) return (received / total).clamp(0, 1).toDouble();
    return null;
  }

  /// Seconds left at the current speed, or null.
  int? get etaSeconds {
    if (speed < 1 || status != TaskStatus.running) return null;
    if (kind != TaskKind.file) {
      if (hlsDone == 0 || hlsTotal == 0) return null;
      final estTotal = received / hlsDone * hlsTotal;
      return ((estTotal - received) / speed).round();
    }
    if (total <= 0) return null;
    return ((total - received) / speed).round();
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'fileName': fileName,
    'dir': dir,
    'kind': kind.name,
    'headers': headers,
    'status': status.name,
    'total': total,
    'received': received,
    'resumable': resumable,
    'etag': etag,
    'lastModified': lastModified,
    'mime': mime,
    'segments': segments.map((s) => s.toJson()).toList(),
    'hlsDone': hlsDone,
    'hlsTotal': hlsTotal,
    'error': error,
    'note': note,
    'audioUrl': audioUrl,
    'rep': rep,
    'audioRep': audioRep,
    'createdAt': createdAt,
    'completedAt': completedAt,
  };

  static DownloadTask fromJson(Map<String, dynamic> j) => DownloadTask(
    id: j['id'] as String,
    url: j['url'] as String,
    fileName: j['fileName'] as String,
    dir: j['dir'] as String,
    kind: TaskKind.values.byName(j['kind'] as String? ?? 'file'),
    headers: Map<String, String>.from(j['headers'] as Map? ?? const {}),
    status: TaskStatus.values.byName(j['status'] as String),
    total: j['total'] as int? ?? -1,
    received: j['received'] as int? ?? 0,
    resumable: j['resumable'] as bool? ?? false,
    etag: j['etag'] as String?,
    lastModified: j['lastModified'] as String?,
    mime: j['mime'] as String?,
    segments: (j['segments'] as List? ?? const [])
        .map((e) => Segment.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
    hlsDone: j['hlsDone'] as int? ?? 0,
    hlsTotal: j['hlsTotal'] as int? ?? 0,
    error: j['error'] as String?,
    note: j['note'] as String?,
    audioUrl: j['audioUrl'] as String?,
    rep: j['rep'] as String?,
    audioRep: j['audioRep'] as String?,
    createdAt: j['createdAt'] as int?,
    completedAt: j['completedAt'] as int?,
  );
}
