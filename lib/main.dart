import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'engine/download_manager.dart';
import 'screens/home_screen.dart';
import 'screens/welcome_screen.dart';
import 'services/native_bridge.dart';
import 'services/settings_service.dart';
import 'strings.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> messengerKey = GlobalKey<ScaffoldMessengerState>();

late final SettingsService settings;
late final NativeBridge bridge;
late final DownloadManager manager;

/// Download/Grab (or the app's own folder when that is not writable).
late final String downloadsDir;

const seedColor = Color(0xFF0E7C7B);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  settings = SettingsService();
  await settings.load();
  bridge = NativeBridge();
  downloadsDir = await bridge.downloadsDir();
  final support = await getApplicationSupportDirectory();
  manager = DownloadManager(
    stateFile: File('${support.path}/downloads.json'),
    workRoot: Directory(await bridge.workDir()),
    host: bridge,
  );
  _applySettings();
  settings.addListener(_applySettings);
  bridge.onPauseAll = manager.pauseAll;
  bridge.onTimeout = () {
    manager.pauseAll();
    messengerKey.currentState?.showSnackBar(SnackBar(content: Text(S.timeoutPaused)));
  };
  await manager.load();
  runApp(const GrabApp());
}

void _applySettings() {
  manager
    ..connections = settings.connections
    ..maxConcurrent = settings.parallel
    ..speedLimit = settings.speedLimit;
}

class GrabApp extends StatelessWidget {
  const GrabApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        title: S.appName,
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        scaffoldMessengerKey: messengerKey,
        themeMode: settings.theme,
        theme: ThemeData(colorSchemeSeed: seedColor, brightness: Brightness.light),
        darkTheme: ThemeData(colorSchemeSeed: seedColor, brightness: Brightness.dark),
        home: settings.lang == null ? const WelcomeScreen() : const HomeScreen(),
      ),
    );
  }
}
