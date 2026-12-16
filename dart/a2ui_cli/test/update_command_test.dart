// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:io';

import 'package:a2ui_cli/a2ui_cli.dart';
import 'package:a2ui_cli/src/commands/update_command.dart';
import 'package:a2ui_cli/src/update_check.dart';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _scripts =
    'https://raw.githubusercontent.com/a2ui-project/a2ui/main/scripts/public';

void main() {
  late StringBuffer out;
  late StringBuffer err;

  /// Runs `a2ui update` followed by [arguments] on [command].
  Future<int?> run(UpdateCommand command, [List<String> arguments = const []]) {
    final runner = CommandRunner<int>('a2ui', 'Test runner.')
      ..addCommand(command);
    return runner.run(['update', ...arguments]);
  }

  setUp(() {
    out = StringBuffer();
    err = StringBuffer();
  });

  test('is a command of the CLI', () async {
    final out = StringBuffer();

    expect(await runCli(['update', '--help'], stdout: out, stderr: err), 0);
    expect(out.toString(), contains('Updates a2ui to the newest release.'));
    expect(out.toString(), contains('Usage: a2ui update\n'));
  });

  group('UpdateCommand', () {
    /// The executable and arguments of each process the command ran.
    late List<List<String>> started;

    /// What each of those processes got added to its environment.
    late List<Map<String, String>> environments;
    late Future<int> Function() exit;

    Future<int> runProcess(
      String executable,
      List<String> arguments, {
      required Map<String, String> environment,
    }) {
      started.add([executable, ...arguments]);
      environments.add(environment);
      return exit();
    }

    UpdateCommand newCommand({
      InstallMethod installMethod = InstallMethod.releaseBinary,
      String? installDirectory,
      bool isWindows = false,
      String currentVersion = '0.5.0',
      LatestReleaseFetcher? fetchLatestRelease,
    }) => UpdateCommand(
      installMethod: installMethod,
      installDirectory: installDirectory,
      isWindows: isWindows,
      currentVersion: currentVersion,
      outSink: out,
      errSink: err,
      runProcess: runProcess,
      fetchLatestRelease: fetchLatestRelease,
    );

    setUp(() {
      started = [];
      environments = [];
      exit = () async => 0;
    });

    test('downloads and runs the install script for a release binary in '
        "the script's default directory", () async {
      expect(await run(newCommand()), 0);

      final List<String> process = started.single;
      expect(process.sublist(0, 2), ['sh', '-c']);
      expect(process.sublist(3), ['sh', '$_scripts/install_cli.sh']);
      expect(environments, [
        {'A2UI_INSTALL_DIR': '', 'A2UI_REPO': '', 'A2UI_VERSION': ''},
      ]);
      expect(err.toString(), isEmpty);
    });

    test('passes the directory of a release binary that is anywhere '
        'else', () async {
      await run(newCommand(installDirectory: '/opt/tools'));

      expect(environments, [
        {'A2UI_INSTALL_DIR': '/opt/tools', 'A2UI_REPO': '', 'A2UI_VERSION': ''},
      ]);
    });

    test('runs the PowerShell install script on Windows', () async {
      await run(newCommand(installDirectory: r'D:\tools', isWindows: true));

      expect(started, [
        [
          'powershell',
          '-NoProfile',
          '-Command',
          'irm $_scripts/install_cli.ps1 | iex',
        ],
      ]);
      expect(environments, [
        {
          'A2UI_INSTALL_DIR': r'D:\tools',
          'A2UI_REPO': '',
          'A2UI_VERSION': '',
          'PSModulePath': '',
        },
      ]);
    });

    test('runs dart install for an install made with it', () async {
      await run(newCommand(installMethod: InstallMethod.dartInstall));

      expect(started, [
        ['dart', 'install', 'a2ui_cli'],
      ]);
      expect(environments, [<String, String>{}]);
    });

    test('on Windows, leaves an install made with dart install to the '
        'user', () async {
      expect(
        await run(
          newCommand(installMethod: InstallMethod.dartInstall, isWindows: true),
        ),
        1,
      );

      expect(started, isEmpty);
      expect(
        err.toString(),
        'Error: On Windows, "dart install" cannot replace a2ui while a2ui is '
        'running.\n'
        'To update, run:\n'
        '  dart install a2ui_cli\n',
      );
    });

    test('activates the package again for a globally activated '
        'package', () async {
      await run(newCommand(installMethod: InstallMethod.pubGlobalActivate));
      await run(
        newCommand(
          installMethod: InstallMethod.pubGlobalActivate,
          isWindows: true,
        ),
      );

      expect(started, [
        ['dart', 'pub', 'global', 'activate', 'a2ui_cli'],
        ['cmd', '/c', 'dart', 'pub', 'global', 'activate', 'a2ui_cli'],
      ]);
      expect(environments, [<String, String>{}, <String, String>{}]);
    });

    test('runs nothing for an unknown install method', () async {
      expect(await run(newCommand(installMethod: InstallMethod.unknown)), 1);

      expect(started, isEmpty);
      expect(err.toString(), contains('cannot update itself'));
    });

    test('names the command to run by hand when the update fails', () async {
      exit = () async => 22;

      expect(await run(newCommand(installDirectory: '/opt/tools')), 1);
      expect(
        err.toString(),
        'Error: The update failed with exit code 22.\n'
        'To update by hand, run:\n'
        "  curl -fsSL $_scripts/install_cli.sh | A2UI_INSTALL_DIR='/opt/tools' sh\n",
      );
    });

    test('names the command to run by hand when dart cannot be '
        'started', () async {
      exit = () => throw const ProcessException(
        'dart',
        ['install', 'a2ui_cli'],
        'No such file or directory',
        2,
      );

      expect(
        await run(newCommand(installMethod: InstallMethod.dartInstall)),
        1,
      );
      expect(
        err.toString(),
        'Error: Could not run dart: No such file or directory\n'
        'To update by hand, run:\n'
        '  dart install a2ui_cli\n',
      );
    });

    test('rejects arguments', () async {
      await expectLater(
        run(newCommand(), ['0.5.0']),
        throwsA(isA<UsageException>()),
      );
      expect(started, isEmpty);
    });

    test('skips updating when already on the newest release', () async {
      expect(
        await run(
          newCommand(
            currentVersion: '0.7.0',
            fetchLatestRelease: () async => '0.7.0',
          ),
        ),
        0,
      );
      expect(started, isEmpty);
      expect(out.toString(), 'a2ui is already up to date (0.7.0).\n');
      expect(err.toString(), isEmpty);
    });

    test('skips updating when newer than the newest release', () async {
      expect(
        await run(
          newCommand(
            currentVersion: '0.8.0',
            fetchLatestRelease: () async => '0.7.0',
          ),
        ),
        0,
      );
      expect(started, isEmpty);
      expect(
        out.toString(),
        'a2ui 0.8.0 is already up to date (newest release is 0.7.0).\n',
      );
      expect(err.toString(), isEmpty);
    });

    test('updates when a newer release is available', () async {
      expect(
        await run(
          newCommand(
            currentVersion: '0.6.0',
            fetchLatestRelease: () async => '0.7.0',
          ),
        ),
        0,
      );
      expect(started, hasLength(1));
    });

    test('falls back to updating when the latest release cannot be '
        'determined', () async {
      expect(
        await run(
          newCommand(
            currentVersion: '0.7.0',
            fetchLatestRelease: () async => null,
          ),
        ),
        0,
      );
      expect(started, hasLength(1));
    });

    test('does not check the latest release for a non-release '
        'version', () async {
      var checked = false;
      expect(
        await run(
          newCommand(
            currentVersion: '0.7.0-dev.1',
            fetchLatestRelease: () async {
              checked = true;
              return '0.7.0';
            },
          ),
        ),
        0,
      );
      expect(checked, isFalse);
      expect(started, hasLength(1));
    });

    test('does not check the latest release for an unknown install '
        'method', () async {
      var checked = false;
      expect(
        await run(
          newCommand(
            installMethod: InstallMethod.unknown,
            fetchLatestRelease: () async {
              checked = true;
              return '0.7.0';
            },
          ),
        ),
        1,
      );
      expect(checked, isFalse);
      expect(started, isEmpty);
    });

    test('does not check the latest release for pub.dev installs', () async {
      for (final InstallMethod method in [
        InstallMethod.dartInstall,
        InstallMethod.pubGlobalActivate,
      ]) {
        var checked = false;
        expect(
          await run(
            newCommand(
              installMethod: method,
              currentVersion: '0.7.0',
              fetchLatestRelease: () async {
                checked = true;
                return '0.7.0';
              },
            ),
          ),
          0,
        );
        expect(checked, isFalse);
      }
      expect(started, [
        ['dart', 'install', 'a2ui_cli'],
        ['dart', 'pub', 'global', 'activate', 'a2ui_cli'],
      ]);
    });

    test('on Windows, skips the latest-release check for dart install and '
        'leaves it to the user', () async {
      var checked = false;
      expect(
        await run(
          newCommand(
            installMethod: InstallMethod.dartInstall,
            isWindows: true,
            currentVersion: '0.7.0',
            fetchLatestRelease: () async {
              checked = true;
              return '0.7.0';
            },
          ),
        ),
        1,
      );
      expect(checked, isFalse);
      expect(started, isEmpty);
      expect(err.toString(), contains('dart install a2ui_cli'));
    });
  });

  group('UpdateCommand with a real shell', () {
    late Directory temp;
    late File seenInstallDirectory;

    /// The URL of an install script that records `A2UI_INSTALL_DIR` and
    /// exits with [exitCode].
    String installScript({int exitCode = 0}) {
      final script = File(p.join(temp.path, 'install_cli.sh'))
        ..writeAsStringSync(
          'printf %s "\${A2UI_INSTALL_DIR:-default}" '
          '> "${seenInstallDirectory.path}"\n'
          'exit $exitCode\n',
        );
      return script.uri.toString();
    }

    UpdateCommand newCommand({
      String? installDirectory,
      required String installScript,
    }) => UpdateCommand(
      installMethod: InstallMethod.releaseBinary,
      installDirectory: installDirectory,
      isWindows: false,
      errSink: err,
      installScript: installScript,
    );

    setUp(() {
      temp = Directory.systemTemp.createTempSync('a2ui_update_command_test');
      seenInstallDirectory = File(p.join(temp.path, 'install_directory'));
    });

    tearDown(() {
      temp.deleteSync(recursive: true);
    });

    test('runs the downloaded script with the install directory', () async {
      expect(
        await run(
          newCommand(
            installDirectory: '/opt/my tools',
            installScript: installScript(),
          ),
        ),
        0,
      );
      expect(seenInstallDirectory.readAsStringSync(), '/opt/my tools');
      expect(err.toString(), isEmpty);
    });

    test("leaves the script's default directory in effect", () async {
      await run(newCommand(installScript: installScript()));

      expect(seenInstallDirectory.readAsStringSync(), 'default');
    });

    test('fails when the script fails', () async {
      expect(
        await run(newCommand(installScript: installScript(exitCode: 3))),
        1,
      );
      expect(err.toString(), contains('failed with exit code 3.'));
    });

    test('fails when the script cannot be downloaded', () async {
      final missing = File(p.join(temp.path, 'missing.sh')).uri.toString();

      expect(await run(newCommand(installScript: missing)), 1);
      expect(err.toString(), contains('To update by hand, run:'));
    });

    test('lets SIGPIPE end the writer of a pipeline in the script', () async {
      final ProcessResult perl = Process.runSync('sh', [
        '-c',
        'command -v perl >/dev/null 2>&1',
      ]);
      if (perl.exitCode != 0) {
        markTestSkipped('needs perl');
        return;
      }
      final errors = File(p.join(temp.path, 'errors'));
      final script = File(
        p.join(temp.path, 'install_cli.sh'),
      )..writeAsStringSync('yes 2> "${errors.path}" | head -n 1 > /dev/null\n');

      expect(await run(newCommand(installScript: script.uri.toString())), 0);
      expect(errors.readAsStringSync(), isEmpty);
    });
  }, testOn: '!windows');
}
