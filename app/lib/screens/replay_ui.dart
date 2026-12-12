import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../model/terminal_model.dart';
import '../services/replay.dart';
import '../ui/l10n.dart';
import '../ui/theme.dart';
import 'home_screen.dart' show TabPage;

/// The kept transmissions (Settings › Audio › Replay), newest first: a tap
/// plays one, a second tap stops it.
Future<void> showReplaySheet(BuildContext context) {
  final m = context.read<TerminalModel>();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ChangeNotifierProvider.value(value: m, child: const ReplaySheet()),
  );
}

String _clock(DateTime t) => [t.hour, t.minute, t.second].map((v) => v.toString().padLeft(2, '0')).join(':');
String _length(Duration d) => '${d.inSeconds ~/ 60}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

class ReplaySheet extends StatelessWidget {
  const ReplaySheet({super.key});

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final small = MediaQuery.sizeOf(context).height < TabPage.compactHeight;
    final hair = BorderSide(color: scheme.outlineVariant.withValues(alpha: .4), width: .5);
    const tabular = [FontFeature.tabularFigures()];
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .85),
      decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: const BorderRadius.vertical(top: Radius.circular(Tokens.radiusLarge))),
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: m.replay,
          builder: (context, _) {
            final clips = m.replay.clips;
            return Column(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(height: 8),
              Container(width: 36, height: 5, decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(3))),
              Padding(
                padding: EdgeInsets.fromLTRB(20, small ? 6 : 12, 12, small ? 2 : 6),
                child: Row(children: [
                  Expanded(child: Tx('Replay', style: TextStyle(fontSize: small ? 18 : 20, fontWeight: FontWeight.w700))),
                  TextButton(onPressed: () => Navigator.pop(context), child: const Tx('Done')),
                ]),
              ),
              if (clips.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Tx('Nothing kept yet. Heard group transmissions appear here.', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
                )
              else
                Flexible(
                  child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
                    for (final c in clips) _ReplayRow(clip: c, playing: identical(m.replaying, c), hair: hair, small: small, tabular: tabular),
                  ]),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Text(
                  tr('The last {0} transmissions are kept, in memory only', [m.replay.capacity]),
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

class _ReplayRow extends StatelessWidget {
  const _ReplayRow({required this.clip, required this.playing, required this.hair, required this.small, required this.tabular});
  final ReplayClip clip;
  final bool playing;
  final BorderSide hair;
  final bool small;
  final List<FontFeature> tabular;

  @override
  Widget build(BuildContext context) {
    final m = context.read<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final name = m.nameOf(clip.talker, sentName: clip.talkerName);
    final group = m.settings.talkgroups.where((t) => t.gssi == clip.gssi).firstOrNull?.name ?? clip.groupName ?? 'TG ${clip.gssi}';
    final accent = clip.emergency ? Tokens.emergency : scheme.primary;
    return Semantics(
      button: true,
      label: tr(playing ? 'Stop' : 'Play'),
      child: InkWell(
        key: ValueKey('replay-${clip.callId}'),
        onTap: () => playing ? m.stopReplay() : m.playReplay(clip),
        child: Container(
          constraints: BoxConstraints(minHeight: small ? 48 : 56),
          padding: const EdgeInsets.fromLTRB(16, 6, 20, 6),
          decoration: BoxDecoration(border: Border(bottom: hair)),
          child: Row(children: [
            Icon(playing ? CupertinoIcons.stop_circle_fill : CupertinoIcons.play_circle_fill, size: small ? 30 : 34, color: accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: clip.emergency ? Tokens.emergency : scheme.onSurface)),
                Text('${_clock(clip.time)} · $group', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, fontFeatures: tabular)),
                // Only the row that plays listens to the progress.
                if (playing)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: ValueListenableBuilder<double>(
                      valueListenable: m.replayProgress,
                      builder: (_, v, __) => LinearProgressIndicator(value: v, minHeight: 3, color: accent, backgroundColor: accent.withValues(alpha: .18), borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
              ]),
            ),
            const SizedBox(width: 10),
            Text(_length(clip.length), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: scheme.onSurface, fontFeatures: tabular)),
          ]),
        ),
      ),
    );
  }
}
