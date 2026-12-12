import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../model/terminal_model.dart';
import '../src/rust/api.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/theme.dart';
import '../model/contacts.dart';
import 'contacts_screen.dart';
import 'home_screen.dart';
import 'messages_screen.dart';

/// Individual calls: a phone-style keypad, call options in a sheet, and the
/// in-call screen.
class CallsScreen extends StatefulWidget {
  const CallsScreen({super.key});
  @override
  State<CallsScreen> createState() => CallsScreenState();
}

class CallsScreenState extends State<CallsScreen> {
  /// Below this height of the page the keypad is scaled to fit (see build).
  static const tinyHeight = 440.0;

  bool _recents = true;
  String _number = '';

  /// Shows the keypad with [issi] filled in (from Recents or Contacts).
  void openKeypad(int issi) => setState(() {
        _recents = false;
        _external = false;
        _number = '$issi';
      });
  bool _external = false; // false = TETRA (ISSI), true = phone / PBX via SIP gateway
  bool _duplex = true;
  bool _hook = true;
  int _priority = 1;

  void _key(String k) {
    final max = _external ? 31 : 8;
    // TETRA: digits, or * / # in front for the speed dial of a favourite.
    if (!_external && !RegExp(r'[0-9]').hasMatch(k) && _number.isNotEmpty) return;
    if (!_external && isSpeedDial(_number) && _number.length >= 5) return;
    if (_number.length >= max) return;
    Haptics.select();
    setState(() => _number += k);
  }

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final call = m.privateCall;
    if (call != null) return _ActiveCall(call: call);
    final online = m.link == LinkState.online;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final prefix = m.settings.externalPrefix;
    // "*1" on the TETRA keypad is the speed dial of a favourite.
    final speed = !_external && isSpeedDial(_number);
    final favorite = speed ? m.contacts.bySpeedDial(_number) : null;
    final options = _external
        ? tr('Phone via the server\'s SIP gateway · P{0}', [_priority])
        : '${tr(_duplex ? 'Full duplex' : 'Half duplex')} · ${tr(_hook ? 'rings' : 'direct')} · P$_priority${_priority >= 15 ? ' ${tr('emergency')}' : ''}';

