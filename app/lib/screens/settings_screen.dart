import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../model/settings.dart';
import '../model/status.dart';
import '../model/terminal_model.dart';
import '../services/app_update.dart';
import '../services/call_alert.dart';
import '../services/version.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/level_meter.dart';
import '../ui/theme.dart';
import 'home_screen.dart';
import 'mic_test_page.dart';
import 'profile_sheet.dart';
import 'update_ui.dart';

/// Auto-stop of tap-to-talk (seconds; 0 = off).
const pttAutoStopChoices = {0: 'Off', 30: '30 s', 60: '1 min', 120: '2 min', 300: '5 min'};
bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Settings: the connections on top, everything else sorted into a few pages.
/// Changes take effect when a page is left; there is no Save button.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final s = m.settings;
    final scheme = Theme.of(context).colorScheme;
    String onOff(bool v) => tr(v ? 'on' : 'off');

    return TabPage(
      title: 'Settings',
      slivers: [
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Section(
              header: 'Connections',
              footer: m.lastError,
              children: [
                for (final p in s.profiles) ProfileRow(key: ValueKey(p.id), m: m, p: p),
                Tile(
                  title: 'Add connection',
                  leading: Icon(CupertinoIcons.add_circled_solid, color: scheme.primary),
                  onTap: () => editProfile(context, m, null),
                ),
                const Tile(title: 'Status', trailing: LinkPill()),
              ],
            ),
            Section(children: [
              MenuTile(
                icon: CupertinoIcons.antenna_radiowaves_left_right,
                color: const Color(0xFF1F8A70),
                title: 'Radio',
                summary: '${tr(s.pttToggle ? 'Toggle' : 'Hold to talk')} · P${s.defaultPriority} · ${tr('scan hold {0}', [s.scanHoldSeconds == 0 ? tr('off') : '${s.scanHoldSeconds} s'])}',
                page: const RadioSettings(),
              ),
              MenuTile(
                icon: CupertinoIcons.exclamationmark_triangle_fill,
                color: Tokens.emergency,
                title: 'SOS',
                summary: 'P${s.sosPriority} · ${SosSettings.groupName(s)}',
                page: const SosSettings(),
              ),
              MenuTile(
                icon: CupertinoIcons.phone_fill,
                color: const Color(0xFF34A853),
                title: 'Calls and background',
                summary: '${tr('Ringing {0}', [onOff(s.ringIncoming)])} · ${tr(isApple(context) ? 'Live Activity {0}' : 'live notification {0}', [onOff(s.liveActivity)])}',
                page: const CallSettings(),
              ),
              MenuTile(
                icon: CupertinoIcons.waveform,
                color: const Color(0xFFE5484D),
                title: 'Audio',
                summary: '${tr(s.micAuto ? 'Microphone automatic' : 'Microphone manual')} · ${tr('noise suppression {0}', [onOff(s.noiseSuppression)])}',
                page: const AudioSettings(),
              ),
              MenuTile(
                icon: CupertinoIcons.rectangle_on_rectangle_angled,
                color: const Color(0xFF5E5CE6),
                title: 'Display',
                summary: '${L.current == 'de' ? 'Deutsch' : 'English'} · ${tr(const {'system': 'Automatic', 'light': 'Light', 'dark': 'Dark'}[s.appearance] ?? 'Automatic')} · ${tr('buttons')}',
                page: const DisplaySettings(),
              ),
              if (_android)
                MenuTile(
                  icon: CupertinoIcons.dial_fill,
                  color: const Color(0xFFF2994A),
                  title: 'Keys and accessories',
                  summary: [
                    s.pocPttEnabled ? tr(PocProfile.nameOf(s.pocProfile)) : tr('Hardware PTT off'),
                    if (s.headsetEnabled) tr('Bluetooth headset'),
                  ].join(' · '),
                  page: const HardwareSettings(),
                ),
              MenuTile(
                icon: CupertinoIcons.location_fill,
                color: const Color(0xFF0A84FF),
                title: 'Location',
                summary: s.lipEnabled ? (s.lipDestination > 0 ? tr('Every {0} s to {1}', [s.lipIntervalSeconds, s.lipDestination]) : tr('Every {0} s', [s.lipIntervalSeconds])) : 'Off',
                page: const LocationSettings(),
              ),
              MenuTile(
                icon: CupertinoIcons.person_2_fill,
                color: const Color(0xFF8E8E93),
                title: 'Callsign database',
                summary: radioIdStatus(m),
                page: const DatabaseSettings(),
              ),
              if (AppUpdater.supported)
                ListenableBuilder(
                  listenable: AppUpdater.instance,
                  builder: (context, _) => MenuTile(
                    icon: CupertinoIcons.arrow_down_circle_fill,
                    color: const Color(0xFF34A853),
                    title: 'App update',
                    summary: updateSummary(AppUpdater.instance),
                    page: const UpdateSettings(),
                  ),
                ),
            ]),
            if (m.multiNetwork)
              Section(
                header: 'Linked networks',
                footer: 'This server links networks (Multi Network). Groups of other networks are set per talkgroup.',
                children: [
                  for (final n in m.networks)
                    Tile(
                      title: n.name,
                      subtitle: n.mni,
                      trailing: n.own ? null : Text(tr(n.up ? 'linked' : 'offline'), style: TextStyle(color: n.up ? Tokens.online : scheme.outline)),
                    ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Tokens.gutter, 16, Tokens.gutter, 8),
              child: DefaultTextStyle.merge(
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.outline, fontSize: 12, height: 1.5),
                child: Column(children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: Image.asset('assets/icon/app_icon_small.png', width: 48, height: 48, semanticLabel: 'TETRA Terminal'),
                  ),
                  const SizedBox(height: 8),
                  Text('TETRA Terminal v$appVersion · © 2026', style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  const Credit(role: 'Developers', name: 'sebastianmadl (OE4SXM)', github: 'sebastianmadl'),
                  const SizedBox(height: 8),
                  // Wrote the original app up to 1.3.0.
                  Credit(name: 'ysamouhos', github: 'ysamouhos', note: tr('up to version {0}', ['1.3.0'])),
                  const SizedBox(height: 6),
                  if (m.extensions.isNotEmpty) Text(tr('Server offers: {0}', [m.extensions.join(', ')]), style: const TextStyle(fontSize: 11)),
                  if (s.basestation && m.link != LinkState.offline)
                    Text(tr('Control channel: {0}', [m.controlOnline ? tr('connected') : m.controlError ?? tr('connecting')]), style: const TextStyle(fontSize: 11)),
                ]),
              ),
            ),
          ]),
        ),
      ],
    );
  }
}

