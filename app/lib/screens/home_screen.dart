import 'dart:math' as math;
import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:provider/provider.dart';

import '../model/terminal_model.dart';
import '../model/settings.dart';
import '../services/app_update.dart';
import '../services/link_quality.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/glass.dart';
import '../ui/theme.dart';
import 'calls_screen.dart';
import 'status_ui.dart';
import 'connection_ui.dart';
import 'contacts_screen.dart';
import 'messages_screen.dart';
import 'settings_screen.dart';
import 'talkgroups_screen.dart';
import 'update_ui.dart';

/// App shell: five tabs. iOS uses the Cupertino tab bar (translucent, SF-style
/// glyphs), Android the Material navigation bar.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.initialTab = 0});
  final int initialTab;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  DateTime? _deniedSeen;
  DateTime? _clearedSeen;
  late int _tab = widget.initialTab;
  final _calls = GlobalKey<CallsScreenState>();
  final _contacts = GlobalKey<ContactsScreenState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _firstStart());
    _lifecycle = AppLifecycleListener(onResume: () => _remindUpdate());
  }

  late final AppLifecycleListener _lifecycle;
  bool _reminding = false;

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _firstStart() async {
    if (Settings.firstStartPrompts) {
      await _askLanguage();
      await _askKeyService();
    }
    await _remindUpdate(appStart: true);
  }

  /// Android: a newer release is out. Checked at every app start, and at
  /// most every 12 hours when the app comes back from the background.
  Future<void> _remindUpdate({bool appStart = false}) async {
    if (!AppUpdater.supported || _reminding) return;
    _reminding = true;
    try {
      final r = await AppUpdater.instance.due(appStart: appStart);
      if (r != null && mounted) await remindUpdate(context, r);
    } finally {
      _reminding = false;
    }
  }

  /// First start: choose the language. Both languages are on the sheet, as
  /// the app does not know yet which one the user reads.
  Future<void> _askLanguage() async {
    final m = context.read<TerminalModel>();
    if (m.settings.language != null) return;
    final picked = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Language · Sprache'),
        content: const Text('You can change this later under Settings › Display.\n\n'
            'Das lässt sich später unter Einstellungen › Anzeige ändern.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'en'), child: const Text('English')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'de'), child: const Text('Deutsch')),
        ],
      ),
    );
    await m.setLanguage(picked ?? 'system');
  }

  /// PoC radio, first start: the PTT key and the knob only work with the
  /// screen locked once the key service is on in the Accessibility settings.
  /// Android does not let an app switch it on, so ask and open that page.
  Future<void> _askKeyService() async {
    if (!PocPtt.supported || !mounted) return;
    final s = context.read<TerminalModel>().settings;
    var enabled = false;
    try {
      if (!await PocPtt.keyServiceAvailable()) return;
      enabled = await PocPtt.keyServiceEnabled();
    } catch (_) {}
    if (!mounted || !s.shouldAskKeyService(enabled: enabled)) return;
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Tx('Keys in the background'),
        content: const Tx('So that the PTT key and the knob also work with the screen locked or the app in the background, '
            'switch on "TETRA Terminal PTT key" in the Accessibility settings. Android only lets you do this yourself.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Tx('Later')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Tx('Open settings')),
        ],
      ),
    );
    s.keyServiceAsked = true;
    await s.save();
    if (open == true) await PocPtt.openKeyServiceSettings();
  }

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final toast = m.toast;
    if (toast != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(toast)));
        m.clearToast();
      });
    }
    // An incoming private call always surfaces the Calls tab, and the app
    // stays there once it is answered.
    final ringing = m.privateCall?.incoming == true && m.privateCall?.state == 'ringing';
    if (ringing) _tab = 1;
    final tab = _tab;
    // A refused PTT shows in the Radio tab's status card; on any other tab
    // the bar at the bottom still tells it.
    final denied = m.pttDenied;
    if (denied != null && denied.at != _deniedSeen) {
      _deniedSeen = denied.at;
      if (tab != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('PTT denied: {0}', [denied.text]))));
        });
      }
    }
    // SOS ended from the server: same, the status card shows it big.
    final cleared = m.sosClearedAt;
    if (cleared != null && cleared != _clearedSeen) {
      _clearedSeen = cleared;
      if (tab != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('SOS ended by the dispatcher'))));
        });
      }
    }
    final unread = m.unreadMessages();

    final items = [
      (pick(context, Icons.cell_tower, CupertinoIcons.antenna_radiowaves_left_right), 'Radio'),
      (pick(context, Icons.call_outlined, CupertinoIcons.phone), 'Calls'),
      (pick(context, Icons.person_outline, CupertinoIcons.person_crop_circle), 'Contacts'),
      (pick(context, Icons.chat_bubble_outline, CupertinoIcons.chat_bubble_2), 'Messages'),
      (pick(context, Icons.settings_outlined, CupertinoIcons.gear), 'Settings'),
    ];
    const filled = [CupertinoIcons.antenna_radiowaves_left_right, CupertinoIcons.phone_fill, CupertinoIcons.person_crop_circle_fill, CupertinoIcons.chat_bubble_2_fill, CupertinoIcons.gear_solid];
    void select(int i) {
      Haptics.select();
      setState(() => _tab = i);
    }

    // Android: Back on the main screen does not close the app (a radio has to
    // stay reachable); it only leaves the screen. "Quit app" is in the menu of
    // the Online pill.
    final keepRunning = defaultTargetPlatform == TargetPlatform.android;
    return PopScope(
      canPop: !keepRunning,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !keepRunning) return;
        if (!await m.callAlert.toBackground()) await SystemNavigator.pop();
      },
      child: Scaffold(
      // iOS: content runs beneath the floating glass tab bar.
      extendBody: isApple(context),
      body: Column(children: [
        // SOS held but not on yet: the bar already runs, so the key shows it does something.
        if (m.sosActive) const SosBanner() else if (m.sosHoldSince != null) SosArmingBar(since: m.sosHoldSince!),
        Expanded(
          // The insets the Scaffold gives its body (the tab bar's height on
          // iOS) have to reach the pages: take them from inside the body.
          child: Builder(builder: (context) => MediaQuery.removePadding(
            context: context,
            removeTop: m.sosActive || m.sosHoldSince != null,
            child: IndexedStack(index: tab, children: [
        TalkgroupsScreen(
          onManageGroups: () {
            setState(() => _tab = 2);
            _contacts.currentState?.showGroups();
          },
          onCall: (issi) {
            setState(() => _tab = 1);
            _calls.currentState?.openKeypad(issi);
          },
        ),
        CallsScreen(key: _calls),
        ContactsScreen(key: _contacts, onCall: (issi) {
          setState(() => _tab = 1);
          _calls.currentState?.openKeypad(issi);
        }),
        const MessagesScreen(),
        const SettingsScreen(),
            ]),
          )),
        ),
      ]),
      bottomNavigationBar: isApple(context)
          ? GlassTabBar(
              index: tab,
              onTap: select,
              badges: {if (unread > 0) 3: unread},
              items: [for (final (i, it) in items.indexed) (it.$1, filled[i], it.$2)],
            )
          // The tab labels are sized to the width of a tab below, so the system
          // font size must not enlarge them again (they wrapped on a PDC680).
          : MediaQuery.withNoTextScaling(child: NavigationBarTheme(
              // Labels on one line: the font follows the width of a tab, so the
              // longer words of other languages fit on a small radio screen too.
              data: NavigationBarThemeData(
                labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
                      fontSize: (MediaQuery.sizeOf(context).width / 5 / 6.6).clamp(9.0, 12.0),
                      letterSpacing: 0,
                      overflow: TextOverflow.clip,
                      fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
                    )),
              ),
              child: NavigationBar(
                // Lower than the Material default (80), lower still on small screens.
                height: MediaQuery.sizeOf(context).height < TabPage.compactHeight ? 54 : 64,
                selectedIndex: tab,
                onDestinationSelected: select,
                destinations: [
                  for (final (i, it) in items.indexed)
                    NavigationDestination(icon: Badge(isLabelVisible: i == 3 && unread > 0, label: Text('$unread'), child: Icon(it.$1)), label: tr(it.$2)),
                ],
              ),
            )),
      ),
    );
  }
}