    return SafeArea(
      child: LayoutBuilder(builder: (context, box) {
        // Fit both the width and the height (shorter screens, taller nav bars):
        // about 260 pt go to the controls above, the number and the margins.
        final byWidth = (box.maxWidth - 2 * 40 - 2 * 24) / 3;
        // A small screen (PoC radios): everything tighter, so the call button
        // stays above the navigation bar.
        final compact = box.maxHeight < 560;
        final rowGap = compact ? 3.0 : 7.0;
        final byHeight = (box.maxHeight - (compact ? 196 : 260) - (speed ? 20 : 0)) / 5 - 2 * rowGap;
        final keySize = math.min(byWidth, byHeight).clamp(compact ? 34.0 : 48.0, 80.0);
        final top = Padding(
          padding: EdgeInsets.fromLTRB(Tokens.gutter, compact ? 6 : 12, Tokens.gutter, 0),
          child: Row(children: [
            Expanded(child: Segments<bool>(items: const {true: 'Recents', false: 'Keypad'}, value: _recents, onChanged: (v) => setState(() => _recents = v))),
            const SizedBox(width: 8),
            const LinkPill(),
          ]),
        );
        if (_recents && box.maxHeight < tinyHeight) {
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
              child: Segments<bool>(items: const {true: 'Recents', false: 'Keypad'}, value: _recents, onChanged: (v) => setState(() => _recents = v)),
            ),
            Expanded(child: RecentsList(onCall: openKeypad)),
          ]);
        }
        if (_recents) return Column(children: [top, Expanded(child: RecentsList(onCall: openKeypad))]);
        // A very small screen (2.4" PoC radios, about 240 x 320): nothing has
        // a fixed size any more. The keys are flat, as wide as a third of the
        // screen, and share the height that is left, so all of them and the
        // call button always fit. TETRA / Phone is one small button beside
        // the number, the connection pill is left to the Radio tab.
        if (box.maxHeight < tinyHeight) {
          Widget cell(Widget child) => Expanded(child: Padding(padding: const EdgeInsets.all(2), child: child));
          return Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Column(key: const ValueKey('keypad-tiny'), children: [
              Segments<bool>(items: const {true: 'Recents', false: 'Keypad'}, value: _recents, onChanged: (v) => setState(() => _recents = v)),
              const SizedBox(height: 2),
              SizedBox(
                height: 30,
                child: Row(children: [
                  _FlatKey(
                    key: const ValueKey('keypad-mode'),
                    width: 62,
                    label: _external ? tr('Phone') : 'TETRA',
                    fontSize: 12,
                    color: scheme.primary.withValues(alpha: .22),
                    onTap: () => setState(() {
                      _external = !_external;
                      _number = '';
                    }),
                  ),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _number.isEmpty ? tr(_external ? 'Phone number' : 'ISSI') : '${_external && prefix.isNotEmpty ? '$prefix ' : ''}$_number',
                        maxLines: 1,
                        style: text.titleMedium?.copyWith(letterSpacing: 1, color: _number.isEmpty ? scheme.outline : scheme.onSurface, fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 36,
                    child: IconButton(padding: EdgeInsets.zero, tooltip: options, onPressed: _options, icon: Icon(CupertinoIcons.slider_horizontal_3, size: 18, color: scheme.primary)),
                  ),
                ]),
              ),
              if (speed)
                Text(
                  favorite == null ? tr('No favourite with this speed dial') : '${favorite.name} · ${favorite.issi}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelSmall?.copyWith(color: favorite == null ? scheme.outline : scheme.primary, fontWeight: FontWeight.w600),
                ),
              for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9'], ['*', '0', '#']])
                Expanded(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final k in row) cell(_FlatKey(label: k, enabled: _external || _number.isEmpty || RegExp(r'[0-9]').hasMatch(k), onTap: () => _key(k))),
                  ]),
                ),
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  cell(Center(child: FittedBox(fit: BoxFit.scaleDown, child: Text(_external ? 'P$_priority' : '${tr(_duplex ? 'Duplex' : 'Simplex')} · P$_priority', style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant))))),
                  cell(_FlatKey(
                    key: const ValueKey('keypad-call'),
                    icon: CupertinoIcons.phone_fill,
                    semantics: tr('Call'),
                    color: Tokens.online,
                    enabled: online && _number.isNotEmpty && !(speed && favorite == null),
                    onTap: () => _dial(m),
                  )),
                  cell(_number.isEmpty
                      ? const SizedBox()
                      : _FlatKey(
                          icon: CupertinoIcons.delete_left,
                          semantics: tr('Delete'),
                          color: Colors.transparent,
                          onTap: () => setState(() => _number = _number.substring(0, _number.length - 1)),
                        )),
                ]),
              ),
            ]),
          );
        }
        return Column(children: [
          top,
          SizedBox(height: compact ? 6 : 10),
          SizedBox(
            width: 200,
            child: Segments<bool>(items: const {false: 'TETRA', true: 'Phone'}, value: _external, onChanged: (v) => setState(() {
              _external = v;
              _number = '';
            })),
          ),
          const Spacer(),
          Text(
            _number.isEmpty ? tr(_external ? 'Phone number' : 'ISSI') : '${_external && prefix.isNotEmpty ? '$prefix ' : ''}$_number',
            style: (compact ? text.headlineMedium : text.displaySmall)?.copyWith(
              fontWeight: FontWeight.w400,
              letterSpacing: 1.5,
              color: _number.isEmpty ? scheme.outline : scheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (speed)
            Text(
              favorite == null ? tr('No favourite with this speed dial') : '${favorite.name} · ${favorite.issi}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodyMedium?.copyWith(color: favorite == null ? scheme.outline : scheme.primary, fontWeight: FontWeight.w600),
            ),
          SizedBox(height: compact ? 0 : 6),
          TextButton.icon(
            style: compact ? TextButton.styleFrom(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap, minimumSize: const Size(0, 32)) : null,
            onPressed: _options,
            icon: Icon(CupertinoIcons.slider_horizontal_3, size: 18, color: scheme.primary),
            label: Text(options),
          ),
          const Spacer(),
          for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9'], ['*', '0', '#']])
            Padding(
              padding: EdgeInsets.symmetric(vertical: rowGap),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (final k in row)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: _Key(k, size: keySize, enabled: _external || _number.isEmpty || RegExp(r'[0-9]').hasMatch(k), onTap: () => _key(k))),
              ]),
            ),
          SizedBox(height: compact ? 3 : 10),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            SizedBox(width: keySize + 24),
            _RoundButton(
              size: keySize,
              color: Tokens.online,
              icon: CupertinoIcons.phone_fill,
              label: 'Call',
              onTap: !online || _number.isEmpty || (speed && favorite == null) ? null : () => _dial(m),
            ),
            SizedBox(
              width: keySize + 24,
              child: _number.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('Delete'),
                      onPressed: () => setState(() => _number = _number.substring(0, _number.length - 1)),
                      icon: Icon(CupertinoIcons.delete_left, color: scheme.onSurfaceVariant),
                    ),
            ),
          ]),
          SizedBox(height: compact ? 6 : 20),
        ]);
      }),
    );
  }

  void _dial(TerminalModel m) {
    Haptics.press();
    if (_external) {
      m.dialExternal(_number, priority: _priority);
      return;
    }
    final issi = isSpeedDial(_number) ? m.contacts.bySpeedDial(_number)?.issi : int.tryParse(_number);
    if (issi == null || issi <= 0) return;
    m.dial(issi, duplex: _duplex, hook: _hook, priority: _priority);
  }

  Future<void> _options() async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        void update(VoidCallback f) {
          set(f);
          setState(() {});
        }

        return SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (!_external)
              Section(header: 'Call type', children: [
                SwitchRow(title: 'Full duplex', subtitle: _duplex ? 'Both talk at once, like a phone' : 'Press PTT to talk', value: _duplex, onChanged: (v) => update(() => _duplex = v)),
                SwitchRow(title: 'Ring the other party', subtitle: _hook ? 'They must answer' : 'Connects immediately', value: _hook, onChanged: (v) => update(() => _hook = v)),
              ]),
            Section(
              header: 'Priority',
              footer: '12–14 can interrupt lower calls, 15 is an emergency call.',
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Tokens.gutter, vertical: 8),
                  child: Row(children: [
                    SizedBox(width: 48, child: Text('P$_priority', style: Theme.of(ctx).textTheme.titleMedium)),
                    Expanded(child: Slider.adaptive(value: _priority.toDouble(), min: 0, max: 15, divisions: 15, onChanged: (v) => update(() => _priority = v.round()))),
                  ]),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ]),
        );
      }),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key(this.k, {required this.size, required this.onTap, this.enabled = true});
  final String k;
  final double size;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh.withValues(alpha: enabled ? 1 : .4),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(child: Text(k, style: TextStyle(fontSize: size * .42, fontWeight: FontWeight.w400, color: scheme.onSurface.withValues(alpha: enabled ? 1 : .35)))),
        ),
      ),
    );
  }
}

