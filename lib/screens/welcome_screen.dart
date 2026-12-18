import 'package:material_ui/material_ui.dart';

import '../main.dart';
import '../strings.dart';
import '../widgets/app_logo.dart';

/// First start: language and a short explanation.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  AppLang _lang = AppLang.en;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
          child: Column(
            children: [
              const Spacer(),
              const AppLogo(size: 112),
              const SizedBox(height: 28),
              Text(S.appName, style: theme.textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(S.welcomeTitle, style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              Text(
                S.welcomeText,
                style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const Spacer(),
              SegmentedButton<AppLang>(
                segments: const [
                  ButtonSegment(value: AppLang.en, label: Text(S.langEnglish)),
                  ButtonSegment(value: AppLang.tr, label: Text(S.langTurkish)),
                ],
                selected: {_lang},
                onSelectionChanged: (v) => setState(() {
                  _lang = v.first;
                  S.lang = _lang;
                }),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => settings.setLang(_lang),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(S.start),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