/// A row of the settings menu: icon, title, what is set right now.
class MenuTile extends StatelessWidget {
  const MenuTile({super.key, required this.icon, required this.color, required this.title, required this.summary, required this.page});
  final IconData icon;
  final Color color;
  final String title;
  final String summary;
  final Widget page;

  @override
  Widget build(BuildContext context) {
    return Tile(
      title: title,
      subtitle: summary,
      leading: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(7)),
        child: Icon(icon, size: 18, color: Colors.white),
      ),
      trailing: isApple(context) ? null : Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurfaceVariant),
      onTap: () => Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => page)),
    );
  }
}

/// Frame of a settings page. When the page is left the settings are stored
/// and put to work; what the server has to know (see [_serverKey]) reconnects.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.title, required this.builder, this.inputs = false});
  final String title;
  final List<Widget> Function(BuildContext context, TerminalModel m, Settings s, void Function(VoidCallback) set) builder;

  /// The page sets hardware keys: they are set up again when it is left.
  final bool inputs;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String? _before;

  static String _serverKey(Settings s) => '${s.defaultPriority}/${s.allowPreemption}/${s.txBufferMs}/${s.lipEnabled}/${s.lipDestination}/${s.lipIntervalSeconds}';

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final s = m.settings;
    _before ??= _serverKey(s);
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) m.settingsEdited(reconnect: _serverKey(s) != _before, inputs: widget.inputs);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(tr(widget.title))),
        body: ListView(children: widget.builder(context, m, s, setState)),
      ),
    );
  }
}

class RadioSettings extends StatelessWidget {
  const RadioSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Radio',
        builder: (context, m, s, set) => [
          Section(header: 'Push to talk', children: [
            LabeledSegments<bool>(
              label: 'PTT button',
              items: const {false: 'Hold to talk', true: 'Toggle'},
              value: s.pttToggle,
              onChanged: m.setPttToggle,
            ),
            if (s.pttToggle)
              LabeledSegments<int>(
                label: 'Toggle mode stops after',
                items: pttAutoStopChoices,
                value: pttAutoStopChoices.containsKey(s.pttAutoStopSeconds) ? s.pttAutoStopSeconds : 60,
                onChanged: m.setPttAutoStop,
              ),
          ]),
          Section(header: 'Priority', footer: 'Changing the priority reconnects when you leave this page.', children: [
            SliderRow(
              title: 'Default priority',
              valueLabel: 'P${s.defaultPriority}',
              value: s.defaultPriority.toDouble(),
              min: 0,
              max: 11,
              divisions: 11,
              onChanged: (v) => set(() => s.defaultPriority = v.round()),
            ),
            SwitchRow(
                title: 'Allow pre-emption',
                subtitle: 'Calls of priority 12–15 may interrupt lower calls',
                value: s.allowPreemption,
                onChanged: (v) => set(() => s.allowPreemption = v)),
          ]),
          Section(
              header: 'Scan',
              footer: 'After a call on a scanned group the radio stays there this long, and PTT answers on that group. Which groups are scanned is set under Contacts › Groups.',
              children: [
                SliderRow(
                  title: 'Scan hold time',
                  valueLabel: s.scanHoldSeconds == 0 ? 'Off' : '${s.scanHoldSeconds} s',
                  value: s.scanHoldSeconds.toDouble(),
                  min: 0,
                  max: 60,
                  divisions: 12,
                  onChanged: (v) => set(() => s.scanHoldSeconds = v.round()),
                ),
              ]),
        ],
      );
}

/// SOS: where the emergency call goes, at which priority, and what starts it.
class SosSettings extends StatelessWidget {
  const SosSettings({super.key});

  static String groupName(Settings s) =>
      s.sosGssi == null ? tr('Selected talkgroup') : (s.talkgroups.where((t) => t.gssi == s.sosGssi).firstOrNull?.name ?? 'TG ${s.sosGssi}');

  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'SOS',
        inputs: true,
        builder: (context, m, s, set) => [
          Section(
              header: 'Emergency call',
              footer: tr(
                  'Hold the SOS button, or the SOS key of a radio, for {0}: the radio then transmits on the SOS talkgroup without a break until SOS is held for {0} again. '
                  'With an own SOS talkgroup the radio moves there for the emergency call, and back afterwards. '
                  'Priority 15 is the TETRA emergency call: the server lets it through everywhere and alerts the dispatchers. 12–14 only interrupt lower calls.',
                  [secs(s.sosPressMs)]),
              children: [
                Tile(
                  title: 'SOS talkgroup',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(SosSettings.groupName(s), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    Icon(Icons.arrow_drop_down, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ]),
                  onTap: () async {
                    final g = await showActions<int>(context, title: 'SOS talkgroup', actions: [
                      const SheetAction('Selected talkgroup', 0),
                      for (final t in s.talkgroups) SheetAction(t.name.isEmpty ? 'TG ${t.gssi}' : '${t.name} · ${t.gssi}', t.gssi),
                    ]);
                    if (g != null) set(() => s.sosGssi = g == 0 ? null : g);
                  },
                ),
                LabeledSegments<int>(
                  label: 'SOS priority',
                  items: {for (final p in Settings.sosPriorities) p: 'P$p'},
                  value: s.sosPriority,
                  onChanged: (v) => set(() => s.sosPriority = v),
                ),
              ]),
          Section(footer: 'How long the SOS button or key must be held to start and to end the emergency call', children: [
            SliderRow(
              title: 'Hold time',
              valueLabel: secs(s.sosPressMs),
              value: s.sosPressMs / 1000,
              min: 0.5,
              max: 5,
              divisions: 9,
              onChanged: (v) => set(() => s.sosPressMs = Settings.validSosPress((v * 1000).round())),
            ),
          ]),
          Section(header: 'Started by', footer: tr('With the button hidden, the alarm bar still shows while SOS is active, and holding it for {0} ends the emergency call.', [secs(s.sosPressMs)]), children: [
            SwitchRow(title: 'SOS button on the radio screen', value: s.showSosButton, onChanged: (v) => set(() => s.showSosButton = v)),
            if (defaultTargetPlatform == TargetPlatform.android)
              SwitchRow(
                title: 'SOS key of the radio',
                subtitle: !s.pocPttEnabled
                    ? 'Needs "Use hardware PTT and knob" under Keys and accessories'
                    : s.pocCustom
                        ? (s.pocSosKeyCode == 0 ? 'No key taught yet: Keys and accessories › SOS key: which one' : tr('Key code {0}', [s.pocSosKeyCode]))
                        : s.pocKeys.sosLong
                            ? 'The orange key on top: a long press starts the emergency call, and ends it again. The radio decides how long, the app gets the key only when it is let go'
                            : tr('The orange key on top: held for {0} it starts the emergency call, and ends it again', [secs(s.sosPressMs)]),
                value: s.sosKeyEnabled,
                onChanged: (v) => set(() => s.sosKeyEnabled = v),
              ),
          ]),
        ],
      );
}

