/// App UI language. English is the default; Turkish can be chosen at first
/// start or in Settings.
enum AppLang { en, tr }

/// All user-facing strings in English and Turkish.
class S {
  static AppLang lang = AppLang.en;

  static String _t(String en, String tr) => lang == AppLang.tr ? tr : en;

  static const String appName = 'Grab';
  static const String appVersion = '1.2.6';
  static const String license = 'MIT';
  static const String githubUrl = 'https://github.com/Bayraminadresi/grab';

  // Common
  static String get ok => _t('OK', 'Tamam');
  static String get cancel => _t('Cancel', 'Vazgeç');
  static String get delete => _t('Delete', 'Sil');
  static String get settings => _t('Settings', 'Ayarlar');
  static String get close => _t('Close', 'Kapat');
  static String get language => _t('Language', 'Dil');
  static const String langEnglish = 'English';
  static const String langTurkish = 'Türkçe';

  // Welcome
  static String get welcomeTitle => _t('Fast downloads, no ads', 'Hızlı indirme, reklamsız');
  static String get welcomeText => _t(
    'A download manager for your own use: files, videos from web pages and whole pages. Pick your language.',
    'Kendi kullanımın için bir indirme yöneticisi: dosyalar, sayfalardaki videolar ve bütün sayfalar. Dilini seç.',
  );
  static String get start => _t('Start', 'Başla');
  static String get tourSkip => _t('Skip', 'Geç');
  static String get tourNext => _t('Next', 'İleri');
  static String get showTour => _t('Show the introduction', 'Tanıtımı göster');
  static String get tour1Title => _t('Fast, and it goes on', 'Hızlı ve kaldığı yerden');
  static String get tour1Text => _t(
    'Each file is cut into parts that come over up to 16 connections at once. '
        'Pause whenever you like; if the internet drops, the download goes on by itself when it is back.',
    'Her dosya parçalara bölünür, parçalar 16 bağlantıya kadar aynı anda iner. '
        'İstediğinde duraklat; internet koparsa geri gelince indirme kendiliğinden sürer.',
  );
  static String get tour2Title => _t('Videos on web pages', 'Sayfalardaki videolar');
  static String get tour2Text => _t(
    'Open a page in the browser and play the video. Grab lists what it finds, '
        'with every quality, its size and the subtitles. Tabs keep several pages open.',
    'Sayfayı tarayıcıda aç, videoyu oynat. Grab bulduklarını her kalitesi, '
        'boyutu ve altyazılarıyla listeler. Sekmelerle birkaç sayfa açık kalır.',
  );
  static String get tour3Title => _t('Picture and sound in one file', 'Görüntü ve ses tek dosyada');
  static String get tour3Text => _t(
    'Many sites send the sound apart from the picture (HLS, DASH). Grab downloads both '
        'and joins them into one MP4 on the phone, without re-encoding.',
    'Birçok site sesi görüntüden ayrı gönderir (HLS, DASH). Grab ikisini de indirir '
        've telefonda, yeniden kodlamadan tek bir MP4\'te birleştirir.',
  );
  static String get tour4Title => _t('Copied links, whole pages', 'Kopyalanan bağlantı, bütün sayfa');
  static String get tour4Text => _t(
    'Copy a link in another app and come back: Grab asks whether to download it. '
        'In the browser, pick the pictures, documents and archives of a page and get them together.',
    'Başka bir uygulamada bağlantı kopyalayıp dön: Grab indirilsin mi diye sorar. '
        'Tarayıcıda bir sayfanın resimlerini, belgelerini ve arşivlerini seçip birlikte indir.',
  );
  static String get privacyTitle => _t('Only between you and the server', 'Yalnız seninle sunucu arasında');
  static String get privacyText => _t(
    'Downloads come straight from the server to your phone. Grab has no account and no server of its own, '
        'and tells no one what you download.',
    'İndirmeler doğrudan sunucudan telefonuna gelir. Grab\'ın hesabı ve kendi sunucusu yok; '
        'ne indirdiğini kimseye bildirmez.',
  );
  static String get chipNoAds => _t('No ads', 'Reklam yok');
  static String get chipNoAccount => _t('No account', 'Hesap yok');
  static String get chipNoTracking => _t('No tracking', 'Takip yok');
  static String get chipOpenSource => _t('Open source', 'Açık kaynak');
  static String get chipCut => _t('Cut', 'Koptu');
  static String get chipGoesOn => _t('Goes on', 'Sürüyor');
  static String get picture => _t('Picture', 'Görüntü');
  static String get sound => _t('Sound', 'Ses');