/// Connection pill: state and, while online, the connection quality as bars.
/// Tap: connect when offline, otherwise the connection sheet (figures,
/// Disconnect, on Android Quit app).
class LinkPill extends StatelessWidget {
  const LinkPill({super.key});

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final (label, color) = switch (m.link) {
      LinkState.online => (tr('Online'), Tokens.online),
      LinkState.connecting => (tr('Connecting'), Tokens.connecting),
      LinkState.offline => (tr('Offline'), Theme.of(context).colorScheme.outline),
    };
    final scheme = Theme.of(context).colorScheme;
    final level = m.qualityLevel;
    // A poor connection is named; otherwise the bars say it next to "Online".
    final poor = level != null && level <= 1;
    return Semantics(
      button: true,
      label: '${level == null ? label : '$label, ${tr('Connection: {0}', [tr(LinkQuality.word(level))])}'}. ${tr(m.link == LinkState.offline ? 'Tap to connect' : 'Tap for the connection details')}',
      child: GestureDetector(
        onTap: () async {
          final android = defaultTargetPlatform == TargetPlatform.android;
          Future<void> connect() async {
            if (!m.settings.isConfigured) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Tx('Fill in server, username and ISSI in Settings first')));
            } else {
              await m.connect();
            }
          }

          if (m.link != LinkState.offline) {
            await showConnectionSheet(context);
          } else if (android) {
            final go = await showActions<String>(context, title: 'Offline', actions: const [
              SheetAction('Connect', 'connect'),
              SheetAction('Quit app', 'quit', destructive: true),
            ]);
            if (!context.mounted) return;
            if (go == 'connect') await connect();
            if (go == 'quit') await m.quitApp();
          } else {
            await connect();
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(999)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (level != null) ...[
              SignalBars(level),
              const SizedBox(width: 7),
            ] else ...[
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
            ],
            Text(poor ? tr(LinkQuality.word(level)) : label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: poor ? Tokens.talk : null)),
          ]),
        ),
      ),
    );
  }
}