/// A flat key that takes the room it is given (very small screens).
class _FlatKey extends StatelessWidget {
  const _FlatKey({super.key, this.label, this.icon, this.semantics, required this.onTap, this.enabled = true, this.color, this.width, this.fontSize});
  final String? label;
  final IconData? icon;
  final String? semantics;
  final VoidCallback onTap;
  final bool enabled;
  final Color? color;
  final double? width;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = (color == Tokens.online ? Colors.white : scheme.onSurface).withValues(alpha: enabled ? 1 : .35);
    return Semantics(
      button: true,
      label: semantics,
      child: Material(
        color: (color ?? scheme.surfaceContainerHigh).withValues(alpha: (color ?? scheme.surfaceContainerHigh).a * (enabled ? 1 : .4)),
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: width,
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: icon != null ? Icon(icon, size: 22, color: fg) : Text(label ?? '', maxLines: 1, style: TextStyle(fontSize: fontSize ?? 20, fontWeight: FontWeight.w500, color: fg)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.size, required this.color, required this.icon, required this.label, required this.onTap});
  final double size;
  final Color color;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Material(
          color: onTap == null ? color.withValues(alpha: .4) : color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(width: size, height: size, child: Icon(icon, color: Colors.white, size: size * .42)),
          ),
        ),
      );
}