  // Home
  static String get downloads => _t('Downloads', 'İndirmeler');
  static String get addLink => _t('Add link', 'Bağlantı ekle');
  static String get browser => _t('Browser', 'Tarayıcı');
  static String get emptyTitle => _t('No downloads yet', 'Henüz indirme yok');
  static String get emptyText => _t(
    'Paste a link, share one from another app, or open the browser to find videos.',
    'Bir bağlantı yapıştır, başka bir uygulamadan paylaş ya da videoları bulmak için tarayıcıyı aç.',
  );
  static String get clipboardFound => _t('Link on the clipboard', 'Panoda bağlantı var');
  static String get download => _t('Download', 'İndir');
  static String get pauseAll => _t('Pause all', 'Tümünü duraklat');
  static String get resumeAll => _t('Resume all', 'Tümünü sürdür');
  static String get clearDone => _t('Clear finished', 'Bitenleri temizle');
  static String get pause => _t('Pause', 'Duraklat');
  static String get resume => _t('Resume', 'Sürdür');
  static String get retry => _t('Try again', 'Yeniden dene');
  static String get open => _t('Open', 'Aç');
  static String get share => _t('Share', 'Paylaş');
  static String get copyLink => _t('Copy link', 'Bağlantıyı kopyala');
  static String get linkCopied => _t('Link copied', 'Bağlantı kopyalandı');
  static String get remove => _t('Remove', 'Kaldır');
  static String get removeTitle => _t('Remove download?', 'İndirme kaldırılsın mı?');
  static String get alsoDeleteFile => _t('Also delete the file', 'Dosyayı da sil');
  static String get noAppToOpen => _t('No app can open this file.', 'Bu dosyayı açabilecek uygulama yok.');
  static String get fileGone => _t('The file is no longer there.', 'Dosya artık yerinde değil.');
  static String get queued => _t('Waiting', 'Sırada');
  static String get paused => _t('Paused', 'Duraklatıldı');
  static String get done => _t('Done', 'Bitti');
  static String get failed => _t('Failed', 'Başarısız');
  static String get notResumable =>
      _t('Server does not allow resuming', 'Sunucu devam ettirmeye izin vermiyor');
  static String connections(int n) => _t('$n connections', '$n bağlantı');
  static String pieces(int a, int b) => _t('$a / $b pieces', '$a / $b parça');
  static String left(String t) => _t('$t left', '$t kaldı');
  static String get savedIn => _t('Saved in Download/Grab', 'Download/Grab klasörüne kaydedilir');

  static String error(String? code) {
    if (code == null) return failed;
    if (code.startsWith('http:')) {
      final c = code.substring(5);
      if (c == '404') return _t('Not found on the server (404)', 'Sunucuda bulunamadı (404)');
      if (c == '403') {
        return _t('The server refused (403). The link may have expired.',
            'Sunucu reddetti (403). Bağlantının süresi dolmuş olabilir.');
      }
      return _t('Server error ($c)', 'Sunucu hatası ($c)');
    }
    switch (code) {
      case 'net':
        return _t('Connection lost · goes on when the internet is back',
            'Bağlantı koptu · internet gelince sürecek');
      case 'space':
        return _t('Phone storage is full', 'Telefonun depolama alanı dolu');
      case 'file':
        return _t('The file could not be written', 'Dosya yazılamadı');
      case 'changed':
        return _t('The file changed on the server', 'Dosya sunucuda değişti');
      case 'live':
        return _t('Live streams cannot be saved', 'Canlı yayınlar kaydedilemez');
      case 'drm':
        return _t('This video is copy-protected', 'Bu video kopya korumalı');
      case 'empty':
        return _t('The video list is empty', 'Video listesi boş');
      case 'format':
        return _t('The video list could not be read', 'Video listesi okunamadı');
    }
    return failed;
  }

