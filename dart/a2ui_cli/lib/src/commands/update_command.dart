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

import 'dart:io' as io;

import 'package:args/command_runner.dart';

import '../cli.dart';
import '../update_check.dart';

/// Returns the newest available `X.Y.Z` release version, or `null` when it
/// cannot be determined.
typedef LatestReleaseFetcher = Future<String?> Function();

/// Runs [executable] with [arguments] and completes with its exit code.
///
/// [environment] is added to the environment of this process.
typedef ProcessRunner = Future<int> Function(
  String executable,
  List<String> arguments, {
  required Map<String, String> environment,
});

/// CLI command that installs the newest release of `a2ui` over the running
/// copy, the way that copy was installed.
class UpdateCommand extends Command<int> {
  /// Output sink for usage messages.
  final StringSink outSink;

  /// Error sink for the reason an update did not happen.
  final StringSink errSink;

  /// How the copy to update was installed.
  final InstallMethod installMethod;

  /// Directory of the release binary to update when the install script would
  /// not install there by default.
  final String? installDirectory;

  /// Whether to update with the commands for Windows.
  final bool isWindows;

  /// Version of the running copy.
  final String currentVersion;

  /// Optional lookup for the newest available release version.
  final LatestReleaseFetcher? fetchLatestRelease;

  final String _installScript;
  final ProcessRunner _runProcess;

  @override
  final String name = 'update';

  @override
  final String description =
      'Updates a2ui to the newest release.\n'
      '\n'
      'For a standalone binary, does nothing when already on the newest\n'
      'release and otherwise runs the install script. For an install from\n'
      'pub.dev, runs "dart install" or "dart pub global activate".';

  @override
  String get invocation => '${runner!.executableName} $name';

  @override
  bool get takesArguments => false;

  /// Creates an [UpdateCommand].
  ///
  /// [installScript] is the URL of the script that installs a release binary.
  /// [runProcess] defaults to running the process on the terminal of this
  /// one. For a release binary, when [fetchLatestRelease] is supplied and
  /// [currentVersion] is a plain `X.Y.Z` version, the command skips updating
  /// if the returned version is not newer than [currentVersion].
  UpdateCommand({
    required this.installMethod,
    this.installDirectory,
    required this.isWindows,
    this.currentVersion = packageVersion,
    StringSink? outSink,
    StringSink? errSink,
    String? installScript,
    ProcessRunner? runProcess,
    this.fetchLatestRelease,
  }) : outSink = outSink ?? io.stdout,
       errSink = errSink ?? io.stderr,
       _installScript = installScript ?? installScriptUrl(isWindows: isWindows),
       _runProcess = runProcess ?? _runOnTerminal;

  /// Creates an [UpdateCommand] that updates the running process's copy.
  factory UpdateCommand.forCurrentProcess({
    StringSink? outSink,
    StringSink? errSink,
  }) {
    final InstallMethod installMethod = currentInstallMethod();
    return UpdateCommand(
      installMethod: installMethod,
      installDirectory: installMethod == InstallMethod.releaseBinary
          ? customInstallDirectory(
              io.Platform.resolvedExecutable,
              io.Platform.environment,
              isWindows: io.Platform.isWindows,
            )
          : null,
      isWindows: io.Platform.isWindows,
      outSink: outSink,
      errSink: errSink,
      fetchLatestRelease: installMethod == InstallMethod.releaseBinary
          ? () => fetchNewestRelease(
              currentVersion: packageVersion,
              timeout: const Duration(seconds: 5),
            )
          : null,
    );
  }

  @override
  void printUsage() {
    outSink.writeln(usage);
  }