class CallSettings extends StatelessWidget {
  const CallSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Calls and background',
        builder: (context, m, s, set) => [
          Section(header: 'Incoming private calls', children: [
            SwitchRow(
              title: 'Ring on incoming calls',
              subtitle: isApple(context)
                  ? 'On the iPhone call screen, also when locked, with Accept and Decline'
                  : 'Rings and opens full screen over the lock screen, with Answer and Decline',
              value: s.ringIncoming,
              onChanged: (v) async {
                if (v && _android) await Permission.notification.request();
                set(() => s.ringIncoming = v);
              },
            ),
            if (isApple(context) && s.ringIncoming)
              Tile(
                title: 'Ring tone',
                subtitle: CallAlert.bundledRingtones[s.ringtoneUri] ?? 'Ring tone of the iPhone',
                onTap: () async {
                  final found = await m.callAlert.ringtones();
                  if (!context.mounted) return;
                  final picked = await showActions<String>(context, title: 'Ring tone', actions: [
                    const SheetAction('Ring tone of the iPhone', ''),
                    for (final f in found) SheetAction(CallAlert.bundledRingtones[f]!, f),
                  ]);
                  if (picked == null) return;
                  set(() {
                    s.ringtoneUri = picked.isEmpty ? null : picked;
                    s.ringtoneName = CallAlert.bundledRingtones[picked];
                  });
                  unawaited(m.callAlert.preview(s.ringtoneUri));
                },
              ),
            if (!isApple(context) && s.ringIncoming)
              Tile(
                title: 'Ring tone',
                subtitle: s.ringtoneName ?? 'Ring tone of the phone',
                onTap: () async {
                  try {
                    final picked = await m.callAlert.pickRingtone(s.ringtoneUri);
                    if (picked == null) return;
                    set(() {
                      s.ringtoneUri = picked.uri;
                      s.ringtoneName = picked.title;
                    });
                  } on PlatformException catch (e) {
                    m.toast = tr(e.message ?? 'No ring tone picker on this device');
                    m.notifyListeners();
                  } on MissingPluginException {
                    // not on this platform
                  }
                },
              ),
          ]),
          Section(header: 'Messages', children: [
            SwitchRow(
              title: 'Notify on new messages',
              subtitle: 'Tone for a received text message (SDS), and a notification while the app is in the background',
              value: s.messageAlert,
              onChanged: (v) async {
                if (v && _android) await Permission.notification.request();
                if (v && !_android) await m.callAlert.messagePermission();
                set(() => s.messageAlert = v);
              },
            ),
            SwitchRow(
              title: 'Tones over the media channel',
              subtitle: 'Message, status and ring tones sound like the radio audio: at media volume and also in silent mode',
              value: s.alertsOverMedia,
              onChanged: (v) => set(() {
                s.alertsOverMedia = v;
                m.callAlert.toneRoute(media: v);
              }),
            ),
            // Only on a server with status messages (status-msg).
            if (m.extensions.contains(extStatusMsg))
              SwitchRow(
                title: 'Acknowledge statuses',
                subtitle: 'Answers a status sent to you with "acknowledged" (0xFE00)',
                value: s.statusAutoAck,
                onChanged: (v) => set(() => s.statusAutoAck = v),
              ),
          ]),
          Section(
            header: 'Background',
            footer: isApple(context)
                ? 'In the background the app keeps a silent audio stream open so calls still come in with the screen locked. Uses some battery.'
                : 'The live notification keeps the app running in the background, so calls still come in with the screen locked.',
            children: [
              if (isApple(context))
                SwitchRow(
                  title: 'Live Activity',
                  subtitle: 'Group, talker and time on the Lock Screen and in the Dynamic Island',
                  value: s.liveActivity,
                  onChanged: m.setLiveActivity,
                )
              else
                SwitchRow(
                  title: 'Live notification',
                  subtitle: 'Group, talker and time in the status bar and on the lock screen',
                  value: s.liveActivity,
                  onChanged: (v) async {
                    if (v && _android) await Permission.notification.request();
                    await m.setLiveActivity(v);
                  },
                ),
              SwitchRow(title: 'Run in the background', value: s.backgroundAudio, onChanged: (v) => set(() => s.backgroundAudio = v)),
            ],
          ),
        ],
      );
}