/// Seconds since [since] as m:ss, ticking once a second.
class Elapsed extends StatefulWidget {
  const Elapsed(this.since, {super.key, this.style});
  final DateTime since;
  final TextStyle? style;
  @override
  State<Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<Elapsed> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.since);
    final s = d.inSeconds.clamp(0, 359999);
    return Text('${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
        style: (widget.style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]));
  }
}

/// The selected group and who is on air: the one thing a radio user looks at.
class NowCard extends StatelessWidget {
  const NowCard({super.key, this.picker = false});

  /// Shows the scan state and a chevron: the card opens the group menu.
  final bool picker;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // The group the radio is on: with scan this can be another one than the
    // selected group, while its call runs and for the hold time after it.
    final active = m.activeGssi;
    final tg = m.settings.talkgroups.where((t) => t.gssi == active).firstOrNull;
    final selected = m.settings.talkgroups.where((t) => t.gssi == m.selectedGssi).firstOrNull;
    final scanned = active != null && active != m.selectedGssi;
    final heard = m.heard;
    final emergency = heard?.emergency == true;

    final (Color bg, Color fg, String status, DateTime? since, IconData icon) = switch (()) {
      _ when m.sosActive => (
          Tokens.emergency,
          Colors.white,
          tr(m.transmitting ? 'SOS · You are talking' : 'SOS · waiting for the channel'),
          m.transmitting ? m.myTxSince : null,
          CupertinoIcons.exclamationmark_triangle_fill,
        ),
      _ when m.transmitting => (Tokens.talk, Colors.white, tr('You are talking'), m.myTxSince, CupertinoIcons.mic_fill),
      _ when heard != null => (
          emergency ? Tokens.emergency : scheme.primary,
          Colors.white,
          '${emergency ? '${tr('EMERGENCY')} · ' : ''}${m.nameOf(heard.talker, sentName: heard.talkerName)}${m.nameOf(heard.talker, sentName: heard.talkerName) != 'ISSI ${heard.talker}' ? ' · ${heard.talker}' : ''}',
          heard.since,
          CupertinoIcons.waveform,
        ),
      _ when m.replaying != null => (
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
          tr('Replay · {0}', [m.nameOf(m.replaying!.talker, sentName: m.replaying!.talkerName)]),
          null,
          CupertinoIcons.arrow_counterclockwise,
        ),
      _ => (scheme.surfaceContainerLow, scheme.onSurface, tr(m.link == LinkState.online ? 'Channel free' : 'Not connected'), null, CupertinoIcons.circle),
    };
    final compact = MediaQuery.sizeOf(context).height < TabPage.compactHeight;

