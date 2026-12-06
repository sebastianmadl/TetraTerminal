import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/services/version.dart';

void main() {
  test('User-Agent version matches pubspec and tetra_core', () {
    final pub = RegExp(r'^version:\s*([0-9.]+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    final cargo = RegExp(r'^version\s*=\s*"([0-9.]+)"', multiLine: true).firstMatch(File('../tetra_core/Cargo.toml').readAsStringSync())!.group(1);
    expect(appVersion, pub);
    expect(cargo, pub);
    expect(userAgent, 'TetraTerminal/$pub');
  });

  test('the current version is on top of the changelog and of the news section in the README', () {
    final changelog = File('../CHANGELOG.md').readAsStringSync();
    expect(RegExp(r'^## ([0-9.]+)', multiLine: true).firstMatch(changelog)!.group(1), appVersion);
    final readme = File('../README.md').readAsStringSync();
    final news = readme.substring(readme.indexOf("## What's new"));
    expect(RegExp(r'^### ([0-9.]+)', multiLine: true).firstMatch(news)!.group(1), appVersion,
        reason: 'add the new version to "What\'s new" in README.md (three newest versions, short)');
    expect(readme.indexOf("## What's new"), lessThan(readme.indexOf('## What it does')));
  });
}
