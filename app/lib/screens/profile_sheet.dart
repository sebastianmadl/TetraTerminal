import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../model/settings.dart';
import '../model/terminal_model.dart';
import '../services/version.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import '../ui/theme.dart';

/// The TetraPack core's operators do not want app logins (2026-12-03).
const tpcWarning =
    'For use on private Brew servers. Do not connect to the TetraPack core directly: '
    'apps are not wanted there, and transmitting may get your account blocked.';

/// Unlock PIN for the hidden per-server User-Agent field. This is obscurity,
/// not real protection: the PIN ships inside the app and can be read back from
/// the binary.
const _advancedUnlockPin = '0815';

/// Asks for the unlock PIN (after a 5 s press on the sheet title). Returns true
/// only when [_advancedUnlockPin] is entered.
Future<bool> _askUnlockPin(BuildContext context) async {
  final ctrl = TextEditingController();
  final ok = await showAdaptiveDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog.adaptive(
      title: const Text('PIN'),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        maxLength: 4,
        decoration: const InputDecoration(hintText: '····', counterText: ''),
        onSubmitted: (_) => Navigator.pop(ctx, true),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Tx('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Tx('OK')),
      ],
    ),
  );
  final pass = ok == true && ctrl.text == _advancedUnlockPin;
  ctrl.dispose();
  return pass;
}

/// Add or edit a connection profile in a sheet (Cancel · Title · Save).
/// Edits a copy, so Cancel leaves the profile as it was.
Future<void> editProfile(BuildContext context, TerminalModel m, ConnectionProfile? existing) async {
  final isNew = existing == null;
  final p = existing?.copy() ?? ConnectionProfile(id: m.settings.newProfileId(), serverUrl: 'https://');
  final form = GlobalKey<FormState>();
  String? number(String? v) => (v ?? '').isEmpty || int.tryParse(v!) != null ? null : tr('Number');

  // The User-Agent override is a server-testing aid, kept out of sight. It only
  // appears after a 5 s press on the title and the right unlock word, so a
  // normal user never stumbles onto it.
  bool showAdvanced = false;
  Timer? holdTimer;

  final saved = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: !isApple(context),
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Tokens.radiusLarge))),
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final text = Theme.of(ctx).textTheme;
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Form(
          key: form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(children: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Tx('Cancel')),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (_) {
                      if (showAdvanced) return;
                      holdTimer?.cancel();
                      holdTimer = Timer(const Duration(seconds: 5), () async {
                        if (await _askUnlockPin(ctx)) setState(() => showAdvanced = true);
                      });
                    },
                    onTapUp: (_) => holdTimer?.cancel(),
                    onTapCancel: () => holdTimer?.cancel(),
                    child: Text(tr(isNew ? 'New connection' : 'Edit connection'),
                        textAlign: TextAlign.center, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    if (form.currentState!.validate()) Navigator.pop(ctx, 'save');
                  },
                  child: const Tx('Save', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(children: [
                  Section(children: [
                    FieldRow(label: 'Name', initial: p.label, hint: 'e.g. TMO Austria', onChanged: (v) => p.label = v),
                  ]),
                  Section(header: 'Server', footer: tpcWarning, children: [
                    FieldRow(label: 'URL', initial: p.serverUrl, keyboard: TextInputType.url, hint: 'https://host:9000/brew/', onChanged: (v) => p.serverUrl = v.trim()),
                    FieldRow(label: 'Username', initial: p.username, onChanged: (v) => p.username = v.trim()),
                    FieldRow(label: 'Password', initial: p.password, obscure: true, hint: 'Password', onChanged: (v) => p.password = v),
                    SwitchRow(title: 'Accept self-signed certificate', subtitle: 'Lab servers only', value: p.insecureTls, onChanged: (v) => setState(() => p.insecureTls = v)),
                  ]),
                  if (Settings.basestationModeAvailable)
                  Section(
                    footer: p.basestation
                        ? 'Logs in like a FlowStation. Only if the server\'s operator lets this app in as a station.'
                        : 'Logs in as an app. Works on every Brew server.',
                    children: [
                      LabeledSegments<bool>(
                        key: const Key('login-mode'),
                        label: 'Login mode',
                        items: const {false: 'Terminal', true: 'Basestation'},
                        value: p.basestation,
                        onChanged: (v) => setState(() => p.basestation = v),
                      ),
                    ],
                  ),
                  if (Settings.basestationModeAvailable && p.basestation)
                    Section(
                      header: 'Control channel',
                      footer: 'For DGNA, as a FlowStation gets it. Empty fields use the Brew host on port 9002 and the Brew login; '
                          'the login must be in the server\'s [control.users].',
                      children: [
                        FieldRow(label: 'Host', initial: p.controlUrl, keyboard: TextInputType.url, hint: 'Brew host:9002', onChanged: (v) => p.controlUrl = v.trim()),
                        SwitchRow(title: 'TLS', subtitle: 'wss:// instead of ws://', value: p.controlTls, onChanged: (v) => setState(() => p.controlTls = v)),
                        FieldRow(label: 'Username', initial: p.controlUsername, hint: 'Brew username', onChanged: (v) => p.controlUsername = v.trim()),
                        FieldRow(label: 'Password', initial: p.controlPassword, obscure: true, hint: 'Brew password', onChanged: (v) => p.controlPassword = v),
                      ],
                    ),
                  Section(header: 'Radio', children: [
                    FieldRow(label: 'ISSI', initial: p.issi == 0 ? '' : '${p.issi}', number: true, validator: number, onChanged: (v) => p.issi = int.tryParse(v) ?? 0),
                    FieldRow(label: 'Call', translate: false, upperCase: true, initial: p.name.toUpperCase(), hint: 'Shown to others', onChanged: (v) => p.name = v.trim().toUpperCase()),
                    FieldRow(label: 'Phone prefix', initial: p.externalPrefix, keyboard: TextInputType.phone, hint: 'Prefix for phone calls', onChanged: (v) => p.externalPrefix = v.trim()),
                  ]),
                  Section(
                    header: 'Multi Network',
                    footer: 'Only used when the server offers it. Leave on "This server\'s network" unless your ISSI belongs to another network.',
                    children: [
                      Tile(
                        title: 'Home network',
                        subtitle: p.homeMcc == 0 && p.homeMnc == 0 ? 'This server\'s network' : '${m.networkName(p.homeMcc, p.homeMnc)} · ${p.homeMcc}-${p.homeMnc}',
                        onTap: () async {
                          final picked = await pickHomeNetwork(ctx, m, (p.homeMcc, p.homeMnc));
                          if (picked != null) {
                            setState(() {
                              p.homeMcc = picked.$1;
                              p.homeMnc = picked.$2;
                            });
                          }
                        },
                      ),
                    ],
                  ),
                  if (showAdvanced)
                    Section(
                      header: 'Advanced',
                      footer: 'User-Agent sent on login. Leave empty for the normal one. '
                          'For testing against your own server only.',
                      children: [
                        FieldRow(
                          label: 'User-Agent',
                          translate: false,
                          initial: p.userAgent,
                          hint: 'TetraTerminal/$appVersion',
                          onChanged: (v) => p.userAgent = v.trim(),
                        ),
                      ],
                    ),
                  if (!isNew && m.settings.profiles.length > 1)
                    Section(children: [
                      Tile(title: 'Delete connection', destructive: true, onTap: () => Navigator.pop(ctx, 'delete')),
                    ]),
                  const SizedBox(height: 12),
                ]),
              ),
            ),
          ]),
        ),
      );
    }),
  );

  if (!context.mounted) return;
  if (saved == 'save') {
    await m.saveProfile(p);
  } else if (saved == 'delete' && existing != null) {
    final ok = await showActions<bool>(context,
        title: tr('Delete "{0}"?', [existing.displayName]), message: 'Its talkgroups and stored password are removed.', actions: const [
      SheetAction('Delete connection', true, destructive: true),
    ]);
    if (ok == true) await m.deleteProfile(existing);
  }
}