class AudioSettings extends StatelessWidget {
  const AudioSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Audio',
        builder: (context, m, s, set) => [
          Section(
            header: 'Microphone',
            footer:
                'Automatic brings your speech to the right level by itself, the trim shifts it a little. Manual uses the gain you set and nothing else. Check your level before you go on air, on a parrot group or with a second radio on the same talkgroup, so that you do not overdrive.',
            children: [
              LabeledSegments<bool>(
                label: 'Microphone level',
                items: const {true: 'Automatic', false: 'Manual'},
                value: s.micAuto,
                onChanged: (v) {
                  // The trim range of the automatic is narrower than the manual one.
                  set(() {
                    s.micAuto = v;
                    if (v) s.micGainDb = s.micGainDb.clamp(-12, 12);
                  });
                  m.audio.txAutoLevel = v;
                  m.audio.micGainDb = s.micGainDb;
                },
              ),
              SliderRow(
                title: s.micAuto ? 'Mic trim' : 'Mic gain',
                valueLabel: '${s.micGainDb >= 0 ? '+' : ''}${s.micGainDb.round()} dB',
                value: s.micGainDb.clamp(-12, s.micAuto ? 12 : 24).toDouble(),
                min: -12,
                max: s.micAuto ? 12 : 24,
                divisions: s.micAuto ? 24 : 36,
                onChanged: (v) {
                  set(() => s.micGainDb = v);
                  m.audio.micGainDb = v; // live: takes effect on the next transmission
                },
              ),
              SwitchRow(
                title: 'Noise suppression',
                subtitle: 'Turns down background noise in your transmissions',
                value: s.noiseSuppression,
                onChanged: (v) {
                  set(() => s.noiseSuppression = v);
                  m.audio.noiseSuppression = v; // from the next transmission
                },
              ),
            ],
          ),
          Section(header: 'Loudspeaker', children: [
            Tile(
              title: 'Receive audio',
              subtitle: 'Volume boost, level control, maximum level, test tone',
              trailing: isApple(context) ? null : Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurfaceVariant),
              onTap: () => Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => const RxAudioScreen())),
            ),
          ]),
          Section(
            header: 'Replay',
            footer: 'Keeps the last group transmissions you heard, to hear them again from the radio screen. The oldest is replaced by the next one. Kept in memory only, gone when the app is closed.',
            children: [
              SliderRow(
                title: 'Last transmissions',
                valueLabel: s.replayCount == 0 ? 'Off' : '${s.replayCount}',
                value: s.replayCount.toDouble(),
                min: 0,
                max: 10,
                divisions: 10,
                onChanged: (v) {
                  set(() => s.replayCount = v.round());
                  m.setReplayCount(v.round());
                },
              ),
            ],
          ),
          Section(
            header: 'Advanced',
            footer: 'A larger transmit buffer delays your speech but bridges gaps on a shaky connection. Changing it reconnects when you leave this page.',
            children: [
              SliderRow(
                title: 'Transmit buffer',
                valueLabel: '${s.txBufferMs} ms',
                value: s.txBufferMs.toDouble(),
                min: 180,
                max: 1020,
                divisions: 14,
                onChanged: (v) => set(() => s.txBufferMs = v.round()),
              ),
              SwitchRow(
                title: 'Record my transmissions',
                subtitle: isApple(context) ? 'Diagnostics: WAV files in Files › On My iPhone › TETRA Terminal' : 'Diagnostics: WAV files in the app folder',
                value: s.txCapture,
                onChanged: (v) {
                  set(() => s.txCapture = v);
                  m.audio.captureTx = v;
                },
              ),
            ],
          ),
        ],
      );
}

class DisplaySettings extends StatelessWidget {
  const DisplaySettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Display',
        builder: (context, m, s, set) => [
          Section(header: 'Language', children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Tokens.gutter, vertical: 10),
              child: SizedBox(
                width: double.infinity,
                child: Segments<String>(items: L.choices, value: s.language ?? 'system', onChanged: m.setLanguage),
              ),
            ),
          ]),
          Section(header: 'Appearance', children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Tokens.gutter, vertical: 10),
              child: SizedBox(
                width: double.infinity,
                child: Segments<String>(
                  items: const {'system': 'Automatic', 'light': 'Light', 'dark': 'Dark'},
                  value: s.appearance,
                  onChanged: m.setAppearance,
                ),
              ),
            ),
          ]),
          Section(header: 'Buttons on the radio screen', footer: 'Hide what you do not need, for example on a radio with its own PTT key.', children: [
            SwitchRow(title: 'PTT button', value: s.showPttButton, onChanged: (v) => set(() => s.showPttButton = v)),
            SwitchRow(title: 'SOS button', value: s.showSosButton, onChanged: (v) => set(() => s.showSosButton = v)),
            SwitchRow(
                title: 'Loudspeaker button',
                subtitle: 'Switches between loudspeaker and earpiece',
                value: s.showSpeakerButton,
                onChanged: (v) => set(() => s.showSpeakerButton = v)),
          ]),
        ],
      );
}

/// What the location updates deliver: the time of the last fix, why there is
/// none, or that they do not run (offline, or no ISSI to send to).
String lipFixStatus(BuildContext context, TerminalModel m) {
  final l = m.location;
  if (l.error != null) return tr(l.error!);
  if (!l.running) return tr(m.settings.lipDestination <= 0 ? 'no ISSI to send to' : 'not running (offline)');
  if (l.lastFixAt == null) return tr('waiting for a fix');
  return clockTime(l.lastFixAt!);
}

