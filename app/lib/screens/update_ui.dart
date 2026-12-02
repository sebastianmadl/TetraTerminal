import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_update.dart';
import '../ui/adaptive.dart';
import '../ui/l10n.dart';
import 'settings_screen.dart';

/// Reminder when a newer release is out: what is new, then Install, Later or
/// Skip this version.
Future<void> remindUpdate(BuildContext context, Release r) async {
  final u = AppUpdater.instance;
  final changes = r.changes;
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Update {0} available', [r.version])),
      content: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Installed: {0} ({1})', [u.installedVersion, tr(kindLabel(u.kind))])),
          if (changes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(tr('What is new'), style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(_plain(changes), style: const TextStyle(fontSize: 13)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 'skip'), child: const Tx('Skip')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'later'), child: const Tx('Later')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'install'), child: const Tx('Install')),
      ],
    ),
  );
  if (choice == 'skip') await u.skip(r.version);
  if (choice == 'install' && context.mounted) await runUpdate(context);
}

/// Markdown of the changelog as plain text for the dialog.
String _plain(String md) => md
    .replaceAll(RegExp(r'\*\*|`'), '')
    .replaceAllMapped(RegExp(r'^\s*[-*] ', multiLine: true), (_) => '• ')
    .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!);

/// Download with a progress dialog, then the system installer. The first
/// time Android must allow installs from this app; then the user comes back
/// and taps Install again.
Future<void> runUpdate(BuildContext context) async {
  final u = AppUpdater.instance;
  if (u.kind == null) {
    await launchUrl(Uri.parse(u.latest?.page ?? 'https://github.com/$updateRepo/releases'), mode: LaunchMode.externalApplication);
    return;
  }
  final allowed = await showDialog<bool>(
        context: context,
        builder: (ctx) => _PermissionGate(onAllowed: () => Navigator.pop(ctx, true)),
      ) ??
      false;
  if (!allowed || !context.mounted) return;
  showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const _Progress());
  await u.install();
  if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  if (u.state == UpdateState.failed && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Update failed: {0}', [u.error ?? '']))));
  }
}

/// Explains and opens "Install unknown apps" when it is still off; closes by
/// itself (onAllowed) as soon as it is allowed.
class _PermissionGate extends StatefulWidget {
  const _PermissionGate({required this.onAllowed});
  final VoidCallback onAllowed;
  @override
  State<_PermissionGate> createState() => _PermissionGateState();
}

class _PermissionGateState extends State<_PermissionGate> with WidgetsBindingObserver {
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recheck();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recheck();
  }

  Future<void> _recheck() async {
    var ok = false;
    try {
      ok = (await AppUpdater.instance.refreshBuild())?.canInstall ?? false;
    } catch (_) {}
    if (!mounted) return;
    if (ok) {
      widget.onAllowed();
    } else {
      setState(() => _checked = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checked) return const Center(child: CircularProgressIndicator());
    return AlertDialog(
      title: const Tx('Allow updates'),
      content: const Tx('Android asks once whether TETRA Terminal may install updates. '
          'Switch on "Allow from this source", then come back here.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Tx('Cancel')),
        FilledButton(onPressed: AppUpdater.instance.allowInstall, child: const Tx('Open settings')),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress();
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppUpdater.instance,
        builder: (context, _) {
          final u = AppUpdater.instance;
          final p = u.progress;
          return AlertDialog(
            title: Text(tr(u.state == UpdateState.installing ? 'Installing…' : 'Downloading {0}…', [u.latest?.version ?? ''])),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              LinearProgressIndicator(value: u.state == UpdateState.installing ? null : p),
              const SizedBox(height: 8),
              Text(p == null ? '' : '${(p * 100).round()} %', textAlign: TextAlign.end),
            ]),
          );
        },
      );
}

/// Status line for the settings menu.
String updateSummary(AppUpdater u) {
  final r = u.latest;
  if (u.state == UpdateState.checking) return tr('Checking…');
  if (r != null && u.hasUpdate) return tr('Update {0} available', [r.version]);
  return '${u.installedVersion} · ${tr(kindLabel(u.kind))}';
}

/// Settings > App update (Android).
class UpdateSettings extends StatelessWidget {
  const UpdateSettings({super.key});
  @override
  Widget build(BuildContext context) => SettingsPage(
        title: 'App update',
        builder: (context, m, s, set) => [
          ListenableBuilder(
            listenable: AppUpdater.instance,
            builder: (context, _) {
              final u = AppUpdater.instance;
              final r = u.latest;
              final last = u.lastCheck;
              String? status;
              if (u.state == UpdateState.failed) {
                status = tr('Update failed: {0}', [u.error ?? '']);
              } else if (u.state == UpdateState.upToDate) {
                status = tr('Up to date');
              } else if (last != null) {
                status = tr('Last checked {0}', ['${last.day}.${last.month}. ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}']);
              }
              return Column(children: [
                Section(
                  footer: u.kind == null
                      ? 'This build cannot update itself. Install a release from GitHub once; it updates itself from then on.'
                      : 'Updates come from the GitHub releases and are checked against their checksums. The app loads the file that matches this installation, so a PoC radio stays on the PoC version.',
                  children: [
                    Tile(title: 'Installed', subtitle: '${u.installedVersion} · ${tr(kindLabel(u.kind))}'),
                    if (r != null && u.hasUpdate)
                      Tile(
                        title: tr('Version {0}', [r.version]),
                        subtitle: tr('available'),
                        leading: const Icon(CupertinoIcons.arrow_down_circle_fill, color: Color(0xFF34A853)),
                        trailing: FilledButton(onPressed: u.busy ? null : () => runUpdate(context), child: const Tx('Install')),
                      )
                    else
                      Tile(
                        title: 'Check for updates',
                        subtitle: status,
                        trailing: u.busy
                            ? const Padding(padding: EdgeInsets.only(right: 8), child: CupertinoActivityIndicator())
                            : TextButton(onPressed: u.check, child: const Tx('Check now')),
                      ),
                  ],
                ),
                Section(children: [
                  SwitchRow(title: 'Remind me of updates', subtitle: 'When the app starts, at most every 12 hours', value: u.auto, onChanged: u.setAuto),
                ]),
              ]);
            },
          ),
        ],
      );
}