  // Add dialog
  static String get linkHint => _t('https://…', 'https://…');
  static String get check => _t('Check', 'Kontrol et');
  static String get checking => _t('Checking…', 'Kontrol ediliyor…');
  static String get fileName => _t('File name', 'Dosya adı');
  static String get size => _t('Size', 'Boyut');
  static String get unknown => _t('unknown', 'bilinmiyor');
  static String get resumableYes => _t('Can pause and continue', 'Duraklatılıp sürdürülebilir');
  static String get resumableNo => _t('Cannot continue after a stop; one connection',
      'Durursa baştan başlar; tek bağlantı');
  static String get quality => _t('Quality', 'Kalite');
  static String get soundJoined => _t('sound is separate, it will be joined', 'ses ayrı, birleştirilecek');
  static String get dashVideo => _t('Streaming video (DASH)', 'Akış videosu (DASH)');
  static String soundTrack(String q) => _t('Sound: $q (joined with the picture)', 'Ses: $q (görüntüyle birleştirilir)');
  static String get askClipboard => _t('Offer copied links', 'Kopyalanan bağlantıları sor');
  static String get askClipboardText => _t(
    'When you copy a link in another app and come back, Grab asks whether to download it.',
    'Başka bir uygulamada bağlantı kopyalayıp Grab\'a dönünce indirilsin mi diye sorar.',
  );
  static String get pageFiles => _t('Files on this page', 'Sayfadaki dosyalar');
  static String get noPageFiles => _t(
    'This page links to no files (pictures, documents, archives, music, videos).',
    'Bu sayfada dosya bağlantısı yok (resim, belge, arşiv, müzik, video).',
  );
  static String get groupAudio => _t('Music and sound', 'Müzik ve ses');
  static String get groupImages => _t('Pictures', 'Resimler');
  static String get groupDocuments => _t('Documents', 'Belgeler');
  static String get groupArchives => _t('Archives and apps', 'Arşivler ve uygulamalar');
  static String get selectAll => _t('Select all', 'Tümünü seç');
  static String get selectNone => _t('Select none', 'Seçimi kaldır');
  static String downloadN(int n) => _t('Download $n', '$n dosyayı indir');
  static String checkingFiles(int d, int n) => _t('Checking $d / $n…', 'Bakılıyor $d / $n…');
  static String filesAdded(int ok, int bad) => bad == 0
      ? _t('$ok files added to the downloads', '$ok dosya indirmelere eklendi')
      : _t('$ok files added, $bad could not be reached', '$ok dosya eklendi, $bad dosyaya ulaşılamadı');
  static String get merging => _t('Joining picture and sound…', 'Görüntü ve ses birleştiriliyor…');
  /// Notes are saved as codes; older downloads saved the sentence itself.
  static String note(String code) => switch (code) {
    'videoonly' => videoOnly,
    'audioapart' => _t('Sound saved as a separate file next to it', 'Ses yanına ayrı dosya olarak kaydedildi'),
    'notmp4' => _t('Could not be turned into MP4, saved as it came', 'MP4\'e çevrilemedi, geldiği gibi kaydedildi'),
    _ => code,
  };
  static String get videoOnly => _t('video only, sound is separate', 'yalnız görüntü, ses ayrı');
  static String get notALink => _t('This is not a web link.', 'Bu bir web bağlantısı değil.');
  static String get checkFailed => _t('Could not reach the file', 'Dosyaya ulaşılamadı');
  static String get videoFile => _t('Video file', 'Video dosyası');
  static String get hlsVideo => _t('Streaming video (HLS)', 'Akış videosu (HLS)');
  static String duration(String d) => _t('Length $d', 'Süre $d');
  static String get startNow => _t('Start now', 'Hemen başlat');