/// Time of day with seconds (09:18:12): the reports are a minute apart, so
/// the seconds tell which fix a report carried.
String clockTime(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

class LocationSettings extends StatelessWidget {
  const LocationSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Location',
        builder: (context, m, s, set) => [
          Section(header: 'Location reports (LIP)', footer: 'Sends your position to the ISSI below, for example a dispatcher.', children: [
            SwitchRow(title: 'Send location reports', value: s.lipEnabled, onChanged: (v) => set(() => s.lipEnabled = v)),
            if (s.lipEnabled) ...[
              FieldRow(label: 'Send to ISSI', initial: s.lipDestination == 0 ? '' : '${s.lipDestination}', number: true, onChanged: (v) => s.lipDestination = int.tryParse(v) ?? 0),
              FieldRow(label: 'Every (s)', initial: '${s.lipIntervalSeconds}', number: true, onChanged: (v) => s.lipIntervalSeconds = (int.tryParse(v) ?? 60).clamp(10, 3600)),
              SwitchRow(title: 'Also send on PTT', value: s.lipOnPtt, onChanged: (v) => set(() => s.lipOnPtt = v)),
              SwitchRow(title: 'Also send with a message', value: s.lipOnMessage, onChanged: (v) => set(() => s.lipOnMessage = v)),
            ],
          ]),
          if (s.lipEnabled)
            Section(header: 'Status', footer: m.location.onDeviceGps ? 'The position comes from the GPS receiver of this device.' : null, children: [
              Tile(title: 'Last fix', trailing: Text(lipFixStatus(context, m))),
              Tile(title: 'Last report sent', trailing: Text(m.location.lastSentAt == null ? tr('none yet') : clockTime(m.location.lastSentAt!))),
              Tile(title: 'Send position now', leading: Icon(CupertinoIcons.location_fill, color: Theme.of(context).colorScheme.primary), onTap: m.sendLocationNow),
            ]),
        ],
      );
}

class DatabaseSettings extends StatelessWidget {
  const DatabaseSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Callsign database',
        builder: (context, m, s, set) => [
          Section(
            footer: m.contacts.radioIdError ?? 'Callsigns for ISSIs from RadioID.net (DMR IDs, as used on ham TETRA networks). Your own contacts always come first.',
            children: [
              Tile(
                title: 'RadioID.net',
                subtitle: radioIdStatus(m),
                trailing: m.contacts.updating
                    ? const Padding(padding: EdgeInsets.only(right: 8), child: CupertinoActivityIndicator())
                    : TextButton(onPressed: m.contacts.updateRadioId, child: const Tx('Update now')),
              ),
              SwitchRow(title: 'Update weekly', subtitle: 'In the background, when the app starts', value: m.contacts.radioIdAuto, onChanged: m.contacts.setRadioIdAuto),
            ],
          ),
        ],
      );
}

