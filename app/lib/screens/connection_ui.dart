import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../model/terminal_model.dart';
import '../services/link_quality.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/theme.dart';
import 'home_screen.dart' show TabPage;

/// Colour of a quality level: green from "good", amber for "fair", red below.
Color levelColor(int level) => level >= 3 ? Tokens.online : level == 2 ? Tokens.connecting : Tokens.talk;

/// Amber and red as text: darker on a light background so they stay readable.
Color _valueColor(BuildContext context, int level) {
  final light = Theme.of(context).brightness == Brightness.light;
  return switch (level) {
    2 => light ? const Color(0xFFA85F00) : Tokens.connecting,
    _ => light ? const Color(0xFFC62F35) : Tokens.talk,
  };
}

/// Four bars as on a radio; [level] 0 shows none lit.
class SignalBars extends StatelessWidget {
  const SignalBars(this.level, {super.key, this.height = 14});
  final int level;
  final double height;

  @override
  Widget build(BuildContext context) {
    final off = Theme.of(context).colorScheme.outline.withValues(alpha: .35);
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (var i = 0; i < 4; i++) ...[
        Container(
          width: height * .26,
          height: height * (.4 + .2 * i),
          decoration: BoxDecoration(color: i < level ? levelColor(level) : off, borderRadius: BorderRadius.circular(1.5)),
        ),
        if (i < 3) SizedBox(width: height * .13),
      ],
    ]);
  }
}

