part of '../main_preview.dart';

enum _PlatformFrame {
  mac('macOS', 32),
  windows('Windows', 32),
  linux('Linux · GNOME', 42);

  const _PlatformFrame(this.label, this.height);
  final String label;
  final double height;
}

/// Simulated window manager, outside the app's MediaQuery and Navigator.
class _Chrome extends StatelessWidget {
  const _Chrome({
    required this.platform,
    required this.dark,
    required this.maximized,
    required this.onHide,
    required this.onZoom,
  });
  final _PlatformFrame platform;
  final bool dark, maximized;
  final ValueChanged<bool> onHide;
  final VoidCallback onZoom;
  @override
  Widget build(BuildContext context) {
    final mac = platform == _PlatformFrame.mac;
    final win = platform == _PlatformFrame.windows;
    final ink = dark ? const Color(0xfff1efef) : const Color(0xff373638);
    final title = Text(
      'Fungi',
      style: TextStyle(
        color: ink,
        fontSize: win ? 13 : 14,
        fontWeight: win ? FontWeight.w400 : FontWeight.w600,
      ),
    );
    Widget control(int i) {
      final label = [
        'Minimize',
        maximized ? 'Restore' : 'Maximize',
        'Close',
      ][i];
      final color = [
        const Color(0xffffbd44),
        const Color(0xff28c840),
        const Color(0xffff5f57),
      ][i];
      return Tooltip(
        message: '$label preview window',
        child: Semantics(
          label: '$label preview window',
          button: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: i == 1 ? onZoom : () => onHide(i == 2),
              hoverColor: win && i == 2
                  ? const Color(0xffe85858)
                  : ink.withValues(alpha: .09),
              child: SizedBox(
                width: mac
                    ? 20
                    : win
                    ? 46
                    : 36,
                height: platform.height,
                child: Center(
                  child: Container(
                    width: mac
                        ? 12
                        : win
                        ? 18
                        : 25,
                    height: mac
                        ? 12
                        : win
                        ? 18
                        : 25,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: mac
                          ? color
                          : win
                          ? Colors.transparent
                          : ink.withValues(alpha: .09),
                      border: mac
                          ? Border.all(
                              color: const Color(0x22000000),
                              width: .7,
                            )
                          : null,
                    ),
                    child: mac
                        ? null
                        : Center(
                            child: i == 1 && !maximized
                                ? Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: ink,
                                        width: win ? 1 : 1.5,
                                      ),
                                      borderRadius: BorderRadius.circular(1),
                                    ),
                                  )
                                : Icon(
                                    i == 0
                                        ? Icons.remove
                                        : i == 1
                                        ? Icons.filter_none
                                        : Icons.close,
                                    size: i == 1 ? 13 : 16,
                                    color: ink,
                                  ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: ValueKey('chrome-${platform.name}'),
      decoration: BoxDecoration(
        color: dark
            ? const Color(0xf6303032)
            : mac
            ? const Color(0xf4f3f2f2)
            : win
            ? const Color(0xf1f2f4f8)
            : const Color(0xfff6f5f4),
        border: Border(
          bottom: BorderSide(color: ink.withValues(alpha: .19), width: .8),
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (!win) Center(child: title),
          Row(
            children: [
              SizedBox(width: mac ? 10 : 12),
              if (win) ...[
                Image.asset('assets/images/logo.png', height: 16),
                const SizedBox(width: 8),
                title,
              ],
              if (!mac) const Spacer(),
              for (final i in (mac ? const [2, 0, 1] : const [0, 1, 2]))
                control(i),
              if (!win && !mac) const SizedBox(width: 7),
            ],
          ),
        ],
      ),
    );
  }
}

/// A soft-focus painted wallpaper; only the background is blurred.
class _Wallpaper extends CustomPainter {
  const _Wallpaper(this.dark);
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xff162a46), Color(0xff495575), Color(0xff8e5d68)]
              : const [Color(0xff90b5c2), Color(0xffebcec1), Color(0xffffdbad)],
        ).createShader(Offset.zero & size),
    );
    final sun = Offset(w * .78, h * .30);
    canvas.drawCircle(
      sun,
      w * .61,
      Paint()
        ..shader = RadialGradient(
          colors: dark
              ? const [Color(0x88ce8f9e), Color(0x00875660)]
              : const [Color(0xfffee9c4), Color(0x00ffe3ce)],
        ).createShader(Rect.fromCircle(center: sun, radius: w * .61)),
    );
    canvas.drawCircle(
      sun,
      h * .086,
      Paint()
        ..color = dark ? const Color(0xffdacbd1) : const Color(0xfffff6da)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    final palette = dark
        ? const [0xff59506c, 0xff414765, 0xff28384d, 0xff172c3f, 0xff101f2e]
        : const [0xffbc9898, 0xff927f8a, 0xff55647a, 0xff355368, 0xff1f3e50];
    for (int k = 0; k < 5; k++) {
      final path = Path()..moveTo(-42, h + 42);
      for (double x = -42; x <= w + 45; x += 3) {
        final u = x / w;
        final wave =
            .11 * math.sin(5.3 * u + k * 1.5) +
            .043 * math.cos(10 * u + 2 * k) +
            .012 * math.sin(34 * u + k);
        path.lineTo(x, h * (.46 + .106 * k + wave));
      }
      path.lineTo(w + 45, h + 42);
      canvas.drawPath(
        path,
        Paint()
          ..color = Color(palette[k])
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 9 - k * .85),
      );
    }
  }

  @override
  bool shouldRepaint(_Wallpaper oldDelegate) => oldDelegate.dark != dark;
}
