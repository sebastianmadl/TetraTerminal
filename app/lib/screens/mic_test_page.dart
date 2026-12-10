import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:provider/provider.dart';

import '../model/terminal_model.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';

/// One recording of the microphone test: an Android audio source
/// (MediaRecorder.AudioSource), the audio mode, and the Hytera DMR extras.
class MicTry {
  const MicTry(this.name, this.source, {this.callMode = false, this.voip = false, this.path0 = false});

  final String name;
  final int source;
  /// Audio mode "communication" (3) instead of normal (0).
  final bool callMode;
  /// The radio's call app is told about a PoC call while recording.
  final bool voip;
  /// "nb_set_audio_path=0" is sent before recording (hands the audio path to Android).
  final bool path0;

  int get mode => callMode ? 3 : 0;

  String get label {
    final how = voip
        ? tr('call app told')
        : path0
            ? tr('audio path 0')
            : callMode
                ? tr('call mode')
                : tr('normal');
    return '${tr(name)}, $how';
  }
}

/// The Android audio sources tried: name and MediaRecorder.AudioSource value.
const micSources = <(String, int)>[
  ('Default', 0),
  ('Mic', 1),
  ('Camcorder', 5),
  ('Voice recognition', 6),
  ('Voice communication', 7),
  ('Unprocessed', 9),
];

/// Every source in normal and in call mode, then the plain microphone with
/// the two Hytera DMR extras.
final List<MicTry> micTries = [
  for (final (name, source) in micSources) MicTry(name, source),
  for (final (name, source) in micSources) MicTry(name, source, callMode: true),
  const MicTry('Mic', 1, voip: true),
  const MicTry('Mic', 1, path0: true),
];

/// How long each try records.
const micTryMillis = 1500;

/// A level counts as heard from this much peak (percent of full scale):
/// a quiet room stays below, speech close to the radio is far above.
const micHeardPeak = 5;

/// The result line of one try, e.g. "34 % peak, 6 % level, built-in".
String micResultText(MicTestResult r) {
  if (!r.ok) return tr('Error: {0}', [r.error ?? '?']);
  final parts = <String>[
    if (r.peak == 0) tr('only silence') else tr('{0} % peak, {1} % level', [r.peak, r.level]),
    if (r.device != null) tr(r.device!),
    if (r.silenced == true) tr('silenced by Android'),
  ];
  return parts.join(', ');
}

/// The try picked something up: started, not silenced, a real level.
bool micHeard(MicTestResult r) => r.ok && r.silenced != true && r.peak >= micHeardPeak;

/// Runs every [MicTry] in a row and lists the level each one got, so a
/// single screenshot tells which recording setup works on the radio
/// (made for the Hytera PDC680, whose microphone gave no level).
class MicTestPage extends StatefulWidget {
  const MicTestPage({super.key, this.run = _run});

  /// Records one try; replaced in tests.
  final Future<MicTestResult> Function(MicTry t) run;

  static Future<MicTestResult> _run(MicTry t) =>
      PocPtt.micTest(source: t.source, mode: t.mode, voip: t.voip, path0: t.path0, millis: micTryMillis);

  @override
  State<MicTestPage> createState() => _MicTestPageState();
}

class _MicTestPageState extends State<MicTestPage> {
  late final TerminalModel _m = context.read<TerminalModel>();
  final _results = <int, MicTestResult>{};
  int? _current;
  bool _running = false;
  String? _info;

  @override
  void initState() {
    super.initState();
    _loadInfo();
  }

  @override
  void dispose() {
    if (_running) _m.setMicTesting(false);
    super.dispose();
  }

  Future<void> _loadInfo() async {
    final info = await PocPtt.micInfo();
    if (mounted) setState(() => _info = info);
  }

  Future<void> _runAll() async {
    if (_running || _m.transmitting) return;
    if (PocPtt.supported && !await Permission.microphone.request().isGranted) return;
    setState(() {
      _running = true;
      _results.clear();
    });
    _m.setMicTesting(true);
    try {
      for (var i = 0; i < micTries.length; i++) {
        if (!mounted) return;
        setState(() => _current = i);
        final r = await widget.run(micTries[i]);
        if (!mounted) return;
        setState(() => _results[i] = r);
      }
    } finally {
      _m.setMicTesting(false);
      if (mounted) {
        setState(() {
          _running = false;
          _current = null;
        });
        await _loadInfo();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _running || context.watch<TerminalModel>().transmitting;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Microphone test'))),
      body: ListView(children: [
        Section(
          footer: 'Tap "Run all" and keep talking into the radio, for example count out loud, until the list is '
              'complete (about 30 seconds). Then take a screenshot of the whole page. The PTT waits while the test runs.',
          children: [
            Tile(
              key: const ValueKey('mic-run-all'),
              title: _running ? 'Running… keep talking' : 'Run all',
              trailing: _running ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
              onTap: busy ? null : _runAll,
            ),
          ],
        ),
        Section(
          header: 'Results',
          children: [
            for (var i = 0; i < micTries.length; i++)
              Tile(
                key: ValueKey('mic-try-$i'),
                title: micTries[i].label,
                subtitle: _results[i] != null
                    ? micResultText(_results[i]!)
                    : _current == i
                        ? 'Recording…'
                        : '–',
                trailing: _results[i] == null
                    ? null
                    : micHeard(_results[i]!)
                        ? const Icon(CupertinoIcons.checkmark_circle_fill, color: Colors.green)
                        : Icon(CupertinoIcons.xmark_circle, color: muted),
              ),
          ],
        ),
        Section(
          header: 'Microphone inputs',
          children: [
            Tile(
              key: const ValueKey('mic-info'),
              title: _info ?? '…',
              onTap: _loadInfo,
            ),
          ],
        ),
      ]),
    );
  }
}