/// Radio screen: says that the connection is poor while it is, so missing
/// audio has an explanation. Opens the connection sheet.
class WeakConnectionBanner extends StatelessWidget {
  const WeakConnectionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final q = m.quality;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final dead = m.qualityLevel == 0;
    final ping = q.pingMs, jitter = q.pingJitterMs ?? 0;
    final detail = [
      if (ping != null) 'Ping $ping ms',
      if (jitter >= LinkQuality.unevenMs) tr('varies by {0} ms', [jitter]),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Tokens.gutter, 0, Tokens.gutter, 12),
      child: Semantics(
        button: true,
        liveRegion: true,
        child: GestureDetector(
          key: const ValueKey('weak-connection'),
          behavior: HitTestBehavior.opaque,
          onTap: () => showConnectionSheet(context),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            decoration: BoxDecoration(
              color: Tokens.connecting.withValues(alpha: .16),
              borderRadius: BorderRadius.circular(Tokens.radius),
              border: Border.all(color: Tokens.connecting.withValues(alpha: .5)),
            ),
            child: Row(children: [
              const Icon(CupertinoIcons.wifi_exclamationmark, color: Tokens.connecting, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(dead ? 'No answer from the server' : 'Weak internet connection'), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  Text(
                    [if (detail.isNotEmpty) '$detail.', tr('Audio may drop out.')].join(' '),
                    style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ]),
              ),
              Icon(CupertinoIcons.chevron_right, size: 16, color: scheme.outline),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The connection sheet: quality in figures, and below them, always in view,
/// Disconnect (and on Android Quit app).
Future<void> showConnectionSheet(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // The sheet draws its own handle, the same on both platforms.
    showDragHandle: false,
    backgroundColor: dark ? scheme.surfaceContainerLow : scheme.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
    clipBehavior: Clip.antiAlias,
    builder: (_) => const ConnectionSheet(),
  );
}

class ConnectionSheet extends StatefulWidget {
  const ConnectionSheet({super.key});

  @override
  State<ConnectionSheet> createState() => _ConnectionSheetState();
}

class _ConnectionSheetState extends State<ConnectionSheet> {
  late final TerminalModel _m = context.read<TerminalModel>();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _m.watchQuality(true);
    // The connected time counts up while the sheet is open.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _m.watchQuality(false);
    super.dispose();
  }

  Future<void> _disconnect() async {
    final go = await showActions<bool>(context,
        title: 'Disconnect from the server?', message: 'You will not hear calls until you connect again.', actions: const [SheetAction('Disconnect', true, destructive: true)]);
    if (go != true || !mounted) return;
    Navigator.pop(context);
    await _m.goOffline();
  }

  Future<void> _quit() async {
    final go = await showActions<bool>(context,
        title: 'Quit the app?', message: 'You will not hear calls until you open it again.', actions: const [SheetAction('Quit app', true, destructive: true)]);
    if (go != true || !mounted) return;
    Navigator.pop(context);
    await _m.quitApp();
  }

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    final small = size.height < TabPage.compactHeight;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = dark ? Color.alphaBlend(scheme.onSurface.withValues(alpha: .07), scheme.surfaceContainerLow) : Colors.white;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    final btnH = small ? 40.0 : 50.0;

    Widget card(Widget child) => Container(width: double.infinity, decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(Tokens.radius)), child: child);
    final div = Padding(padding: const EdgeInsets.only(left: 14), child: Divider(height: 1, thickness: 1, color: scheme.outline.withValues(alpha: .2)));

    /// [grade]: 4/3 plain, 2 amber, 1 red.
    Widget row(String title, String value, {String? hint, int grade = 4}) => Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: small ? 8 : 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(title), style: text.bodyLarge),
                if (hint != null && !small) Text(tr(hint), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ]),
            ),
            Text(value,
                style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600, color: grade >= 3 ? null : _valueColor(context, grade), fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        );

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: size.height * .92),
      child: ListenableBuilder(
        listenable: m.quality,
        builder: (context, _) {
          final q = m.quality;
          final online = m.link == LinkState.online;
          final level = m.qualityLevel;
          final ping = online ? q.pingMs : null, jitter = online ? q.pingJitterMs : null, late = online ? q.latePercent : null;
          final title = !online
              ? tr(m.link == LinkState.connecting ? 'Connecting' : 'Not connected')
              : level == null
                  ? tr('Measuring the connection')
                  : tr('Connection: {0}', [tr(LinkQuality.word(level))]);
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: EdgeInsets.fromLTRB(18, 10, 18, small ? 8 : 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Center(child: Container(width: 36, height: 5, decoration: BoxDecoration(color: scheme.outline.withValues(alpha: .4), borderRadius: BorderRadius.circular(3)))),
                SizedBox(height: small ? 10 : 16),
                Row(children: [
                  SignalBars(level ?? 0, height: small ? 20 : 26),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: (small ? text.titleMedium : text.titleLarge)?.copyWith(fontWeight: FontWeight.w700)),
                      Text([m.settings.active.displayName, if (ping != null) '$ping ms'].join(' · '),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                ]),
              ]),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Column(children: [
                  card(Padding(
                    padding: EdgeInsets.fromLTRB(14, small ? 8 : 12, 14, small ? 6 : 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('Ping, last minute').toUpperCase(), style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant, letterSpacing: .6)),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: small ? 64 : 104,
                        width: double.infinity,
                        child: CustomPaint(
                          painter: PingGraph(
                            online ? List.of(q.pings) : const [],
                            now: q.clock(),
                            color: levelColor(level ?? 3),
                            grid: scheme.outline.withValues(alpha: .25),
                            label: (text.labelSmall ?? const TextStyle(fontSize: 11)).copyWith(color: scheme.onSurfaceVariant, fontSize: 10, letterSpacing: 0, fontFeatures: const [FontFeature.tabularFigures()]),
                            nowLabel: tr('now'),
                          ),
                        ),
                      ),
                    ]),
                  )),
                  SizedBox(height: small ? 8 : 12),
                  card(Column(children: [
                    row('Connected for', connectedFor(online ? m.connectedSince : null, DateTime.now()), hint: 'Since the last connect'),
                    div,
                    row('Ping', ping == null ? '–' : '$ping ms',
                        hint: 'Time to the server and back', grade: ping == null || ping < LinkQuality.goodMs ? 4 : ping < LinkQuality.fairMs ? 2 : 1),
                    div,
                    row('Ping variation', jitter == null ? '–' : '$jitter ms',
                        hint: 'Difference from one ping to the next', grade: jitter == null || jitter < LinkQuality.unevenMs ? 4 : jitter < LinkQuality.roughMs ? 2 : 1),
                    div,
                    row('Reconnected', '${q.reconnects}×', hint: 'Since the app started'),
                  ])),
                  Padding(
                    padding: EdgeInsets.fromLTRB(14, small ? 8 : 14, 14, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(tr('Received speech').toUpperCase(), style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant, letterSpacing: .6)),
                    ),
                  ),
                  card(Column(children: [
                    row('Speech late', late == null ? '–' : '$late %', hint: 'Received in the last minute'),
                    div,
                    row('Drop-outs', '${q.stalls}', hint: 'Last 5 minutes'),
                  ])),
                  if (!small) Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
                    child: Text(tr('Also depends on the talker\'s connection, so it does not change the bars.'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                ]),
              ),
            ),
            // Always in view: never behind the scrolling figures.
            Padding(
              padding: EdgeInsets.fromLTRB(16, small ? 6 : 10, 16, (small ? 8 : 12) + MediaQuery.paddingOf(context).bottom),
              child: Row(children: [
                if (m.link != LinkState.offline)
                  Expanded(
                    child: SizedBox(
                      height: btnH,
                      child: FilledButton.icon(
                        key: const ValueKey('disconnect'),
                        onPressed: _disconnect,
                        style: FilledButton.styleFrom(backgroundColor: cardBg, foregroundColor: Tokens.talk, shape: shape, elevation: 0),
                        icon: const Icon(CupertinoIcons.link, size: 18),
                        label: Text(tr('Disconnect'), maxLines: 1, style: text.titleMedium?.copyWith(color: Tokens.talk, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ),
                if (m.link != LinkState.offline && android) const SizedBox(width: 10),
                if (android)
                  Expanded(
                    child: SizedBox(
                      height: btnH,
                      child: FilledButton.icon(
                        key: const ValueKey('quit'),
                        onPressed: _quit,
                        style: FilledButton.styleFrom(backgroundColor: Tokens.talk, foregroundColor: Colors.white, shape: shape, elevation: 0),
                        icon: const Icon(Icons.power_settings_new, size: 18),
                        label: Text(tr(small ? 'Quit' : 'Quit app'), maxLines: 1, style: text.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

/// The pings of the last minute over time: a ms scale on the left, a mark
/// every 10 seconds below. A ping without an answer breaks the line and
/// leaves a red mark at the top.
class PingGraph extends CustomPainter {
  PingGraph(this.pings, {required this.now, required this.color, required this.grid, required this.label, required this.nowLabel});
  final List<PingSample> pings;
  final DateTime now;
  final Color color, grid;
  final TextStyle label;
  final String nowLabel;

  static const window = 60;

  /// Top of the scale for the slowest ping shown: 200 ms or the next doubling.
  static int scaleTop(Iterable<PingSample> pings) {
    var worst = 0;
    for (final p in pings) {
      if ((p.ms ?? 0) > worst) worst = p.ms!;
    }
    var top = 200;
    while (top < worst) {
      top *= 2;
    }
    return top;
  }

  TextPainter _text(String s) => TextPainter(text: TextSpan(text: s, style: label), textDirection: TextDirection.ltr)..layout();

  @override
  void paint(Canvas canvas, Size s) {
    final shown = [for (final p in pings) if (now.difference(p.at).inSeconds <= window) p];
    final top = scaleTop(shown);
    final topLabel = _text('$top ms');
    final left = topLabel.width + 6, bottom = s.height - 16.0;
    const head = 6.0;
    double y(num ms) => bottom - ms / top * (bottom - head);
    double x(num secondsAgo) => s.width - secondsAgo / window * (s.width - left);
    final g = Paint()
      ..color = grid
      ..strokeWidth = 1;

    // ms scale: 0, half, top.
    for (final ms in [0, top ~/ 2, top]) {
      canvas.drawLine(Offset(left, y(ms)), Offset(s.width, y(ms)), g);
      final t = ms == top ? topLabel : _text('$ms');
      t.paint(canvas, Offset(left - 6 - t.width, y(ms) - t.height / 2));
    }
    // Time: a mark every 10 s, named at the ends and in the middle.
    for (var sec = 0; sec <= window; sec += 10) {
      canvas.drawLine(Offset(x(sec), bottom), Offset(x(sec), bottom + 4), g);
      if (sec % 30 != 0) continue;
      final t = _text(sec == 0 ? nowLabel : '-$sec s');
      final tx = sec == 0 ? s.width - t.width : sec == window ? left : x(sec) - t.width / 2;
      t.paint(canvas, Offset(tx, bottom + 5));
    }

    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final path = Path();
    var open = false;
    for (final p in shown) {
      final px = x(now.difference(p.at).inMilliseconds / 1000);
      final ms = p.ms;
      if (ms == null) {
        canvas.drawCircle(Offset(px, head), 2.5, Paint()..color = Tokens.talk);
        open = false;
        continue;
      }
      if (open) {
        path.lineTo(px, y(ms));
      } else {
        path.moveTo(px, y(ms));
      }
      // Every measurement shows as a point, a lone one too.
      canvas.drawCircle(Offset(px, y(ms)), 1.5, Paint()..color = color);
      open = true;
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(PingGraph old) => true;
}

/// How long the connection has been up: "–", "42 s", "5 min 03 s", "2 h 07 min".
String connectedFor(DateTime? since, DateTime now) {
  if (since == null) return '–';
  final d = now.difference(since);
  if (d.isNegative) return '0 s';
  final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  if (h > 0) return '$h h ${two(m)} min';
  if (d.inMinutes > 0) return '${d.inMinutes} min ${two(sec)} s';
  return '$sec s';
}