String radioIdStatus(TerminalModel m) {
  final c = m.contacts;
  if (c.updating) return tr('Downloading…');
  if (c.radioIdCount == 0) return tr('Not loaded');
  final n = c.radioIdCount.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final t = c.radioIdUpdated;
  if (t == null) return '$n IDs';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '$n IDs · ${tr('updated')} ${t.day}${L.current == 'de' ? '.' : ''} ${tr(months[t.month - 1])}, ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

/// Android: hardware PTT key, knob and LED of PoC radios, Bluetooth PTT headset.
class HardwareSettings extends StatefulWidget {
  const HardwareSettings({super.key});
  @override
  State<HardwareSettings> createState() => _HardwareSettingsState();
}

class _HardwareSettingsState extends State<HardwareSettings> {
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'Keys and accessories',
        inputs: true,
        builder: (context, m, s, set) => [
          Section(
            header: 'Radio with keys (PoC devices)',
            footer: tr(
                'For Android radios with a hardware PTT key or a channel knob. Pick your device, or Custom to set the keys '
                'yourself: tap a key row and press the key to teach it. Some radios send a broadcast for PTT instead; '
                'enter its "down" action, the "up" action is derived. Automation apps can send '
                '{0} / {1}. On Hytera radios the status LED shows the state of the radio.',
                [PocPtt.ownDownAction, PocPtt.ownUpAction]),
            children: [
              SwitchRow(
                title: 'Use hardware PTT and knob',
                value: s.pocPttEnabled,
                onChanged: (v) => set(() => s.pocPttEnabled = v),
              ),
              if (s.pocPttEnabled) ...[
                Tile(
                  title: 'Device',
                  subtitle: s.pocCustom
                      ? 'Set the keys below'
                      : (PocProfile.byId(s.pocProfile)?.callApi ?? false)
                          ? bigPttSetupHint
                          : 'PTT key, knob and LED are set',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(tr(PocProfile.nameOf(s.pocProfile)), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    Icon(Icons.arrow_drop_down, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ]),
                  onTap: () async {
                    final id = await showActions<String>(context, title: 'Device', actions: [
                      for (final p in PocProfile.all) SheetAction(p.name, p.id),
                      const SheetAction('Custom', PocProfile.customId),
                    ]);
                    if (id != null && mounted) set(() => s.setPocProfile(id));
                  },
                ),
                if (!s.pocCustom && (PocProfile.byId(s.pocProfile)?.callApi ?? false)) ...[
                  FutureBuilder<HyteraState?>(
                    future: PocPtt.hyteraState(),
                    builder: (context, snap) => Tile(
                      key: const ValueKey('big-ptt'),
                      title: 'Big PTT',
                      subtitle: bigPttText(snap.data, waiting: snap.connectionState != ConnectionState.done),
                      onTap: () => setState(() {}),
                    ),
                  ),
                  Tile(
                    key: const ValueKey('mic-test'),
                    title: 'Microphone test',
                    subtitle: 'Tries every recording setup and shows the level each one gets',
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const MicTestPage())),
                  ),
                ],
                if (PocProfile.byId(s.pocProfile)?.knobIsVolume ?? false)
                  SwitchRow(
                    key: const ValueKey('knob-groups'),
                    title: 'Knob changes talkgroups',
                    subtitle: s.pocKeys.knobToggle != 0
                        ? 'Otherwise the knob starts on volume. The key above the PTT switches between volume and talkgroups at any time'
                        : 'Otherwise the knob stays on volume',
                    value: s.knobForGroups,
                    onChanged: (v) => set(() => s.knobForGroups = v),
                  ),
                if ((PocProfile.byId(s.pocProfile)?.knobIsVolume ?? false) && (s.knobForGroups || s.pocKeys.knobToggle != 0))
                  SwitchRow(
                    title: 'Beep instead of speech',
                    subtitle: 'When the knob switches: 1 beep = volume, 2 beeps = talkgroup',
                    value: s.knobModeBeeps,
                    onChanged: (v) => set(() => s.knobModeBeeps = v),
                  ),
                SwitchRow(
                  title: 'Status LED',
                  subtitle: 'Hytera radios: green flash online, steady green on receive, red on transmit, red blinking while connecting, orange for an incoming call or a refused PTT',
                  value: s.pocLed,
                  onChanged: (v) => set(() => s.pocLed = v),
                ),
                if (s.pocLed)
                  Tile(
                    key: const ValueKey('led-idle'),
                    title: 'Idle flash',
                    subtitle: _ledIdleLabel(s.pocLedIdleSeconds),
                    onTap: () async {
                      final v = await showActions<double>(context, title: 'Idle flash', actions: [
                        for (final c in Settings.ledIdleChoices) SheetAction(_ledIdleLabel(c), c),
                      ]);
                      if (v != null && mounted) set(() => s.pocLedIdleSeconds = v);
                    },
                  ),
                if (s.pocLed)
                  Tile(
                    title: 'LED test',
                    subtitle: 'The radio\'s own LED patterns, to see which blink by themselves',
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LedTestPage())),
                  ),
                if (s.pocCustom) ...[
                  Tile(
                    title: 'PTT key',
                    subtitle: _keyLabel(s.pocPttKeyCode),
                    onTap: () => _teachKey(m, 'PTT key', (c) => s.pocPttKeyCode = c),
                  ),
                  FieldRow(
                    label: 'PTT broadcast',
                    initial: s.pocPttDownAction,
                    hint: 'e.g. com.example.ptt.down',
                    keyboard: TextInputType.url,
                    onChanged: (v) => set(() => s.pocPttDownAction = v.trim()),
                  ),
                  if (s.pocPttDownAction.isNotEmpty) Tile(title: 'Release broadcast', subtitle: deriveUpAction(s.pocPttDownAction) ?? 'Needs "down" in the action'),
                  Tile(
                    title: 'Knob: next talkgroup',
                    subtitle: _keyLabel(s.knobNextKey),
                    onTap: () => _teachKey(m, 'Knob: next talkgroup', (c) => s.knobNextKey = c),
                  ),
                  Tile(
                    title: 'Knob: previous talkgroup',
                    subtitle: _keyLabel(s.knobPrevKey),
                    onTap: () => _teachKey(m, 'Knob: previous talkgroup', (c) => s.knobPrevKey = c),
                  ),
                ],
                SwitchRow(
                  title: 'SOS key',
                  subtitle: s.pocCustom
                      ? tr('Held for {0} it starts the emergency call, and ends it again', [secs(s.sosPressMs)])
                      : tr('The orange key on top: held for {0} it starts the emergency call, and ends it again', [secs(s.sosPressMs)]),
                  value: s.sosKeyEnabled,
                  onChanged: (v) => set(() => s.sosKeyEnabled = v),
                ),
                if (s.pocCustom && s.sosKeyEnabled)
                  Tile(
                    title: 'SOS key: which one',
                    subtitle: _keyLabel(s.pocSosKeyCode),
                    onTap: () => _teachKey(m, 'SOS key', (c) => s.pocSosKeyCode = c),
                  ),
                SwitchRow(
                  title: 'Announce talkgroup',
                  subtitle: 'Speaks the group name when you turn the knob, in the device language',
                  value: s.announceGroup,
                  onChanged: (v) => set(() => s.announceGroup = v),
                ),
                SwitchRow(
                  title: 'Wake screen and open the app on PTT',
                  value: s.pocPttWake,
                  onChanged: (v) => set(() => s.pocPttWake = v),
                ),
                FutureBuilder<List<bool>>(
                  future: Future.wait([PocPtt.keyServiceAvailable(), PocPtt.keyServiceEnabled()]),
                  builder: (context, snap) {
                    final available = snap.data?[0] ?? true, on = snap.data?[1] ?? false;
                    if (!available) {
                      return const Tile(
                        title: 'Keys in the background',
                        subtitle: 'Not in this version. Install the "-poc" version of the app for keys with the screen locked',
                      );
                    }
                    return Tile(
                      title: 'Keys in the background',
                      subtitle: on
                          ? 'On: keys also work with the app closed or the screen locked'
                          : 'Off: keys only work while the app is open. Tap and switch on "TETRA Terminal PTT key" in Accessibility',
                      onTap: () async {
                        await PocPtt.openKeyServiceSettings();
                        if (mounted) setState(() {});
                      },
                    );
                  },
                ),
                FutureBuilder<String?>(
                  future: PocPtt.lastSeen(),
                  builder: (context, snap) => Tile(
                    title: 'Last key seen',
                    subtitle: snap.data ?? 'Nothing yet. Press a key or turn the knob, then tap here',
                    onTap: () => setState(() {}),
                  ),
                ),
                FutureBuilder<String?>(
                  future: PocPtt.micInfo(),
                  builder: (context, snap) => Tile(
                    title: 'Microphone inputs',
                    subtitle: snap.data ?? '…',
                    onTap: () => setState(() {}),
                  ),
                ),
              ],
            ],
          ),
          Section(header: 'Bluetooth PTT headset', children: [
            SwitchRow(
              title: 'Use Savox BTH-101 PTT',
              subtitle: m.pttDeviceStatus ?? 'Pair the headset in Android Bluetooth settings first (PIN 0000)',
              value: s.headsetEnabled,
              onChanged: (v) async {
                if (v) await Permission.bluetoothConnect.request();
                set(() => s.headsetEnabled = v);
              },
            ),
            if (s.headsetEnabled) FieldRow(label: 'Address', initial: s.headsetAddress, hint: 'Empty = first paired Savox', onChanged: (v) => s.headsetAddress = v.trim()),
          ]),
        ],
      );

  /// "2 s (MTP6650)", "10 s": the same in both languages.
  static String _ledIdleLabel(double secs) =>
      '${secs.toStringAsFixed(0)} s${secs == Settings.ledIdleDefault ? ' (MTP6650)' : ''}';

  static String _keyLabel(int code) => code == 0 ? tr('None. Tap, then press a key to set one') : tr('Key code {0}', [code]);

  /// Waits for one hardware key press and stores its code via [set].
  Future<void> _teachKey(TerminalModel m, String title, void Function(int code) set) async {
    var cancelled = false;
    final dialog = showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        content: const Tx('Press the key on your radio now…'),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              m.cancelPocPttLearn();
              set(0);
              Navigator.pop(ctx);
            },
            child: const Tx('Remove'),
          ),
          TextButton(
            onPressed: () {
              cancelled = true;
              m.cancelPocPttLearn();
              Navigator.pop(ctx);
            },
            child: const Tx('Cancel'),
          ),
        ],
      ),
    );
    // Dismissing the dialog (back gesture, tap outside) also stops learning.
    unawaited(dialog.then((_) {
      cancelled = true;
      m.cancelPocPttLearn();
    }));
    final code = await m.learnPocPttKey();
    if (!mounted) return;
    if (!cancelled) {
      cancelled = true;
      Navigator.of(context).pop();
      if (code != null) set(code);
    }
    setState(() {});
  }
}

