// Pre-coded status (`status-msg`): the own status under the callsign, the
// "Set status" sheet, a status in a conversation, an incoming one over the
// status card and the call back request on the Radio tab.
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../model/status.dart';
import '../model/terminal_model.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/theme.dart';
import 'home_screen.dart' show TabPage;

Color statusColor(StatusColor c, ColorScheme s) => switch (c) {
      StatusColor.green => const Color(0xFF30A46C),
      StatusColor.blue => const Color(0xFF0A84FF),
      StatusColor.yellow => const Color(0xFFF5A524),
      StatusColor.red => const Color(0xFFE5484D),
      StatusColor.none => s.outline,
    };

/// Colour of a status value: from the list; call back requests amber, answers grey.
Color statusValueColor(TerminalModel m, int v, ColorScheme s) =>
    isCallbackRequest(v) ? Tokens.connecting : statusColor(m.statusList.entry(v)?.color ?? StatusColor.none, s);

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String statusStateText(StatusState s) => tr(switch (s) {
      StatusState.sent => 'sent',
      StatusState.accepted => 'accepted',
      StatusState.unreachable => 'not reachable',
      StatusState.refused => 'refused',
    });

IconData statusStateIcon(StatusState s) => switch (s) {
      StatusState.sent => CupertinoIcons.checkmark_alt,
      StatusState.accepted => CupertinoIcons.checkmark_seal_fill,
      StatusState.unreachable || StatusState.refused => CupertinoIcons.exclamationmark_circle,
    };

class StatusDot extends StatelessWidget {
  const StatusDot(this.color, {super.key, this.size = 10});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: color));
}

/// Variant A: after the profile name under the callsign, the own status (or
/// "Set status"). Only while the server offers status-msg with a list.
class MyStatusLine extends StatelessWidget {
  const MyStatusLine({super.key});
  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final mine = m.myStatus?.statusValue;
    final failed = m.myStatus != null && m.myStatus!.outgoing && (m.myStatus!.statusState == StatusState.unreachable || m.myStatus!.statusState == StatusState.refused);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(' · ', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.2)),
      if (mine != null) ...[StatusDot(statusValueColor(m, mine, scheme), size: 8), const SizedBox(width: 4)],
      Flexible(
        child: Text(
          mine != null ? m.statusName(mine) : tr('Set status'),
          key: const ValueKey('my-status'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w600, color: mine != null ? scheme.onSurface : scheme.primary),
        ),
      ),
      if (failed) ...[const SizedBox(width: 3), const Icon(CupertinoIcons.exclamationmark_circle, size: 11, color: Tokens.talk)],
      Icon(CupertinoIcons.chevron_down, size: 11, color: scheme.onSurfaceVariant),
    ]);
  }
}

/// "Set status". [to] fixes the target (from a conversation); otherwise it
/// starts at the first dispatch address and can be changed.
Future<void> showStatusSheet(BuildContext context, {int? to}) {
  final m = context.read<TerminalModel>();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ChangeNotifierProvider.value(value: m, child: StatusSheet(to: to)),
  );
}

class StatusSheet extends StatefulWidget {
  const StatusSheet({super.key, this.to});
  final int? to;
  @override
  State<StatusSheet> createState() => _StatusSheetState();
}

class _StatusSheetState extends State<StatusSheet> {
  late int? _to = widget.to ?? context.read<TerminalModel>().statusList.dispatch.firstOrNull;

  String _label(TerminalModel m, int a) {
    final tg = m.settings.talkgroups.where((t) => t.gssi == a).firstOrNull;
    if (tg != null) return '${tg.name} · TG $a';
    final name = m.nameOf(a);
    if (name != 'ISSI $a') return '$name · $a';
    if (m.statusList.dispatch.contains(a)) return '${tr('Dispatch')} · $a';
    return 'ISSI $a';
  }

  Future<int?> _pickTarget(TerminalModel m) async {
    final picked = await showActions<int>(context, title: 'Send status to', actions: [
      for (final d in m.statusList.dispatch) SheetAction(_label(m, d), d, icon: CupertinoIcons.building_2_fill),
      for (final t in m.settings.talkgroups) SheetAction('${t.name} · TG ${t.gssi}', t.gssi, icon: CupertinoIcons.person_3_fill),
      const SheetAction('Other ISSI…', -1, icon: CupertinoIcons.number),
    ]);
    if (picked != -1 || !mounted) return picked;
    var typed = '';
    final ok = await showFormSheet(context, title: 'Send status to', action: 'OK', fields: [
      FieldRow(label: 'ISSI', initial: '', number: true, translate: false, onChanged: (v) => typed = v),
    ]);
    final n = int.tryParse(typed);
    return ok && n != null && n > 0 && n < 1 << 24 ? n : null;
  }

