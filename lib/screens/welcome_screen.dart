import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../main.dart';
import '../strings.dart';
import '../widgets/app_logo.dart';
import '../widgets/tour_kit.dart';

/// First-run tour: welcome and language, four feature pages with drawings,
/// privacy. Also opened again from Settings ([again]).
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key, this.again = false});

  /// Opened from Settings: the language is already chosen, Start closes it.
  final bool again;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  @override
  void initState() {
    super.initState();
    // First start: the phone's own language, if it is one of ours.
    if (!widget.again && settings.lang == null) {
      S.lang = ui.PlatformDispatcher.instance.locale.languageCode == 'tr' ? AppLang.tr : AppLang.en;
    }
  }

  void _setLanguage(AppLang lang) {
    setState(() => S.lang = lang);
    if (widget.again) settings.setLang(lang);
  }

  void _done() {
    if (widget.again) {
      Navigator.of(context).pop();
    } else {
      settings.setLang(S.lang);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TourScaffold(
      skipLabel: S.tourSkip,
      nextLabel: S.tourNext,
      startLabel: widget.again ? S.close : S.start,
      startIcon: widget.again ? Icons.check : Icons.download,
      onDone: _done,
      pages: [
        TourPageData(
          panel: scheme.primaryContainer,
          art: const _LogoArt(),
          title: S.welcomeTitle,
          text: S.welcomeText,
          extra: TourLanguageChoice<AppLang>(
            value: S.lang,
            options: const [(AppLang.en, S.langEnglish), (AppLang.tr, S.langTurkish)],
            onChanged: _setLanguage,
          ),
        ),
        TourPageData(panel: scheme.secondaryContainer, art: const _PartsArt(), title: S.tour1Title, text: S.tour1Text),
        TourPageData(panel: scheme.tertiaryContainer, art: const _BrowserArt(), title: S.tour2Title, text: S.tour2Text),
        TourPageData(panel: scheme.primaryContainer, art: const _MergeArt(), title: S.tour3Title, text: S.tour3Text),
        TourPageData(panel: scheme.secondaryContainer, art: const _ClipFilesArt(), title: S.tour4Title, text: S.tour4Text),
        TourPageData(
          panel: scheme.tertiaryContainer,
          art: TourPrivacyArt(
            chips: [
              (Icons.block, S.chipNoAds),
              (Icons.person_off_outlined, S.chipNoAccount),
              (Icons.visibility_off_outlined, S.chipNoTracking),
              (Icons.code, S.chipOpenSource),
            ],
          ),
          title: S.privacyTitle,
          text: S.privacyText,
        ),
      ],
    );
  }
}

// Drawings, each on a 280 x 230 canvas.

class _LogoArt extends StatelessWidget {
  const _LogoArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          decoration: const BoxDecoration(
            boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8))],
            borderRadius: BorderRadius.all(Radius.circular(36)),
          ),
          child: const AppLogo(size: 136),
        ),
        const SizedBox(height: 22),
        Text(
          S.appName,
          style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer, letterSpacing: 0.3),
        ),
      ],
    );
  }
}

/// White card with a soft shadow, the base of most drawings.
class _Card extends StatelessWidget {
  const _Card({required this.child, this.width, this.padding = const EdgeInsets.all(12)});
  final Widget child;
  final double? width;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    padding: padding,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(16),
      boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 12, offset: Offset(0, 5))],
    ),
    child: child,
  );
}

/// A file cut into eight parts that fill at the same time, and a dropped
/// connection that goes on by itself.
class _PartsArt extends StatelessWidget {
  const _PartsArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const fill = [0.9, 0.6, 1.0, 0.75, 0.5, 0.85, 0.65, 0.95];
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _Card(
          width: 250,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.insert_drive_file_outlined, color: scheme.primary, size: 22),
                  const SizedBox(width: 8),
                  TourLine(110, 10, scheme.onSurface.withValues(alpha: 0.7)),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (var i = 0; i < fill.length; i++) ...[
                    if (i > 0) const SizedBox(width: 3),
                    Expanded(
                      child: Container(
                        height: 14,
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: fill[i],
                          child: Container(
                            decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(4)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              TourLine(150, 8, scheme.onSurfaceVariant.withValues(alpha: 0.5)),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TourChip(icon: Icons.wifi_off, label: S.chipCut, iconColor: scheme.error),
            const SizedBox(width: 8),
            const TourArrow(),
            const SizedBox(width: 8),
            TourChip(icon: Icons.replay, label: S.chipGoesOn),
          ],
        ),
      ],
    );
  }
}