  @override
  Future<int> run() async {
    final String? byHand = updateCommandFor(
      installMethod,
      isWindows: isWindows,
      installDirectory: installDirectory,
    );
    if (byHand == null) {
      errSink.writeln(
        'Error: This copy of a2ui was not installed with the install '
        'script, "dart install" or "dart pub global activate", so it cannot '
        'update itself.',
      );
      return 1;
    }

    if (installMethod == InstallMethod.releaseBinary &&
        fetchLatestRelease != null &&
        isReleaseVersion(currentVersion)) {
      final String? latest = await fetchLatestRelease!();
      if (latest != null && !isNewerRelease(latest, currentVersion)) {
        if (latest == currentVersion) {
          outSink.writeln('a2ui is already up to date ($currentVersion).');
        } else {
          outSink.writeln(
            'a2ui $currentVersion is already up to date '
            '(newest release is $latest).',
          );
        }
        return 0;
      }
    }

    final _Invocation? invocation = _invocation();
    if (invocation == null) {
      errSink
        ..writeln(
          'Error: On Windows, "dart install" cannot replace a2ui while a2ui '
          'is running.',
        )
        ..writeln('To update, run:')
        ..writeln('  $byHand');
      return 1;
    }

    try {
      final int exitCode = await _runProcess(
        invocation.executable,
        invocation.arguments,
        environment: invocation.environment,
      );
      if (exitCode == 0) {
        return 0;
      }
      errSink.writeln('Error: The update failed with exit code $exitCode.');
    } on io.ProcessException catch (e) {
      errSink.writeln('Error: Could not run ${e.executable}: ${e.message}');
    }
    errSink
      ..writeln('To update by hand, run:')
      ..writeln('  $byHand');
    return 1;
  }

  /// The process that updates the installation, or `null` when this command
  /// cannot update it.
  _Invocation? _invocation() {
    if (mustUpdateByHand(installMethod, isWindows: isWindows)) {
      return null;
    }
    switch (installMethod) {
      case InstallMethod.releaseBinary:
        return (
          executable: isWindows ? 'powershell' : 'sh',
          arguments: isWindows
              ? ['-NoProfile', '-Command', 'irm $_installScript | iex']
              : ['-c', _downloadThenRun, 'sh', _installScript],
          // Empty values keep the script's default directory, repository and
          // latest-release lookup even when the user's environment sets these
          // variables. Clearing PSModulePath on Windows avoids inheriting
          // PowerShell 7 module paths into Windows PowerShell 5.1 when invoked
          // from pwsh. A2UI_SKIP_CHECKSUM stays passed through on purpose.
          environment: {
            'A2UI_INSTALL_DIR': installDirectory ?? '',
            'A2UI_REPO': '',
            'A2UI_VERSION': '',
            if (isWindows) 'PSModulePath': '',
          },
        );
      case InstallMethod.dartInstall:
        return _dart(['install', 'a2ui_cli']);
      case InstallMethod.pubGlobalActivate:
        return _dart(['pub', 'global', 'activate', 'a2ui_cli']);
      case InstallMethod.unknown:
        return null;
    }
  }

  _Invocation _dart(List<String> arguments) => (
    // On Windows the Flutter SDK provides `dart` as a batch file, which only
    // a shell can start.
    executable: isWindows ? 'cmd' : 'dart',
    arguments: isWindows ? ['/c', 'dart', ...arguments] : arguments,
    environment: const {},
  );
}

typedef _Invocation = ({
  String executable,
  List<String> arguments,
  Map<String, String> environment,
});

/// Shell commands that download the script at `$1` and then run it.
///
/// `curl | sh` would exit with 0 when the download fails, and would run the
/// start of a script whose download broke off.
///
/// The Dart VM ignores SIGPIPE, and so does every process it starts. A
/// pipeline of the script whose reader exits first, such as `... | grep -q`,
/// would then print "Broken pipe" errors. A shell cannot stop ignoring a
/// signal that it was started with, so perl does that where it is installed.
const String _downloadThenRun = r'''
script=$(curl -fsSL "$1") || exit
if command -v perl >/dev/null 2>&1; then
  exec perl -e '$SIG{PIPE} = "DEFAULT"; exec "sh", "-c", @ARGV' "$script"
fi
exec sh -c "$script"
''';

Future<int> _runOnTerminal(
  String executable,
  List<String> arguments, {
  required Map<String, String> environment,
}) async {
  final io.Process process = await io.Process.start(
    executable,
    arguments,
    environment: environment,
    mode: io.ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}
