import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Building blocks of the first-run tour, shared in look with the other apps:
/// a big colored panel with a drawing of the feature, then a short title and text.

/// One page of the tour.
class TourPageData {
  final Color panel;
  final Widget art;
  final String title;
  final String text;
  final Widget? extra;
  const TourPageData({required this.panel, required this.art, required this.title, required this.text, this.extra});
}

/// Pages with a Skip button at the top, dots and a Next / Start button at the bottom.
class TourScaffold extends StatefulWidget {
  final List<TourPageData> pages;
  final String skipLabel;
  final String nextLabel;
  final String startLabel;
  final IconData startIcon;
  final VoidCallback onDone;

  const TourScaffold({
    super.key,
    required this.pages,
    required this.skipLabel,
    required this.nextLabel,
    required this.startLabel,
    required this.onDone,
    this.startIcon = Icons.check,
  });

  @override
  State<TourScaffold> createState() => _TourScaffoldState();
}

class _TourScaffoldState extends State<TourScaffold> {
  final PageController _pages = PageController();
  int _index = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _next() {
    if (_index == widget.pages.length - 1) {
      widget.onDone();
    } else {
      _pages.nextPage(duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final count = widget.pages.length;
    final last = _index == count - 1;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 56,
              child: Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: AnimatedOpacity(
                    opacity: last ? 0 : 1,
                    duration: const Duration(milliseconds: 200),
                    child: TextButton(onPressed: last ? null : widget.onDone, child: Text(widget.skipLabel)),
                  ),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: count,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) => _page(theme, scheme, widget.pages[i]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 8, 20, 20),
              child: Row(
                children: [
                  for (var i = 0; i < count; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.only(right: 6),
                      width: i == _index ? 28 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: i == _index ? scheme.primary : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  const Spacer(),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 52),
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                    ),
                    onPressed: _next,
                    iconAlignment: IconAlignment.end,
                    icon: Icon(last ? widget.startIcon : Icons.arrow_forward),
                    label: Text(last ? widget.startLabel : widget.nextLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _page(ThemeData theme, ColorScheme scheme, TourPageData p) {
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p.title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        Text(p.text, style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant, height: 1.45)),
        if (p.extra != null) ...[const SizedBox(height: 16), p.extra!],
      ],
    );
    return LayoutBuilder(
      builder: (context, c) {
        // Landscape (tablets, a phone on its side): drawing on the left, words on the right.
        if (c.maxWidth > c.maxHeight * 1.3) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: double.infinity,
                    decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(32)),
                    padding: const EdgeInsets.all(20),
                    child: FittedBox(child: SizedBox(width: 280, height: 230, child: p.art)),
                  ),
                ),
                const SizedBox(width: 28),
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(physics: const ClampingScrollPhysics(), child: words),
                  ),
                ),
              ],
            ),
          );
        }
        // The drawing takes what is left after the text, but never less than a third of the page.
        final textHeight = p.extra == null ? 190.0 : 250.0;
        final artHeight = math.max(c.maxHeight * 0.34, c.maxHeight - textHeight - 24);
        return SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: artHeight,
                  width: double.infinity,
                  decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(32)),
                  padding: const EdgeInsets.all(24),
                  child: FittedBox(child: SizedBox(width: 280, height: 230, child: p.art)),
                ),
                const SizedBox(height: 28),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: words),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Two big buttons to pick the language on the welcome page.
class TourLanguageChoice<T> extends StatelessWidget {
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;
  const TourLanguageChoice({super.key, required this.value, required this.options, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        for (final (i, (v, label)) in options.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: Material(
              color: v == value ? scheme.primaryContainer : scheme.surfaceContainerHighest,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: v == value ? scheme.primary : Colors.transparent, width: 2),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => onChanged(v),
                child: SizedBox(
                  height: 56,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        v == value ? Icons.check_circle : Icons.circle_outlined,
                        size: 20,
                        color: v == value ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text(label, style: theme.textTheme.titleMedium),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// A shield with short promises around it, for the privacy page.
class TourPrivacyArt extends StatelessWidget {
  final IconData icon;
  final List<(IconData, String)> chips;
  const TourPrivacyArt({super.key, required this.chips, this.icon = Icons.shield_outlined});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 104,
          height: 104,
          decoration: BoxDecoration(color: scheme.onSecondaryContainer, shape: BoxShape.circle),
          child: Icon(icon, size: 56, color: scheme.secondaryContainer),
        ),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [for (final (i, label) in chips) TourChip(icon: i, label: label)],
        ),
      ],
    );
  }
}

/// A white pill with an icon and a short label.
class TourChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? iconColor;
  const TourChip({super.key, required this.icon, required this.label, this.iconColor});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [BoxShadow(color: Color(0x1A000000), blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: iconColor ?? scheme.primary),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.onSurface)),
        ],
      ),
    );
  }
}

/// A simple phone outline with content inside.
class TourPhone extends StatelessWidget {
  final double width;
  final double height;
  final Widget child;
  final Color screen;
  const TourPhone({super.key, this.width = 104, this.height = 190, required this.child, this.screen = Colors.white});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: const Color(0xFF1F1F24),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 12, offset: Offset(0, 5))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: ColoredBox(color: screen, child: SizedBox.expand(child: child)),
      ),
    );
  }
}

/// A rounded bar standing for a line of text.
class TourLine extends StatelessWidget {
  final double width;
  final double height;
  final Color color;
  const TourLine(this.width, this.height, this.color, {super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(height / 2)),
  );
}

/// Arrow in a dark circle, pointing from one part of a drawing to the next.
class TourArrow extends StatelessWidget {
  final IconData icon;
  const TourArrow({super.key, this.icon = Icons.arrow_forward});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(color: scheme.onSurfaceVariant, shape: BoxShape.circle),
      child: Icon(icon, size: 20, color: scheme.surface),
    );
  }
}