/// Role, name and the GitHub profile link below. The link keeps the text colour
/// (black in light, white in dark mode) and is only underlined.
class Credit extends StatelessWidget {
  const Credit({super.key, this.role, required this.name, required this.github, this.note});

  /// Small line under the name, e.g. up to which version someone worked.
  final String? note;

  /// Heading above the name; left out for a further name under the same heading.
  final String? role;
  final String name;
  final String github;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final url = 'https://github.com/$github';
    return Column(children: [
      if (role != null) Text(tr(role!).toUpperCase(), style: TextStyle(color: scheme.outline, fontSize: 10.5, letterSpacing: .6, fontWeight: FontWeight.w600)),
      Text(name, style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w500)),
      if (note != null) Text(note!, style: TextStyle(color: scheme.outline, fontSize: 11)),
      Semantics(
        link: true,
        label: 'GitHub profile of $github',
        child: GestureDetector(
          onTap: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
          child: Text('github.com/$github', style: TextStyle(color: scheme.onSurface, decoration: TextDecoration.underline, decorationColor: scheme.onSurface)),
        ),
      ),
    ]);
  }
}

/// Receive audio: boost, automatic level with its target, the maximum level,
/// and a test tone to set them without waiting for a call.
class RxAudioScreen extends StatefulWidget {
  const RxAudioScreen({super.key});
  @override
  State<RxAudioScreen> createState() => _RxAudioScreenState();
}

class _RxAudioScreenState extends State<RxAudioScreen> {
  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final s = m.settings;
    final scheme = Theme.of(context).colorScheme;
    String db(double v) => '${v > 0 ? '+' : ''}${v.round()} dB';
    return Scaffold(
      appBar: AppBar(title: const Tx('Receive audio')),
      body: ListView(children: [
        Section(header: 'Volume', footer: 'Raises what you hear on top of the device volume.', children: [
          SliderRow(
            title: 'Boost',
            valueLabel: db(s.rxGainDb),
            value: s.rxGainDb,
            min: 0,
            max: 18,
            divisions: 18,
            onChanged: (v) {
              setState(() => s.rxGainDb = v);
              m.audio.rxGainDb = v;
            },
          ),
        ]),
        Section(header: 'Automatic', footer: 'The level control brings quiet and loud talkers to the target level. The maximum level limits peaks, with or without it.', children: [
          SwitchRow(
            title: 'Level control (AGC)',
            subtitle: 'Quiet and loud talkers play at the same level',
            value: s.rxLevel,
            onChanged: (v) {
              setState(() => s.rxLevel = v);
              m.audio.rxLevel = v;
              s.save();
            },
          ),
          if (s.rxLevel)
            SliderRow(
              title: 'Target level',
              valueLabel: db(s.rxTargetDb),
              value: s.rxTargetDb,
              min: -30,
              max: -9,
              divisions: 21,
              onChanged: (v) {
                setState(() => s.rxTargetDb = v);
                m.audio.rxTargetDb = v;
              },
            ),
          SliderRow(
            title: 'Maximum level',
            valueLabel: db(s.rxMaxDb),
            value: s.rxMaxDb,
            min: -12,
            max: 0,
            divisions: 12,
            onChanged: (v) {
              setState(() => s.rxMaxDb = v);
              m.audio.rxMaxDb = v;
            },
          ),
        ]),
        Section(header: 'Test', footer: '1 kHz at -12 dB for two seconds, through the settings above like a received call.', children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Tokens.gutter, 16, Tokens.gutter, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              LevelBar(label: 'RX', meter: m.audio.rxMeter),
              const SizedBox(height: 14),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: scheme.primary, minimumSize: const Size.fromHeight(46)),
                onPressed: () {
                  s.save();
                  m.audio.playTestTone();
                },
                child: const Tx('Play test tone'),
              ),
            ]),
          ),
        ]),
      ]),
    );
  }

  @override
  void deactivate() {
    context.read<TerminalModel>().settings.save();
    super.deactivate();
  }
}