/// Home network picker: this server, a linked network, or MCC/MNC by hand.
Future<(int, int)?> pickHomeNetwork(BuildContext context, TerminalModel m, (int, int) current) async {
  final picked = await showActions<(int, int)>(context, title: 'Home network', message: 'The network your ISSI belongs to.', actions: [
    const SheetAction('This server\'s network', (0, 0)),
    for (final n in m.networks.where((n) => !n.own)) SheetAction('${n.name} (${n.mni})', (n.mcc, n.mnc)),
    const SheetAction('Enter MCC / MNC…', (-1, -1)),
  ]);
  if (picked != (-1, -1) || !context.mounted) return picked;
  var mcc = '${current.$1}', mnc = '${current.$2}';
  final ok = await showFormSheet(context, title: 'Home network', action: 'Done', fields: [
    FieldRow(label: 'MCC', initial: mcc, number: true, onChanged: (v) => mcc = v),
    FieldRow(label: 'MNC', initial: mnc, number: true, onChanged: (v) => mnc = v),
  ]);
  if (!ok) return null;
  return ((int.tryParse(mcc) ?? 0).clamp(0, 1023), (int.tryParse(mnc) ?? 0).clamp(0, 16383));
}

/// One row per profile: tap switches, the info button opens the editor.
class ProfileRow extends StatelessWidget {
  const ProfileRow({super.key, required this.m, required this.p});
  final TerminalModel m;
  final ConnectionProfile p;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = p.id == m.settings.activeId;
    return Tile(
      leading: Icon(active ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, color: active ? scheme.primary : scheme.outline),
      title: p.displayName,
      // Orange dot: this server uses a custom User-Agent (hidden testing field).
      titleBadge: p.userAgent.trim().isEmpty
          ? null
          : Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFFF9500), shape: BoxShape.circle)),
      subtitle: [if (p.issi > 0) 'ISSI ${p.issi}', if (p.talkgroups.isNotEmpty) tr('{0} groups', [p.talkgroups.length])].join(' · '),
      trailing: IconButton(
        tooltip: tr('Edit {0}', [p.displayName]),
        icon: Icon(CupertinoIcons.info_circle, color: scheme.primary),
        onPressed: () => editProfile(context, m, p),
      ),
      onTap: active
          ? () => editProfile(context, m, p)
          : () {
              Haptics.select();
              m.switchProfile(p.id);
            },
    );
  }
}
