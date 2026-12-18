import 'package:material_ui/material_ui.dart';

import '../main.dart';
import '../screens/add_link_sheet.dart';
import '../strings.dart';

/// Offers a link the user copied in another app, on whatever screen Grab
/// shows. The clipboard is read only when something new was copied, so
/// Android's "Grab pasted from your clipboard" note appears once per copy.
class ClipWatcher extends ChangeNotifier {
  /// The link waiting for an answer (shown on the home screen).
  String? link;
  bool _busy = false;

  Future<void> check() async {
    if (_busy) return;
    if (!settings.askClipboard) {
      if (link != null) dismiss();
      return;
    }
    _busy = true;
    try {
      final (time, text) = await bridge.clipboard(settings.lastClip);
      if (time != settings.lastClip) await settings.setLastClip(time);
      final l = linkIn(text);
      if (l == null || manager.tasks.any((t) => t.url == l)) return;
      link = l;
      notifyListeners();
      // On another screen than home the banner is not seen: ask with a bar.
      if (navigatorKey.currentState?.canPop() ?? false) {
        messengerKey.currentState
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            duration: const Duration(seconds: 8),
            content: Text('${S.clipboardFound}\n$l', maxLines: 3, overflow: TextOverflow.ellipsis),
            action: SnackBarAction(label: S.download, onPressed: download),
          ));
      }
    } catch (_) {
      // No clipboard access: nothing to offer.
    } finally {
      _busy = false;
    }
  }

  void download() {
    final l = link;
    dismiss();
    final ctx = navigatorKey.currentContext;
    if (l != null && ctx != null) showAddLink(ctx, url: l);
  }

  void dismiss() {
    link = null;
    notifyListeners();
  }
}

/// The first web link in [text].
String? linkIn(String? text) {
  final m = RegExp(r'https?://[^\s<>"]+').firstMatch(text ?? '');
  if (m == null) return null;
  // A link at the end of a sentence: drop the closing punctuation.
  return m.group(0)!.replaceFirst(RegExp(r'[).,;:!?]+$'), '');
}