class _ActiveCall extends StatefulWidget {
  const _ActiveCall({required this.call});
  final PrivateCallInfo call;
  @override
  State<_ActiveCall> createState() => _ActiveCallState();
}

class _ActiveCallState extends State<_ActiveCall> {
  bool _keypad = false;
  DateTime? _connectedAt;

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final m = context.read<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    if (call.state == 'connected') _connectedAt ??= DateTime.now();
    final name = call.number != null ? (call.peerName ?? tr('Phone')) : m.nameOf(call.peer, sentName: call.peerName);
    final sub = call.number ?? (name != 'ISSI ${call.peer}' ? 'ISSI ${call.peer}' : null);
    final status = switch (call.state) {
      'setup' || 'proceeding' => tr('Calling…'),
      'alerting' => tr('Ringing…'),
      'ringing' => tr(call.duplex ? 'Incoming call' : 'Incoming half-duplex call'),
      'connecting' => tr('Connecting…'),
      'connected' => call.duplex ? null : tr(call.floor == 'peer' ? 'Other party is talking' : 'Hold PTT to talk'),
      _ => call.state,
    };
    final initials = name.trim().isEmpty ? '?' : name.trim().split(RegExp(r'\s+')).take(2).map((w) => w[0].toUpperCase()).join();

    final connected = call.state == 'connected';
    final pad = connected && call.duplex && _keypad;
    final speakerOn = context.select<TerminalModel, bool>((m) => m.settings.speakerOut);

    return SafeArea(
      child: LayoutBuilder(builder: (context, box) {
        // A small screen (PoC radios) or the keypad: the caller shrinks so the
        // keys and the hang-up button always fit.
        final compact = box.maxHeight < 560;
        final avatar = pad ? (compact ? 0.0 : 28.0) : (compact ? 30.0 : 48.0);
        final button = compact ? 56.0 : 72.0;
        final nameStyle = (compact || pad ? text.titleLarge : text.headlineMedium)?.copyWith(fontWeight: FontWeight.w600);
        final subStyle = (compact ? text.bodyMedium : text.titleMedium)?.copyWith(color: scheme.onSurfaceVariant);
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: 24, vertical: compact ? 6 : 16),
          child: Column(children: [
            if (call.priority >= 15)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(color: Tokens.emergency, borderRadius: BorderRadius.circular(999)),
                child: const Tx('EMERGENCY', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
              ),
            SizedBox(height: pad ? (compact ? 0 : 8) : (compact ? 8 : 32)),
            if (avatar > 0) ...[
              CircleAvatar(
                radius: avatar,
                backgroundColor: scheme.surfaceContainerHigh,
                child: Text(initials, style: (avatar < 40 ? text.titleLarge : text.headlineMedium)?.copyWith(color: scheme.onSurface)),
              ),
              SizedBox(height: compact || pad ? 6 : 16),
            ],
            Text(name, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: nameStyle),
            if (sub != null) Text(sub, style: subStyle),
            SizedBox(height: compact || pad ? 2 : 8),
            if (connected && _connectedAt != null && status == null) Elapsed(_connectedAt!, style: subStyle) else Text(status ?? '', style: subStyle),
            Expanded(
              child: pad
                  ? Padding(padding: EdgeInsets.only(top: compact ? 4 : 12), child: _Dtmf(onDigit: m.dtmf))
                  : connected && !call.duplex
                      ? const Align(alignment: Alignment.bottomCenter, child: FittedBox(fit: BoxFit.scaleDown, child: PttButton(compact: true)))
                      : const SizedBox.shrink(),
            ),
            SizedBox(height: compact ? 8 : 24),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              if (connected && call.duplex)
                _RoundButton(
                  size: button - 8,
                  color: _keypad ? scheme.primary : scheme.surfaceContainerHighest,
                  icon: CupertinoIcons.circle_grid_3x3_fill,
                  label: 'Keypad',
                  onTap: () => setState(() => _keypad = !_keypad),
                ),
              // Loudspeaker / earpiece, in every call once it is not ringing here.
              if (call.state != 'ringing')
                _RoundButton(
                  size: button - 8,
                  color: speakerOn ? scheme.primary : scheme.surfaceContainerHighest,
                  icon: speakerOn ? CupertinoIcons.speaker_3_fill : CupertinoIcons.phone_fill,
                  label: tr(speakerOn ? 'Loudspeaker on. Tap for earpiece' : 'Earpiece. Tap for loudspeaker'),
                  onTap: () {
                    Haptics.select();
                    m.setSpeakerOut(!speakerOn);
                  },
                ),
              if (call.state == 'ringing')
                _RoundButton(size: button, color: Tokens.online, icon: CupertinoIcons.phone_fill, label: 'Answer', onTap: () {
                  Haptics.press();
                  m.answer();
                }),
              _RoundButton(size: button, color: Tokens.emergency, icon: CupertinoIcons.phone_down_fill, label: 'Hang up', onTap: () {
                Haptics.release();
                m.hangup();
              }),
            ]),
            SizedBox(height: compact ? 4 : 16),
          ]),
        );
      }),
    );
  }
}