  Future<void> _send(TerminalModel m, int value) async {
    var to = _to;
    if (to == null) {
      to = await _pickTarget(m);
      if (to == null || !mounted) return;
    }
    m.sendStatus(to, value);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final small = MediaQuery.sizeOf(context).height < TabPage.compactHeight;
    final hair = BorderSide(color: scheme.outlineVariant.withValues(alpha: .4), width: .5);
    final mine = m.myStatus;
    final fixed = widget.to != null;
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .85),
      decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: const BorderRadius.vertical(top: Radius.circular(Tokens.radiusLarge))),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          Container(width: 36, height: 5, decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(3))),
          Padding(
            padding: EdgeInsets.fromLTRB(20, small ? 6 : 12, 12, 2),
            child: Row(children: [
              Expanded(child: Tx('Set status', style: TextStyle(fontSize: small ? 18 : 20, fontWeight: FontWeight.w700))),
              TextButton(onPressed: () => Navigator.pop(context), child: const Tx('Done')),
            ]),
          ),
          Semantics(
            button: !fixed,
            child: InkWell(
              onTap: fixed
                  ? null
                  : () async {
                      final t = await _pickTarget(m);
                      if (t != null) setState(() => _to = t);
                    },
              child: Container(
                padding: EdgeInsets.fromLTRB(20, small ? 8 : 11, 16, small ? 8 : 11),
                decoration: BoxDecoration(border: Border(top: hair, bottom: hair)),
                child: Row(children: [
                  Tx('To', style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _to == null ? tr('Choose a target') : _label(m, _to!),
                      key: const ValueKey('status-to'),
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fixed ? scheme.onSurface : scheme.primary),
                    ),
                  ),
                  if (!fixed) ...[const SizedBox(width: 4), Icon(CupertinoIcons.chevron_up_chevron_down, size: 14, color: scheme.primary)],
                ]),
              ),
            ),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
              for (final e in m.statusList.entries)
                InkWell(
                  key: ValueKey('status-${e.value}'),
                  onTap: m.canSetStatus ? () => _send(m, e.value) : null,
                  child: Container(
                    constraints: BoxConstraints(minHeight: small ? 44 : 50),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    decoration: BoxDecoration(border: Border(bottom: hair)),
                    child: Row(children: [
                      StatusDot(statusColor(e.color, scheme), size: 12),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(e.name,
                            maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: e.value == mine?.statusValue ? FontWeight.w600 : FontWeight.w400)),
                      ),
                      if (e.value == mine?.statusValue) Icon(CupertinoIcons.checkmark_alt, size: 18, color: scheme.primary),
                      const SizedBox(width: 8),
                      Text(statusHex(e.value), style: TextStyle(fontSize: 12, color: scheme.outline, fontFeatures: const [FontFeature.tabularFigures()])),
                    ]),
                  ),
                ),
            ]),
          ),
          if (mine != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
              child: Row(children: [
                Icon(mine.outgoing ? statusStateIcon(mine.statusState) : CupertinoIcons.arrow_down_left, size: 14, color: mine.statusState == StatusState.sent || mine.statusState == StatusState.accepted ? scheme.outline : Tokens.talk),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    mine.outgoing
                        ? tr('Last: {0} to {1} · {2} · {3}', [m.statusName(mine.statusValue!), _label(m, mine.peer), _hhmm(mine.time), statusStateText(mine.statusState)])
                        : tr('Last: {0}, set by {1} · {2}', [m.statusName(mine.statusValue!), _label(m, mine.peer), _hhmm(mine.time)]),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
                ),
              ]),
            ),
          if (!m.canSetStatus) Padding(padding: const EdgeInsets.all(8), child: Tx('Not connected', style: TextStyle(color: scheme.error))),
        ]),
      ),
    );
  }
}

/// A status in a conversation: a coloured chip instead of a text bubble.
class StatusBubble extends StatelessWidget {
  const StatusBubble({super.key, required this.msg, this.sender});
  final ChatMessage msg;

