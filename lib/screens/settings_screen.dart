import 'package:material_ui/material_ui.dart';

import '../main.dart';
import '../strings.dart';
import '../widgets/app_logo.dart';
import 'welcome_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  static const _limits = [0, 512 * 1024, 1024 * 1024, 5 * 1024 * 1024, 10 * 1024 * 1024];

  String _limitLabel(int v) => v == 0 ? S.noLimit : formatBytes(v).replaceAll('.0', '');

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final theme = Theme.of(context);
        Widget section(String title, Widget child, {String? help}) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
              const SizedBox(height: 10),
              SizedBox(width: double.infinity, child: child),
              if (help != null) ...[
                const SizedBox(height: 6),
                Text(help, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ],
          ),
        );
        return Scaffold(
          appBar: AppBar(title: Text(S.settings)),
          body: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              section(
                S.language,
                SegmentedButton<AppLang>(
                  segments: const [
                    ButtonSegment(value: AppLang.en, label: Text(S.langEnglish)),
                    ButtonSegment(value: AppLang.tr, label: Text(S.langTurkish)),
                  ],
                  selected: {settings.lang ?? AppLang.en},
                  onSelectionChanged: (v) => settings.setLang(v.first),
                ),
              ),
              section(
                S.theme,
                SegmentedButton<ThemeMode>(
                  segments: [
                    ButtonSegment(value: ThemeMode.system, label: Text(S.themeSystem)),
                    ButtonSegment(value: ThemeMode.light, label: Text(S.themeLight)),
                    ButtonSegment(value: ThemeMode.dark, label: Text(S.themeDark)),
                  ],
                  selected: {settings.theme},
                  onSelectionChanged: (v) => settings.setTheme(v.first),
                ),
              ),
              section(
                S.connectionsTitle,
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [for (final n in [1, 2, 4, 8, 16]) ButtonSegment(value: n, label: Text('$n'))],
                  selected: {settings.connections},
                  onSelectionChanged: (v) => settings.setConnections(v.first),
                ),
                help: S.connectionsText,
              ),
              section(
                S.parallelTitle,
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [for (final n in [1, 2, 3, 5]) ButtonSegment(value: n, label: Text('$n'))],
                  selected: {settings.parallel},
                  onSelectionChanged: (v) => settings.setParallel(v.first),
                ),
              ),
              section(
                S.speedTitle,
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: [
                      for (final v in _limits)
                        ButtonSegment(value: v, label: Text(_limitLabel(v), softWrap: false)),
                    ],
                    selected: {_limits.contains(settings.speedLimit) ? settings.speedLimit : 0},
                    onSelectionChanged: (v) => settings.setSpeedLimit(v.first),
                  ),
                ),
              ),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                title: Text(S.askClipboard),
                subtitle: Text(S.askClipboardText),
                value: settings.askClipboard,
                onChanged: settings.setAskClipboard,
              ),
              section(
                S.folder,
                Text(downloadsDir.replaceFirst('/storage/emulated/0/', ''), style: theme.textTheme.bodyMedium),
              ),
              const SizedBox(height: 8),
              const Divider(indent: 20, endIndent: 20),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(S.about, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const Icon(Icons.auto_stories_outlined),
                title: Text(S.showTour),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const WelcomeScreen(again: true)),
                ),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const AppLogo(size: 40),
                title: const Text(S.appName),
                subtitle: Text('${S.version} ${S.appVersion} · ${S.license}'),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(S.aboutText, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: SelectableText(S.githubUrl, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary)),
              ),
            ],
          ),
        );
      },
    );
  }
}