/// The LED patterns of Hytera PoC firmware (`UserSettingManager` ids, names
/// as in the firmware). Some the firmware blinks by itself, which keeps the
/// rhythm with the screen locked; which ones, and in what colour, only the
/// radio shows.
const ledPatterns = <int, String>{
  1: 'UPGRADING', 2: 'BT_MATCHING_MODE', 3: 'VIDEO_RECORD', 4: 'AUDIO_RECORD',
  5: 'DEM_DATA_COLLECTING', 6: 'DEM_DATA_COLLECT_EXCEPTION', 7: 'DEM_DATA_COLLECTED_AND_BATTERY_UNDERFILL',
  8: 'DEM_DATA_COLLECTED_AND_BATTERY_FULL', 9: 'CHARGING_UNDER_10', 10: 'CHARGING_ABOVE_90',
  11: 'STOP_VIDEO_RECORD', 12: 'STOP_AUDIO_RECORD', 13: 'UPDATE_COMPLETED',
  14: 'STANDBY_STATUS_AND_BATTERY_ABOVE_10', 15: 'STANDBY_STATUS_AND_BATTERY_LESS_10',
  16: 'BT_CONNECT_SUCCESS', 17: 'POWER_ON_OR_POWER_OFF', 18: 'POC_CALL_HOLD', 19: 'POC_SEND',
  20: 'POC_RECEIVE', 21: 'POC_SEND_RECEIVE', 22: 'POLICE_ALARM', 23: 'POC_SEND_VIDEO',
  24: 'POC_UN_REG', 25: 'CAN_ACCESS_BWC', 26: 'UNAUTHORIZED_ACCESS_BWC', 27: 'TIERED_ALARMS',
};

/// What the radio needs before its call app hands over the big PTT (Hytera PDC680).
const bigPttSetupHint = 'Big PTT: in the Radio app, Settings > Basic settings: switch on "Priority" and pick "Third party first"';

/// The "Big PTT" row of a Hytera DMR radio: who gets the big PTT, in words.
/// [s] null = the app is not connected to the radio's call app.
String bigPttText(HyteraState? s, {bool waiting = false}) {
  if (s == null) return waiting ? '…' : tr('Not connected to the radio\'s call app');
  if (!s.registered) return tr('Call app: {0}', [s.status]);
  return switch (s.keyOwner) {
    HyteraState.ownerApp => tr('Goes to this app'),
    -1 => tr('Registered, the radio has not answered yet'),
    _ => '${tr('Stays with the radio.')} ${tr(bigPttSetupHint)}',
  };
}

/// Colour values offered for the DSP LED of Hytera DMR radios. The radio's
/// own apps use 1 and 2; what the others show is for the test to find out.
const dmrLedColors = 7;

/// Green flash lengths (ms, one flash every [dmrFlashPeriodMs]) on the LED
/// test page: which ones the PDC680's DSP shows is not known. Hytera's own
/// radio app flashes 400 ms; the app's idle flash is 50 ms (sent as 100 ms
/// to DMR radios for now).
const dmrFlashMs = [50, 100, 200, 400];
const dmrFlashPeriodMs = 2000;

/// Switches the firmware's LED patterns one by one, so the user can see on the
/// radio which ones blink by themselves (also with the screen locked).
class LedTestPage extends StatefulWidget {
  const LedTestPage({super.key});
  @override
  State<LedTestPage> createState() => _LedTestPageState();
}

class _LedTestPageState extends State<LedTestPage> {
  late final TerminalModel _m = context.read<TerminalModel>();
  int? _on;
  bool _failed = false;
  int? _color;
  int? _flash;
  bool _colorFailed = false;

  @override
  void initState() {
    super.initState();
    _m.setLedTesting(true);
  }

  @override
  void dispose() {
    final id = _on;
    if (id != null) PocPtt.ledRaw(id, false);
    if (_color != null || _flash != null) PocPtt.ledColor(0);
    _m.setLedTesting(false);
    super.dispose();
  }

  Future<void> _pick(int id) async {
    final old = _on;
    if (old != null) await PocPtt.ledRaw(old, false);
    final ok = old == id ? true : await PocPtt.ledRaw(id, true);
    if (!mounted) return;
    setState(() {
      _on = old == id ? null : id;
      _failed = !ok;
    });
  }

  Future<void> _pickColor(int color) async {
    final off = _color == color;
    final ok = await PocPtt.ledColor(off ? 0 : color);
    if (!mounted) return;
    setState(() {
      _color = off ? null : color;
      _flash = null;
      _colorFailed = !ok;
    });
  }

  /// Green flashing without end, [ms] lit in every [dmrFlashPeriodMs].
  Future<void> _pickFlash(int ms) async {
    final off = _flash == ms;
    final ok = await PocPtt.ledColor(off ? 0 : 2, on: ms, off: dmrFlashPeriodMs - ms);
    if (!mounted) return;
    setState(() {
      _flash = off ? null : ms;
      _color = null;
      _colorFailed = !ok;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('LED test'))),
        body: ListView(children: [
          Section(
            header: tr('DMR radios (PDC680)'),
            footer: _colorFailed
                ? tr('This device has no DMR status LED for the app.')
                : tr('Tap a colour value to light the LED, tap it again to switch it off. Note which colour each value shows, and which green flashes you see (also with the screen locked).'),
            children: [
              for (var c = 1; c <= dmrLedColors; c++)
                Tile(
                  key: ValueKey('led-color-$c'),
                  title: '${tr('Colour')} $c',
                  trailing: _color == c ? const Icon(CupertinoIcons.lightbulb_fill) : null,
                  onTap: () => _pickColor(c),
                ),
              for (final ms in dmrFlashMs)
                Tile(
                  key: ValueKey('led-flash-$ms'),
                  title: tr('Green flash {0} ms every 2 s', [ms]),
                  trailing: _flash == ms ? const Icon(CupertinoIcons.lightbulb_fill) : null,
                  onTap: () => _pickFlash(ms),
                ),
            ],
          ),
          Section(
            header: tr('PoC radios (P60)'),
            footer: _failed
                ? tr('This device does not let the app set that pattern.')
                : tr('Tap a pattern to switch it on, tap it again to switch it off. Then lock the screen: a pattern that keeps blinking evenly is made by the radio itself. Leaving the page gives the LED back to the app.'),
            children: [
              for (final e in ledPatterns.entries)
                Tile(
                  key: ValueKey('led-${e.key}'),
                  title: '${e.key} · ${e.value}',
                  trailing: _on == e.key ? const Icon(CupertinoIcons.lightbulb_fill) : null,
                  onTap: () => _pick(e.key),
                ),
            ],
          ),
        ]),
      );
}