  /// In a group: who sent it (shown before the status).
  final String? sender;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final v = msg.statusValue!;
    final callback = isCallbackRequest(v);
    final c = statusValueColor(m, v, scheme);
    final state = msg.outgoing ? msg.statusState : null;
    final bad = state == StatusState.unreachable || state == StatusState.refused;
    return Align(
      alignment: msg.outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        padding: const EdgeInsets.fromLTRB(10, 7, 12, 7),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .85),
        decoration: BoxDecoration(
          color: c.withValues(alpha: .14),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: c.withValues(alpha: .55)),
        ),
        child: Column(crossAxisAlignment: msg.outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (sender != null) Text(sender!, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant)),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(callback ? CupertinoIcons.phone_arrow_up_right : CupertinoIcons.flag_fill, size: 15, color: c),
            const SizedBox(width: 6),
            Tx('Status', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c)),
            const SizedBox(width: 6),
            Flexible(child: Text(m.statusName(v), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: scheme.onSurface))),
            const SizedBox(width: 8),
            Text(_hhmm(msg.time), style: TextStyle(fontSize: 11, color: scheme.outline)),
            if (state != null) ...[
              const SizedBox(width: 4),
              Icon(statusStateIcon(state), size: 13, color: bad ? Tokens.talk : scheme.outline),
            ],
          ]),
          if (bad) Text(statusStateText(state!), style: const TextStyle(fontSize: 11, color: Tokens.talk)),
        ]),
      ),
    );
  }
}

/// Over the status card for a few seconds: who sent which status.
class StatusOverlay extends StatelessWidget {
  const StatusOverlay({super.key});
  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final text = Theme.of(context).textTheme;
    final s = m.statusShown!;
    final c = statusValueColor(m, s.status, Theme.of(context).colorScheme);
    final who = m.nameOf(s.from);
    final group = s.to != m.settings.issi ? (m.settings.talkgroups.where((t) => t.gssi == s.to).firstOrNull?.name ?? 'TG ${s.to}') : null;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('status-shown'),
        margin: const EdgeInsets.symmetric(horizontal: Tokens.gutter),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(color: const Color(0xFA1C1C1E), borderRadius: BorderRadius.circular(Tokens.radiusLarge), border: Border.all(color: c, width: 2)),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(CupertinoIcons.flag_fill, size: 16, color: c),
              const SizedBox(width: 6),
              Text(group != null ? tr('Status from {0} to {1}', [who, group]) : tr('Status from {0}', [who]), style: text.titleSmall?.copyWith(color: c, fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 2),
            Text(m.statusName(s.status), style: text.displaySmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: -.5)),
            Text(who != 'ISSI ${s.from}' ? '${s.from} · ${statusHex(s.status)}' : statusHex(s.status),
                style: text.titleSmall?.copyWith(color: Colors.white70, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        ),
      ),
    );
  }
}

/// Call back request: stays on the Radio tab until called back or dismissed.
class CallbackBanner extends StatelessWidget {
  const CallbackBanner({super.key, this.onCall});
  final void Function(int issi)? onCall;
  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final cb = m.callbackRequest!;
    final c = cb.urgent ? Tokens.talk : Tokens.connecting;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('callback-request'),
        margin: const EdgeInsets.fromLTRB(Tokens.gutter, 0, Tokens.gutter, 10),
        padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
        decoration: BoxDecoration(color: c.withValues(alpha: .15), borderRadius: BorderRadius.circular(Tokens.radius), border: Border.all(color: c.withValues(alpha: .6))),
        child: Row(children: [
          Icon(CupertinoIcons.phone_arrow_up_right, color: c, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx(cb.urgent ? 'Urgent call back request' : 'Call back request', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c)),
              Text('${m.nameOf(cb.from)} · ${_hhmm(cb.at)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: scheme.onSurface)),
            ]),
          ),
          if (onCall != null)
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c, foregroundColor: Colors.black, visualDensity: VisualDensity.compact),
              onPressed: () {
                m.dismissCallback();
                onCall!(cb.from);
              },
              child: const Tx('Call'),
            ),
          IconButton(tooltip: tr('Dismiss'), visualDensity: VisualDensity.compact, onPressed: m.dismissCallback, icon: Icon(CupertinoIcons.xmark, size: 16, color: scheme.outline)),
        ]),
      ),
    );
  }
}