    Widget card = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      margin: const EdgeInsets.symmetric(horizontal: Tokens.gutter),
      padding: compact ? const EdgeInsets.fromLTRB(16, 10, 16, 10) : const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(Tokens.radiusLarge)),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: fg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                tg?.name ?? (active != null ? 'TG $active' : tr('No talkgroup selected')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.headlineSmall?.copyWith(color: fg, fontWeight: FontWeight.w700, letterSpacing: -.3),
              ),
            ),
            if (picker) ...[
              const SizedBox(width: 10),
              // Scan on shows at a glance while the channel is free: a green
              // tinted capsule. On the coloured card (someone talks) it stays
              // white on the card's colour; off is grey.
              // Not flexible: a flexible chip would take half of the row from
              // the name even though it is short.
              Builder(builder: (context) {
                final on = m.settings.scanMode;
                final green = on && bg == scheme.surfaceContainerLow;
                return Container(
                  key: ValueKey(green ? 'scan-chip-on' : 'scan-chip'),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(color: green ? Tokens.online.withValues(alpha: .2) : fg.withValues(alpha: on ? .16 : .08), borderRadius: BorderRadius.circular(11)),
                  // Always the same word, so the capsule keeps its width: on is
                  // green (white on a coloured card), off is grey.
                  child: Text('Scan',
                      semanticsLabel: on ? 'Scan' : tr('Scan off'),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      softWrap: false,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: green ? Tokens.online : fg.withValues(alpha: on ? 1 : .7))),
                );
              }),
              const SizedBox(width: 6),
              Icon(CupertinoIcons.chevron_down, size: 16, color: fg.withValues(alpha: .75)),
            ],
          ]),
          if (scanned)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(tr('Scan · selected: {0}', [selected?.name ?? 'TG ${m.selectedGssi}']), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: fg.withValues(alpha: .75))),
            ),
          if (tg != null && tg.otherNetwork)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(m.networkName(tg.mcc, tg.mnc), style: text.bodySmall?.copyWith(color: fg.withValues(alpha: .75))),
            ),
          SizedBox(height: compact ? 6 : 12),
          Row(children: [
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                heard != null && heard.gssi != active ? tr('{0} on {1}', [status, m.settings.talkgroups.where((t) => t.gssi == heard.gssi).firstOrNull?.name ?? 'TG ${heard.gssi}']) : status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w600),
              ),
            ),
            if (since != null) Elapsed(since, style: text.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
            // The group number sits here while nothing happens, so the name
            // above has the whole line. Hidden while receiving or sending,
            // and on a very narrow screen.
            if (tg != null && bg == scheme.surfaceContainerLow && MediaQuery.sizeOf(context).width >= 300)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text('TG ${tg.gssi}', key: const ValueKey('now-tg'), style: text.labelLarge?.copyWith(color: fg.withValues(alpha: .75), fontFeatures: const [FontFeature.tabularFigures()])),
              ),
          ]),
        ]),
      ),
    );
    // SOS ended from the server: said big over the card for a few seconds.
    if (m.sosClearedAt != null && !m.sosActive) {
      return Stack(children: [
        card,
        Positioned.fill(
          child: Semantics(
            liveRegion: true,
            child: Container(
              key: const ValueKey('sos-cleared'),
              margin: const EdgeInsets.symmetric(horizontal: Tokens.gutter),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFA1C1C1E),
                borderRadius: BorderRadius.circular(Tokens.radiusLarge),
                border: Border.all(color: Tokens.emergency, width: 2),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(CupertinoIcons.exclamationmark_triangle_fill, size: 18, color: Tokens.emergency),
                    const SizedBox(width: 6),
                    Text(tr('SOS ended'), style: text.titleSmall?.copyWith(color: Tokens.emergency, fontWeight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: 2),
                  Text(tr('Ended by the dispatcher'), style: text.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
                  Text(tr('You are no longer transmitting'), style: text.titleSmall?.copyWith(color: Colors.white70)),
                ]),
              ),
            ),
          ),
        ),
      ]);
    }
    final d = m.pttDenied;
    // A status that came in: said over the card for a few seconds (a refused PTT goes first).
    if (d == null && m.statusShown != null) return Stack(children: [card, const Positioned.fill(child: StatusOverlay())]);
    if (d == null) return card;
    // PTT refused: for a few seconds the card names who holds the floor
    // (callsign big, ISSI small), or the reason when it was not a busy group.
    final who = d.talker != null ? m.nameOf(d.talker!) : null;
    final issi = who != null && who != 'ISSI ${d.talker}' ? '${d.talker}' : null;
    return Stack(children: [
      card,
      Positioned.fill(
        child: Semantics(
          liveRegion: true,
          child: Container(
            key: const ValueKey('ptt-denied'),
            margin: const EdgeInsets.symmetric(horizontal: Tokens.gutter),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFA1C1C1E),
              borderRadius: BorderRadius.circular(Tokens.radiusLarge),
              border: Border.all(color: Tokens.talk, width: 2),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(CupertinoIcons.hand_raised_fill, size: 18, color: Tokens.talk),
                  const SizedBox(width: 6),
                  Text(tr(who != null ? 'PTT denied · talker active' : 'PTT denied'), style: text.titleSmall?.copyWith(color: Tokens.talk, fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 2),
                Text(who ?? d.text,
                    style: (who != null ? text.displaySmall : text.titleLarge)?.copyWith(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: who != null ? -.5 : 0)),
                if (issi != null) Text(issi, style: text.titleSmall?.copyWith(color: Colors.white70, fontFeatures: const [FontFeature.tabularFigures()])),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Hold to talk. Feedback on touch-down (scale + colour), haptic on grant.
/// The SOS button needs a long press so it is never sent by accident.
class PttButton extends StatefulWidget {
  const PttButton({super.key, this.compact = false});
  final bool compact;
  @override
  State<PttButton> createState() => _PttButtonState();
}

class _PttButtonState extends State<PttButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final online = m.link == LinkState.online;
    // Listen-only or refused group (server group access): no PTT, SOS still works.
    final listenOnly = online && m.privateCall == null && !m.mayTalkOnSelected;
    final enabled = online && !listenOnly;
    final tx = m.transmitting;
    final small = widget.compact || MediaQuery.sizeOf(context).height < TabPage.compactHeight;
    // Hardware PTT only: a slim row, the screen belongs to the content.
    final slim = !m.showSoftPtt;
    // Never wider than the room between the two side buttons (2.4" screens).
    final size = math.min(small ? 96.0 : 132.0, MediaQuery.sizeOf(context).width - 2 * 64 - 2 * Tokens.gutter - 12).clamp(48.0, 132.0);
    final color = !enabled ? scheme.surfaceContainerHigh : (tx ? Tokens.talk : scheme.primary);

    final toggle = m.settings.pttToggle;
    final apple = isApple(context);

    void up() {
      if (!_down) return;
      setState(() => _down = false);
      if (toggle) return;
      Haptics.release();
      m.pttUp();
    }

    return Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.center, children: [
      SizedBox(width: slim ? 44 : 64, child: m.settings.showSpeakerButton ? SpeakerButton(slim: slim || !apple, size: slim ? 40 : 56) : null),
      const Spacer(),
      // Hardware PTT only (Android setting): no button, the status card shows who talks.
      if (m.showSoftPtt)
      Semantics(
        button: true,
        label: toggle
            ? tr(tx || m.pttLatched ? 'Talking. Tap to stop' : 'Push to talk. Tap to start talking')
            : tr(tx ? 'Talking. Release to stop' : 'Push to talk. Hold to talk'),
        enabled: enabled,
        child: Listener(
          onPointerDown: enabled
              ? (_) {
                  setState(() => _down = true);
                  if (toggle) {
                    final stopping = tx || m.pttLatched;
                    stopping ? Haptics.release() : Haptics.press();
                    m.togglePtt();
                  } else {
                    Haptics.press();
                    m.pttDown();
                  }
                }
              : null,
          onPointerUp: enabled ? (_) => up() : null,
          onPointerCancel: enabled ? (_) => up() : null,
          child: AnimatedScale(
            scale: _down ? .95 : 1,
            duration: const Duration(milliseconds: 90),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                boxShadow: [
                  BoxShadow(color: (tx ? Tokens.talk : Colors.black).withValues(alpha: tx ? .40 : (apple ? .10 : .08)), blurRadius: tx ? 28 : 16, spreadRadius: tx ? 4 : 0, offset: const Offset(0, 6)),
                ],
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.all(6),
              child: FittedBox(fit: BoxFit.scaleDown, child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(tx ? CupertinoIcons.mic_fill : (listenOnly ? CupertinoIcons.speaker_2 : CupertinoIcons.mic), size: small ? 30 : 38, color: enabled ? Colors.white : scheme.outline),
                const SizedBox(height: 4),
                Text(tr(tx ? 'TALK' : (listenOnly ? 'LISTEN' : 'PTT')),
                    style: TextStyle(fontSize: small ? 15 : 17, fontWeight: FontWeight.w700, letterSpacing: 1.2, color: enabled ? Colors.white : scheme.outline)),
              ])),
            ),
          ),
        ),
      ),
      const Spacer(),
      SizedBox(width: slim ? 44 : 64, child: m.settings.showSosButton || m.sosActive ? SosButton(size: slim ? 40 : 56) : null),
    ]);
  }
}

