import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../strings.dart';

class SettingsService extends ChangeNotifier {
  late SharedPreferences _p;

  /// Null until the user picks a language on the welcome screen.
  AppLang? lang;
  ThemeMode theme = ThemeMode.system;
  int connections = 8;
  int parallel = 3;

  /// Bytes per second, 0 = no limit.
  int speedLimit = 0;

  /// Offer links copied in other apps.
  bool askClipboard = true;

  /// Time of the last copy already looked at (ms).
  int lastClip = 0;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    final l = _p.getString('lang');
    lang = l == null ? null : AppLang.values.byName(l);
    S.lang = lang ?? AppLang.en;
    theme = ThemeMode.values.byName(_p.getString('theme') ?? 'system');
    connections = _p.getInt('connections') ?? 8;
    parallel = _p.getInt('parallel') ?? 3;
    speedLimit = _p.getInt('speedLimit') ?? 0;
    askClipboard = _p.getBool('askClipboard') ?? true;
    lastClip = _p.getInt('lastClip') ?? 0;
  }

  Future<void> setAskClipboard(bool v) async {
    askClipboard = v;
    await _p.setBool('askClipboard', v);
    notifyListeners();
  }

  Future<void> setLastClip(int v) async {
    lastClip = v;
    await _p.setInt('lastClip', v);
  }

  Future<void> setLang(AppLang v) async {
    lang = v;
    S.lang = v;
    await _p.setString('lang', v.name);
    notifyListeners();
  }

  Future<void> setTheme(ThemeMode v) async {
    theme = v;
    await _p.setString('theme', v.name);
    notifyListeners();
  }

  Future<void> setConnections(int v) async {
    connections = v;
    await _p.setInt('connections', v);
    notifyListeners();
  }

  Future<void> setParallel(int v) async {
    parallel = v;
    await _p.setInt('parallel', v);
    notifyListeners();
  }

  Future<void> setSpeedLimit(int v) async {
    speedLimit = v;
    await _p.setInt('speedLimit', v);
    notifyListeners();
  }
}