/// The in-call keypad, three keys wide like a phone's. It takes the room it
/// is given and sizes the keys to fit.
class _Dtmf extends StatelessWidget {
  const _Dtmf({required this.onDigit});
  final void Function(String) onDigit;

  @override
  Widget build(BuildContext context) {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['*', '0', '#'],
    ];
    return LayoutBuilder(builder: (context, box) {
      const maxKey = 76.0;
      final byHeight = box.maxHeight / (4 + 3 * .16);
      final byWidth = box.maxWidth / (3 + 2 * .32);
      final size = math.min(maxKey, math.min(byHeight, byWidth)).clamp(24.0, maxKey);
      final gapY = size * .16, gapX = size * .32;
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (i, row) in rows.indexed) ...[
            if (i > 0) SizedBox(height: gapY),
            Row(mainAxisSize: MainAxisSize.min, children: [
              for (final (j, k) in row.indexed) ...[
                if (j > 0) SizedBox(width: gapX),
                _Key(k, size: size, onTap: () {
                  Haptics.select();
                  onDigit(k);
                }),
              ],
            ]),
          ],
        ]),
      );
    });
  }
}

class RecentsList extends StatelessWidget {
  const RecentsList({super.key, required this.onCall});
  final void Function(int issi) onCall;

  @override
  Widget build(BuildContext context) {
    final m = context.watch<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final entries = m.callLog.entries;
    if (entries.isEmpty) {
      // Scrolls where the room is too low for it (very small screens).
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(CupertinoIcons.clock, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            Tx('No recent calls', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Tx('Who talked on your groups, and your own calls, show up here.', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
          ]),
        ),
      );
    }
    final now = DateTime.now();
    String day(DateTime t) {
      final d = DateTime(t.year, t.month, t.day);
      final diff = DateTime(now.year, now.month, now.day).difference(d).inDays;
      if (diff == 0) return tr('Today');
      if (diff == 1) return tr('Yesterday');
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      return L.current == 'de' ? '${t.day}. ${tr(months[t.month - 1])}' : '${t.day} ${months[t.month - 1]}';
    }