  // Browser
  static String get searchOrUrl => _t('Search or type a link', 'Ara ya da bağlantı yaz');
  static String videosFound(int n) => _t('$n videos', '$n video');
  static String get foundMedia => _t('Found on this page', 'Bu sayfada bulunanlar');
  static String get noMedia => _t(
    'No video found yet. Start playing the video, then look again.',
    'Henüz video bulunmadı. Videoyu oynat, sonra tekrar bak.',
  );
  static String get mediaHint => _t(
    'Videos that the site protects (DRM) or plays as blob: cannot be saved.',
    'Sitenin koruduğu (DRM) ya da blob: olarak oynattığı videolar kaydedilemez.',
  );
  static String get downloadFile => _t('Download this file?', 'Bu dosya indirilsin mi?');
  static String get back => _t('Back', 'Geri');
  static String get forward => _t('Forward', 'İleri');
  static String get reload => _t('Reload', 'Yenile');
  static String get stop => _t('Stop', 'Durdur');
  static String get home => _t('Start page', 'Başlangıç sayfası');
  static String get clear => _t('Clear', 'Temizle');
  static String get tabs => _t('Tabs', 'Sekmeler');
  static String tabsCount(int n) => _t('$n tabs', '$n sekme');
  static String get newTab => _t('New tab', 'Yeni sekme');
  static String get closeTab => _t('Close tab', 'Sekmeyi kapat');
  static String get startHint => _t(
    'Search with DuckDuckGo or type a link. Open a page with a video, play it, then tap Videos.',
    'DuckDuckGo ile ara ya da bağlantı yaz. Video olan sayfayı aç, videoyu oynat, sonra Video düğmesine dokun.',
  );
  static String get videos => _t('Videos', 'Videolar');
  static String resolution(String p, String wh) => _t('Resolution: $p ($wh)', 'Çözünürlük: $p ($wh)');
  static String qualitiesList(String list) => _t('Qualities: $list', 'Kaliteler: $list');
  static String get subtitles => _t('Subtitles', 'Altyazılar');
  static String get subtitle => _t('Subtitle', 'Altyazı');
  static String get subtitleInVideo => _t('Listed with the video', 'Videoyla birlikte listelenen');
  static String get checkingSize => _t('Checking size…', 'Boyut bakılıyor…');

  // Settings
  static String get theme => _t('Theme', 'Tema');
  static String get themeSystem => _t('System', 'Sistem');
  static String get themeLight => _t('Light', 'Açık');
  static String get themeDark => _t('Dark', 'Koyu');
  static String get connectionsTitle => _t('Connections per download', 'İndirme başına bağlantı');
  static String get connectionsText => _t(
    'More connections are faster on most servers. Some servers limit them.',
    'Çoğu sunucuda bağlantı arttıkça hız artar. Bazı sunucular bunu sınırlar.',
  );
  static String get parallelTitle => _t('Downloads at the same time', 'Aynı anda indirme');
  static String get speedTitle => _t('Speed limit', 'Hız sınırı');
  static String get noLimit => _t('None', 'Yok');
  static String get folder => _t('Folder', 'Klasör');
  static String get about => _t('About', 'Hakkında');
  static String get version => _t('Version', 'Sürüm');
  static String get aboutText => _t(
    'No ads, no account, no tracking. Downloads go straight from the server to your phone.',
    'Reklam yok, hesap yok, takip yok. İndirmeler doğrudan sunucudan telefonuna gelir.',
  );

  // Notifications
  static String runningTitle(int n) =>
      n == 1 ? _t('Downloading', 'İndiriliyor') : _t('$n downloads', '$n indirme');
  static String get doneTitle => _t('Download finished', 'İndirme bitti');
  static String get failedTitle => _t('Download failed', 'İndirme başarısız');
  static String get timeoutPaused => _t(
    'Android paused downloads after a long run. Tap Resume all.',
    'Android uzun süren indirmeleri duraklattı. Tümünü sürdür\'e dokun.',
  );
}

String formatBytes(num b) {
  if (b < 1024) return '${b.round()} B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

String formatSpeed(double bps) => '${formatBytes(bps)}/s';

String formatDuration(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}