/// The round buttons float above the content: a soft shadow sets them apart.
const _floatShadow = [BoxShadow(color: Color(0x24000000), blurRadius: 10, offset: Offset(0, 3))];

/// Loudspeaker / earpiece (phone mode). A headset or Bluetooth device always
/// wins; the choice is saved.
class SpeakerButton extends StatelessWidget {
  const SpeakerButton({super.key, this.slim = false, this.size = 56});

  /// Without the caption (floating over content on Android).
  final bool slim;
  final double size;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final on = m.settings.speakerOut;
    return Semantics(
      button: true,
      toggled: on,
      label: tr(on ? 'Loudspeaker on. Tap for earpiece' : 'Earpiece. Tap for loudspeaker'),
      child: Tooltip(
        message: tr(on ? 'Loudspeaker' : 'Earpiece'),
        child: GestureDetector(
          onTap: () {
            Haptics.select();
            m.setSpeakerOut(!on);
          },
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: size,
              height: size,
              decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.primaryContainer : scheme.surfaceContainerHigh, boxShadow: _floatShadow),
              alignment: Alignment.center,
              child: Icon(on ? CupertinoIcons.speaker_3_fill : CupertinoIcons.phone_fill, size: size < 56 ? 18 : 24, color: on ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
            ),
            if (!slim) ...[
              const SizedBox(height: 4),
              Text(tr(on ? 'Speaker' : 'Earpiece'), style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// The round SOS button: held for two seconds it switches the emergency mode
/// on, and held again off. A ring fills while it is held; the radio's own SOS
/// key drives the same ring.
class SosButton extends StatelessWidget {
  const SosButton({super.key, this.size = 56});
  final double size;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final active = m.sosActive;
    final holding = m.sosHoldSince;
    return Semantics(
      button: true,
      toggled: active,
      label: tr(active ? 'SOS is active. Hold for {0} to end the emergency call' : 'SOS. Hold for {0} to start the emergency call', [secs(m.settings.sosPressMs)]),
      child: Listener(
        onPointerDown: (_) {
          Haptics.warn();
          m.sosKeyDown();
        },
        onPointerUp: (_) {
          // Let go too early: say how it works.
          if (m.sosHoldSince != null) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text(tr(active ? 'Hold SOS for {0} to end the emergency call' : 'Hold SOS for {0} to start the emergency call', [secs(m.settings.sosPressMs)]))));
          }
          m.sosKeyUp();
        },
        onPointerCancel: (_) => m.sosKeyUp(),
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(fit: StackFit.expand, children: [
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Tokens.emergency,
                border: active ? Border.all(color: Colors.white, width: 3) : null,
                boxShadow: _floatShadow,
              ),
              alignment: Alignment.center,
              child: Tx(active ? 'SOS ON' : 'SOS',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: active ? (size < 56 ? 9 : 11) : (size < 56 ? 12 : 15), letterSpacing: .5, height: 1)),
            ),
            if (holding != null)
              TweenAnimationBuilder<double>(
                key: ValueKey(holding),
                tween: Tween(begin: 0, end: 1),
                duration: context.read<TerminalModel>().sosHold,
                builder: (_, v, __) => CircularProgressIndicator(value: v, strokeWidth: 4, color: Colors.white, backgroundColor: Colors.white24),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Across the top of every tab while the SOS key or button is held and the
/// emergency call is not on yet: a bar that fills over the two seconds, so
/// the key visibly does something before SOS comes on. Let go and it is gone.
class SosArmingBar extends StatelessWidget {
  const SosArmingBar({super.key, required this.since});
  final DateTime since;

  @override
  Widget build(BuildContext context) {
    const fg = Colors.white;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('sos-arming'),
        width: double.infinity,
        color: const Color(0xFFB45309),
        padding: EdgeInsets.fromLTRB(Tokens.gutter, MediaQuery.paddingOf(context).top + 8, Tokens.gutter, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: fg, size: 22),
            const SizedBox(width: 10),
            Expanded(child: Tx('SOS starts: keep holding', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.w800))),
          ]),
          const SizedBox(height: 8),
          TweenAnimationBuilder<double>(
            key: ValueKey(since),
            tween: Tween(begin: 0, end: 1),
            duration: context.read<TerminalModel>().sosHold,
            builder: (_, v, __) => ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: v, minHeight: 8, color: fg, backgroundColor: Colors.white24),
            ),
          ),
          const SizedBox(height: 4),
          Tx('Let go to cancel', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg.withValues(alpha: .85), fontSize: 12)),
        ]),
      ),
    );
  }
}