/// The browser with a playing video, and the list of what it found.
class _BrowserArt extends StatelessWidget {
  const _BrowserArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final grey = scheme.onSurfaceVariant.withValues(alpha: 0.35);
    Widget row(IconData icon, String a, String b) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: scheme.primary),
          const SizedBox(width: 6),
          Text(a, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: scheme.onSurface)),
          const Spacer(),
          Text(b, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        TourPhone(
          screen: scheme.surface,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              children: [
                Container(height: 12, decoration: BoxDecoration(color: grey, borderRadius: BorderRadius.circular(6))),
                const SizedBox(height: 10),
                Container(
                  height: 58,
                  decoration: BoxDecoration(color: const Color(0xFF263238), borderRadius: BorderRadius.circular(6)),
                  child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 30),
                ),
                const SizedBox(height: 8),
                TourLine(80, 6, grey),
                const SizedBox(height: 5),
                TourLine(60, 6, grey),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(10)),
                  child: Text(
                    S.videosFound(2),
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: scheme.onPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 12),
        _Card(
          width: 150,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              row(Icons.movie_outlined, '1080p', '598 MB'),
              row(Icons.movie_outlined, '720p', '310 MB'),
              const Divider(height: 10),
              row(Icons.subtitles_outlined, S.langTurkish, '.vtt'),
              row(Icons.subtitles_outlined, S.langEnglish, '.vtt'),
            ],
          ),
        ),
      ],
    );
  }
}

/// Picture and sound, joined into one MP4.
class _MergeArt extends StatelessWidget {
  const _MergeArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget tile(IconData icon, String label, Color color) => _Card(
      width: 92,
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        children: [
          Icon(icon, size: 34, color: color),
          const SizedBox(height: 6),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.onSurface)),
        ],
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            tile(Icons.movie_outlined, S.picture, scheme.primary),
            const SizedBox(height: 12),
            tile(Icons.graphic_eq, S.sound, scheme.tertiary),
          ],
        ),
        const SizedBox(width: 12),
        const TourArrow(),
        const SizedBox(width: 12),
        _Card(
          width: 104,
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(Icons.video_file_outlined, size: 54, color: scheme.primary),
                  Positioned(
                    right: -8,
                    bottom: -4,
                    child: Container(
                      decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle),
                      child: const Icon(Icons.check_circle, size: 24, color: Color(0xFF2E7D32)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('.mp4', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: scheme.onSurface)),
            ],
          ),
        ),
      ],
    );
  }
}

/// A copied link that asks to be downloaded, and the files of a page with ticks.
class _ClipFilesArt extends StatelessWidget {
  const _ClipFilesArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget file(IconData icon, String name, bool on) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(on ? Icons.check_box : Icons.check_box_outline_blank, size: 18, color: on ? scheme.primary : scheme.outline),
          const SizedBox(width: 6),
          Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(name, style: TextStyle(fontSize: 12, color: scheme.onSurface)),
        ],
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _Card(
          width: 122,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.content_paste, size: 22, color: scheme.primary),
              const SizedBox(height: 6),
              TourLine(96, 7, scheme.onSurfaceVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    S.download,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: scheme.onPrimary),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _Card(
          width: 134,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              file(Icons.description_outlined, 'notes.pdf', true),
              file(Icons.image_outlined, 'photo.jpg', true),
              file(Icons.folder_zip_outlined, 'files.zip', false),
              file(Icons.music_note_outlined, 'song.mp3', true),
            ],
          ),
        ),
      ],
    );
  }
}