    final rows = <Widget>[];
    String? lastDay;
    for (final e in entries) {
      final d = day(e.time);
      if (d != lastDay) {
        rows.add(Padding(
          padding: EdgeInsets.fromLTRB(Tokens.gutter, rows.isEmpty ? 8 : 20, Tokens.gutter, 6),
          child: Row(children: [
            Text(d.toUpperCase(), style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant, letterSpacing: .3)),
            const Spacer(),
            if (rows.isEmpty)
              GestureDetector(
                onTap: () async {
                  final ok = await showActions<bool>(context, title: 'Clear recents?', actions: const [SheetAction('Clear recents', true, destructive: true)]);
                  if (ok == true) {
                    await m.callLog.clear();
                    m.refresh();
                  }
                },
                child: Tx('Clear', style: TextStyle(fontSize: 15, color: scheme.primary)),
              ),
          ]),
        ));
        lastDay = d;
      }
      rows.add(_LogRow(e, onTap: () => _actions(context, m, e)));
    }
    return ListView(
      padding: EdgeInsets.only(bottom: 16 + MediaQuery.of(context).padding.bottom),
      children: rows,
    );
  }

  Future<void> _actions(BuildContext context, TerminalModel m, CallLogEntry e) async {
    if (e.kind == CallKind.groupTalked) return;
    final name = m.nameOf(e.issi, sentName: e.sentName);
    final contact = m.contacts.contactOf(e.issi);
    final a = await showActions<String>(context, title: name, message: 'ISSI ${e.issi}', actions: [
      const SheetAction('Call', 'call'),
      const SheetAction('Message', 'message'),
      SheetAction(contact == null ? 'Add to contacts' : 'Edit contact', 'contact'),
    ]);
    if (!context.mounted) return;
    switch (a) {
      case 'call':
        onCall(e.issi);
      case 'message':
        await Navigator.push(context, CupertinoPageRoute(builder: (_) => ConversationScreen(peer: e.issi, title: name, group: false)));
      case 'contact':
        await editContact(context, m, contact, issi: e.issi);
    }
  }
}

class _LogRow extends StatelessWidget {
  const _LogRow(this.e, {required this.onTap});
  final CallLogEntry e;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final m = context.read<TerminalModel>();
    final scheme = Theme.of(context).colorScheme;
    final missed = e.kind == CallKind.privateMissed;
    final name = e.kind == CallKind.groupTalked ? tr('You') : m.nameOf(e.issi, sentName: e.sentName);
    final (IconData icon, String what) = switch (e.kind) {
      CallKind.groupHeard => (CupertinoIcons.person_3_fill, e.groupName ?? 'TG ${e.gssi}'),
      CallKind.groupTalked => (CupertinoIcons.mic_fill, e.groupName ?? 'TG ${e.gssi}'),
      CallKind.privateIn => (CupertinoIcons.phone_arrow_down_left, tr('Incoming call')),
      CallKind.privateOut => (CupertinoIcons.phone_arrow_up_right, tr('Outgoing call')),
      CallKind.privateMissed => (CupertinoIcons.phone_arrow_down_left, tr('Missed call')),
    };
    final hh = e.time.hour.toString().padLeft(2, '0'), mm = e.time.minute.toString().padLeft(2, '0');
    final secs = e.duration.inSeconds;
    final duration = secs <= 0 ? '' : '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
    final red = missed || e.emergency;
    const tabular = [FontFeature.tabularFigures()];

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Tokens.gutter, 9, Tokens.gutter, 9),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          SizedBox(
            width: 50,
            child: Text('$hh:$mm', style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant, fontFeatures: tabular)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: -.2, color: red ? Tokens.emergency : scheme.onSurface)),
              const SizedBox(height: 2),
              Row(children: [
                Icon(icon, size: 13, color: scheme.onSurfaceVariant),
                const SizedBox(width: 5),
                Flexible(
                  child: Text('${e.emergency ? '${tr('Emergency')} · ' : ''}${e.kind != CallKind.groupTalked && m.identityOf(e.issi, sentName: e.sentName).sub.isNotEmpty ? '${m.identityOf(e.issi, sentName: e.sentName).sub} · ' : ''}$what', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant)),
                ),
              ]),
            ]),
          ),
          const SizedBox(width: 8),
          Text(duration, style: TextStyle(fontSize: 17, color: scheme.onSurfaceVariant, fontFeatures: tabular)),
        ]),
      ),
    );
  }
}