/// The alarm across the top of every tab while the emergency mode is on:
/// red, blinking, with the group, the priority and the time it has been
/// running. Held for two seconds it ends the emergency call, like the SOS key.
class SosBanner extends StatefulWidget {
  const SosBanner({super.key});

  @override
  State<SosBanner> createState() => _SosBannerState();
}

class _SosBannerState extends State<SosBanner> with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(vsync: this, duration: const Duration(milliseconds: 700))..repeat(reverse: true);

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final g = m.settings.selectedGssi;
    final group = m.settings.talkgroups.where((t) => t.gssi == g).firstOrNull?.name ?? 'TG $g';
    final state = m.transmitting
        ? tr('Transmitting on {0} · P{1}', [group, m.settings.sosPriority])
        : tr(m.link == LinkState.online ? 'Waiting for the channel on {0}' : 'No connection: transmits as soon as the radio is online', [group]);
    final holding = m.sosHoldSince;
    const fg = Colors.white;
    return Semantics(
      liveRegion: true,
      label: tr('SOS ACTIVE'),
      child: Listener(
        onPointerDown: (_) => m.sosKeyDown(),
        onPointerUp: (_) => m.sosKeyUp(),
        onPointerCancel: (_) => m.sosKeyUp(),
        child: AnimatedBuilder(
          animation: _blink,
          builder: (context, child) => Container(
            key: const ValueKey('sos-banner'),
            width: double.infinity,
            color: Color.lerp(Tokens.emergency, const Color(0xFF7A000C), _blink.value),
            padding: EdgeInsets.fromLTRB(Tokens.gutter, MediaQuery.paddingOf(context).top + 8, Tokens.gutter, 10),
            child: child,
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: fg, size: 26),
              const SizedBox(width: 10),
              Expanded(child: Tx('SOS ACTIVE', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: fg, fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: 1))),
              if (m.sosSince != null) Elapsed(m.sosSince!, style: const TextStyle(color: fg, fontSize: 20, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
            ]),
            const SizedBox(height: 2),
            Text(state, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            if (holding != null)
              TweenAnimationBuilder<double>(
                key: ValueKey(holding),
                tween: Tween(begin: 0, end: 1),
                duration: context.read<TerminalModel>().sosHold,
                builder: (_, v, __) => LinearProgressIndicator(value: v, minHeight: 4, color: fg, backgroundColor: Colors.white24),
              )
            else
              Text(tr('Hold SOS (or this bar) for {0} to end', [secs(m.settings.sosPressMs)]), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg.withValues(alpha: .85), fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

/// Large-title page scaffold used by every tab: title, optional trailing
/// actions, then content.
class TabPage extends StatelessWidget {
  const TabPage({super.key, required this.title, this.subtitle, this.subtitleExtra, this.onTitleTap, this.actions = const [], required this.slivers, this.bottom, this.bottomHeight = 150, this.bottomFrosted = false});
  final String title;

  /// A small second line under the title. A page with one gets a single
  /// pinned header row on every screen size instead of the large title.
  final String? subtitle;
  final Widget? subtitleExtra;
  final VoidCallback? onTitleTap;
  final List<Widget> actions;
  final List<Widget> slivers;
  final Widget? bottom;

  /// Room the floating [bottom] takes, kept free below the last row.
  final double bottomHeight;

  /// A translucent, blurred bar behind [bottom] (Android, on-screen PTT).
  final bool bottomFrosted;

  /// Screens lower than this (logical pixels) get the compact layout.
  static const compactHeight = 700.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final apple = isApple(context);
    // Bottom inset: the floating tab bar (Scaffold.extendBody puts it in the padding).
    final barInset = MediaQuery.of(context).padding.bottom;
    final compact = MediaQuery.sizeOf(context).height < TabPage.compactHeight;
    final scroll = CustomScrollView(slivers: [
      if (subtitle != null)
        SliverAppBar(
          pinned: true,
          toolbarHeight: compact ? 56 : 64,
          titleSpacing: Tokens.gutter,
          backgroundColor: apple ? scheme.surface.withValues(alpha: .9) : null,
          title: GestureDetector(onTap: onTitleTap, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: compact ? 20 : 24, fontWeight: apple ? FontWeight.w700 : FontWeight.w500, height: 1.15)),
            if (subtitle!.isNotEmpty)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: scheme.onSurfaceVariant, height: 1.2))),
                if (subtitleExtra != null) subtitleExtra!,
              ]),
          ])),
          actions: [...actions, SizedBox(width: apple ? 12 : 8)],
        )
      else if (apple)
        CupertinoSliverNavigationBar(
          largeTitle: Text(tr(title)),
          backgroundColor: scheme.surface.withValues(alpha: .9),
          border: null,
          trailing: actions.isEmpty ? null : Row(mainAxisSize: MainAxisSize.min, children: actions),
        )
      else
        // A small screen (PoC radios) has no room for the large title: one pinned row.
        if (compact)
          SliverAppBar(pinned: true, toolbarHeight: 52, title: Text(tr(title)), actions: [...actions, const SizedBox(width: 8)])
        else
          SliverAppBar.large(title: Text(tr(title)), actions: [...actions, const SizedBox(width: 8)]),
      ...slivers,
      SliverToBoxAdapter(child: SizedBox(height: 16 + barInset + (bottom != null ? bottomHeight : 0))),
    ]);
    if (bottom == null) return scroll;
    // The PTT controls float above the content, which scrolls beneath them
    // (iOS: above the glass tab bar; Android: above the navigation bar).
    if (bottomFrosted && !apple) {
      return Stack(children: [
        Positioned.fill(child: scroll),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: ClipRect(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Container(
                padding: EdgeInsets.fromLTRB(Tokens.gutter, 10, Tokens.gutter, barInset + 10),
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: .62),
                  border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: .35), width: .5)),
                ),
                child: bottom!,
              ),
            ),
          ),
        ),
      ]);
    }
    return Stack(children: [
      Positioned.fill(child: scroll),
      Positioned(left: apple ? 20 : Tokens.gutter, right: apple ? 20 : Tokens.gutter, bottom: barInset + (apple ? 14 : 10), child: bottom!),
    ]);
  }
}
