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

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:path/path.dart' as p;

import 'cli.dart';

/// Environment variable that turns the update check off when set to anything
/// other than an empty string, `0` or `false`.
const String noUpdateCheckEnvVar = 'A2UI_NO_UPDATE_CHECK';

/// How the running `a2ui` was installed.
enum InstallMethod {
  /// A standalone binary compiled with a `CLI_VERSION` define.
  releaseBinary,

  /// `dart install a2ui_cli`.
  dartInstall,

  /// `dart pub global activate a2ui_cli`.
  pubGlobalActivate,

  /// Anything else, such as `dart run` in a source checkout.
  unknown,
}

/// Detects the [InstallMethod] from where the running program lives.
///
/// [hasVersionDefine] says whether the program was compiled with the
/// `CLI_VERSION` define. [script] is the program's script URI and
/// [resolvedExecutable] the path of its executable with links resolved.
InstallMethod detectInstallMethod({
  required bool hasVersionDefine,
  Uri? script,
  String? resolvedExecutable,
}) {
  final List<String> executable =
      resolvedExecutable?.split(RegExp(r'[/\\]')) ?? const [];
  if (hasVersionDefine && _isReleaseBinaryExecutable(executable)) {
    return InstallMethod.releaseBinary;
  }
  if (script != null && _isHostedGlobalActivation(script)) {
    return InstallMethod.pubGlobalActivate;
  }
  final int bundles = executable.indexOf('app-bundles');
  if (bundles >= 0 &&
      bundles + 2 < executable.length &&
      executable[bundles + 2] == 'hosted') {
    return InstallMethod.dartInstall;
  }
  return InstallMethod.unknown;
}

/// Whether the last of [executableSegments] matches the binary name written by
/// the install script (`a2ui` or `a2ui.exe`).
bool _isReleaseBinaryExecutable(List<String> executableSegments) {
  if (executableSegments.isEmpty) {
    return false;
  }
  final String name = executableSegments.last.toLowerCase();
  return name == 'a2ui' || name == 'a2ui.exe';
}

/// Whether [script] is the snapshot of a package that
/// `dart pub global activate` installed from a package repository.
///
/// The snapshot is `<pub cache>/global_packages/<package>/bin/<name>`, and
/// the `pubspec.lock` beside `bin` gives the package's source: `hosted` for
/// a package repository, `git` or `path` otherwise.
bool _isHostedGlobalActivation(Uri script) {
  if (!script.isScheme('file')) {
    return false;
  }
  try {
    final String package = p.dirname(p.dirname(script.toFilePath()));
    if (p.basename(p.dirname(package)) != 'global_packages') {
      return false;
    }
    final List<String> lock = io.File(p.join(package, 'pubspec.lock'))
        .readAsLinesSync();
    final int entry = lock.indexWhere(
      (String line) => line.trimRight() == '  ${p.basename(package)}:',
    );
    if (entry < 0) {
      return false;
    }
    for (final String line in lock.skip(entry + 1)) {
      if (!line.startsWith('    ')) {
        break;
      }
      if (line.trimRight() == '    source: hosted') {
        return true;
      }
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// The [InstallMethod] of the running process.
InstallMethod currentInstallMethod() => detectInstallMethod(
  hasVersionDefine: const bool.hasEnvironment('CLI_VERSION'),
  script: io.Platform.script,
  resolvedExecutable: io.Platform.resolvedExecutable,
);

/// URL of the script that installs a release binary.
String installScriptUrl({required bool isWindows}) =>
    'https://raw.githubusercontent.com/a2ui-project/a2ui/main/scripts/public/'
    'install_cli.${isWindows ? 'ps1' : 'sh'}';

/// The command a user types to update an installation made with [method], or
/// `null` for [InstallMethod.unknown].
///
/// A non-null [installDirectory] is passed to the install script as
/// `A2UI_INSTALL_DIR`, so that the script replaces a release binary that is
/// not in its default directory.
String? updateCommandFor(
  InstallMethod method, {
  required bool isWindows,
  String? installDirectory,
}) {
  switch (method) {
    case InstallMethod.releaseBinary when isWindows:
      final run = 'irm ${installScriptUrl(isWindows: true)} | iex';
      return installDirectory == null
          ? run
          : '\$env:A2UI_INSTALL_DIR = ${_quotePowerShell(installDirectory)}; '
                '$run';
    case InstallMethod.releaseBinary:
      final shell = installDirectory == null
          ? 'sh'
          : 'A2UI_INSTALL_DIR=${_quotePosix(installDirectory)} sh';
      return 'curl -fsSL ${installScriptUrl(isWindows: false)} | $shell';
    case InstallMethod.dartInstall:
      return 'dart install a2ui_cli';
    case InstallMethod.pubGlobalActivate:
      return 'dart pub global activate a2ui_cli';
    case InstallMethod.unknown:
      return null;
  }
}

/// [text] as one single-quoted word of a POSIX shell.
String _quotePosix(String text) => "'${text.replaceAll("'", r"'\''")}'";

/// [text] as a single-quoted PowerShell string.
String _quotePowerShell(String text) => "'${text.replaceAll("'", "''")}'";

/// Whether a copy installed with [method] has to be updated by hand, because
/// `a2ui update` cannot do it.
///
/// On Windows, `dart install` cannot replace an executable that is running:
/// it removes the launcher from `PATH` and then fails to delete the old
/// executable, which leaves no working `a2ui`.
bool mustUpdateByHand(InstallMethod method, {required bool isWindows}) =>
    method == InstallMethod.dartInstall && isWindows;

/// The directory that holds [executable] when the install script would not
/// install there by default, or `null` when it would.
///
/// The script's default directory is `$XDG_BIN_HOME` or `$HOME/.local/bin`,
/// and `%LOCALAPPDATA%\Programs\a2ui\bin` on Windows.
String? customInstallDirectory(
  String executable,
  Map<String, String> environment, {
  required bool isWindows,
}) {
  String variable(String name) => (environment[name] ?? '').trim();

  final p.Context path = isWindows ? p.windows : p.posix;
  final String defaultDirectory;
  if (isWindows) {
    defaultDirectory = variable('LOCALAPPDATA').isEmpty
        ? ''
        : path.join(variable('LOCALAPPDATA'), 'Programs', 'a2ui', 'bin');
  } else if (variable('XDG_BIN_HOME').isNotEmpty) {
    defaultDirectory = variable('XDG_BIN_HOME');
  } else {
    defaultDirectory = variable('HOME').isEmpty
        ? ''
        : path.join(variable('HOME'), '.local', 'bin');
  }

  final String directory = path.dirname(executable);
  if (defaultDirectory.isNotEmpty &&
      path.equals(_resolveLinks(defaultDirectory), directory)) {
    return null;
  }
  return directory;
}

String _resolveLinks(String directory) {
  try {
    return io.Directory(directory).resolveSymbolicLinksSync();
  } on io.FileSystemException {
    return directory;
  }
}

/// Checks at most once a day whether a newer `a2ui` release exists and builds
/// the notice that tells the user how to update.
///
/// Call [start] before running the command and [finish] after it. Neither
/// throws.
final class UpdateCheck {
  /// GitHub API root of the repository whose `cli-v*` tags name the releases.
  static final Uri defaultRepositoryApi = Uri.parse(
    'https://api.github.com/repos/a2ui-project/a2ui',
  );

  /// Minimum time between two requests, and between two notices.
  static const Duration interval = Duration(hours: 24);

  /// Version of the running CLI.
  final String currentVersion;

  /// How the running CLI was installed.
  final InstallMethod installMethod;

  /// Whether the state file lives under `%APPDATA%` and the notice names the
  /// command for Windows.
  final bool isWindows;

  /// GitHub API root of the repository that is asked.
  final Uri repositoryApi;

  /// Upper bound on the requests of one check together, including connecting
  /// and reading the bodies.
  final Duration timeout;

  final bool _allowed;
  final io.File? _stateFile;
  final DateTime Function() _clock;

  _State _state = const _State();
  bool _started = false;
  Future<String?>? _request;

  /// Creates a check for a CLI at [currentVersion].
  ///
  /// [environment] supplies [noUpdateCheckEnvVar], `CI` and the home
  /// directory (`HOME`, or `APPDATA` when [isWindows]).
  UpdateCheck({
    required this.currentVersion,
    required this.installMethod,
    required Map<String, String> environment,
    required bool stderrHasTerminal,
    required this.isWindows,
    Uri? repositoryApi,
    this.timeout = const Duration(milliseconds: 1500),
    DateTime Function()? clock,
  }) : repositoryApi = repositoryApi ?? defaultRepositoryApi,
       _clock = clock ?? DateTime.now,
       _stateFile = _resolveStateFile(environment, isWindows: isWindows),
       _allowed =
           stderrHasTerminal &&
           installMethod != InstallMethod.unknown &&
           !_isSet(environment[noUpdateCheckEnvVar]) &&
           !_isSet(environment['CI']) &&
           _Version.tryParse(currentVersion) != null;

  /// Creates a check for the running process.
  factory UpdateCheck.forCurrentProcess() => UpdateCheck(
    currentVersion: packageVersion,
    installMethod: currentInstallMethod(),
    environment: io.Platform.environment,
    stderrHasTerminal: io.stderr.hasTerminal,
    isWindows: io.Platform.isWindows,
  );

  /// Whether this invocation may request the tag list and print a notice.
  ///
  /// False when [noUpdateCheckEnvVar] or `CI` is set, when standard error is
  /// not a terminal, for [InstallMethod.unknown], when [currentVersion] is
  /// not a plain `X.Y.Z` version, and when the user's home directory cannot
  /// be found.
  bool get isEnabled => _allowed && _stateFile != null;

  /// Sends the request for the tag list when one is due, without waiting for
  /// the response.
  ///
  /// A request is due when [isEnabled] and the last one was made at least
  /// [interval] ago. The time of the request is saved before it is sent, so
  /// a failed request is not repeated until the next interval.
  void start() {
    final io.File? file = _stateFile;
    if (!isEnabled || _started || file == null) {
      return;
    }
    _started = true;
    try {
      _state = _readState(file);
      final DateTime now = _clock().toUtc();
      if (!_isDue(_state.lastChecked, now)) {
        return;
      }
      _state = _state.copyWith(lastChecked: now);
      if (!_writeState(file, _state)) {
        return;
      }
      _request = _fetchNewestRelease();
    } catch (_) {
      // The check must never affect the command.
    }
  }

  /// Waits for the request sent by [start], if any, and returns the notice to
  /// print on standard error, or `null`.
  ///
  /// A notice is returned when the newest known release is newer than
  /// [currentVersion], no notice was returned in the last [interval], and
  /// the time of this notice could be saved.
  Future<String?> finish() async {
    final io.File? file = _stateFile;
    if (!_started || file == null) {
      return null;
    }
    try {
      final String? fetched = await _request;
      final String? newest = fetched ?? _state.latestVersion;
      final DateTime now = _clock().toUtc();
      final bool notify =
          newest != null &&
          _isNewer(newest, currentVersion) &&
          _isDue(_state.lastNotified, now);
      if (fetched != null || notify) {
        _state = _state.copyWith(
          latestVersion: newest,
          lastNotified: notify ? now : null,
        );
        if (!_writeState(file, _state) && notify) {
          return null;
        }
      }
      if (!notify) {
        return null;
      }
      final String? command =
          mustUpdateByHand(installMethod, isWindows: isWindows)
          ? updateCommandFor(installMethod, isWindows: isWindows)
          : 'a2ui update';
      return '\n'
          'A2UI CLI update available: $currentVersion \u2192 $newest\n'
          'To update, run: $command\n'
          'To turn off this check, set $noUpdateCheckEnvVar=1.';
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchNewestRelease() => fetchNewestRelease(
    currentVersion: currentVersion,
    repositoryApi: repositoryApi,
    timeout: timeout,
  );
}

/// Asks [repositoryApi] for the newest published `cli-vX.Y.Z` release when a
/// tag is newer than [currentVersion], or the highest `X.Y.Z` tag otherwise.
///
/// Returns `null` on timeout, network error, unexpected response, or when the
/// highest tag newer than [currentVersion] has no published stable release.
Future<String?> fetchNewestRelease({
  required String currentVersion,
  Uri? repositoryApi,
  Duration timeout = const Duration(milliseconds: 1500),
}) async {
  final Uri api = repositoryApi ?? UpdateCheck.defaultRepositoryApi;
  final client = io.HttpClient()
    // GitHub rejects requests without a User-Agent. This one names no
    // version or platform.
    ..userAgent = 'a2ui-cli'
    ..connectionTimeout = timeout;
  try {
    return await _requestNewestRelease(
      client,
      repositoryApi: api,
      currentVersion: currentVersion,
    ).timeout(timeout);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Whether [candidate] is strictly newer than [current] when both are plain
/// `X.Y.Z` versions.
bool isNewerRelease(String candidate, String current) =>
    _isNewer(candidate, current);

/// Whether [version] is a plain `X.Y.Z` release version.
bool isReleaseVersion(String version) => _Version.tryParse(version) != null;

Future<String?> _requestNewestRelease(
  io.HttpClient client, {
  required Uri repositoryApi,
  required String currentVersion,
}) async {
  final String? newestTag = _newestRelease(
    await _getJson(client, '$repositoryApi/git/matching-refs/tags/cli-v'),
  );
  if (newestTag == null || !_isNewer(newestTag, currentVersion)) {
    return newestTag;
  }
  // A tag is pushed before its release is published, and the update
  // commands install published releases.
  final Object? release = await _getJson(
    client,
    '$repositoryApi/releases/tags/cli-v$newestTag',
  );
  final bool isPublished =
      release is Map<String, Object?> &&
      release['draft'] == false &&
      release['prerelease'] == false;
  return isPublished ? newestTag : null;
}

/// The decoded JSON body of a GET to [url], or `null` when the status is
/// not 200.
Future<Object?> _getJson(io.HttpClient client, String url) async {
  final io.HttpClientRequest request = await client.getUrl(Uri.parse(url));
  request.headers.set(
    io.HttpHeaders.acceptHeader,
    'application/vnd.github+json',
  );
  final io.HttpClientResponse response = await request.close();
  if (response.statusCode != io.HttpStatus.ok) {
    return null;
  }
  return jsonDecode(await response.transform(utf8.decoder).join());
}

const String _tagRefPrefix = 'refs/tags/cli-v';

/// The highest `X.Y.Z` version among the `refs/tags/cli-vX.Y.Z` entries of a
/// decoded tag list, or `null` when there is none.
String? _newestRelease(Object? decodedTagList) {
  if (decodedTagList is! List<Object?>) {
    return null;
  }
  _Version? newest;
  for (final Object? entry in decodedTagList) {
    if (entry is! Map<String, Object?>) {
      continue;
    }
    final Object? ref = entry['ref'];
    if (ref is! String || !ref.startsWith(_tagRefPrefix)) {
      continue;
    }
    final _Version? version = _Version.tryParse(
      ref.substring(_tagRefPrefix.length),
    );
    if (version != null && (newest == null || version.compareTo(newest) > 0)) {
      newest = version;
    }
  }
  return newest?.toString();
}

bool _isNewer(String candidate, String current) {
  final _Version? candidateVersion = _Version.tryParse(candidate);
  final _Version? currentVersion = _Version.tryParse(current);
  return candidateVersion != null &&
      currentVersion != null &&
      candidateVersion.compareTo(currentVersion) > 0;
}

bool _isDue(DateTime? last, DateTime now) =>
    last == null ||
    now.isBefore(last) ||
    now.difference(last) >= UpdateCheck.interval;

bool _isSet(String? value) {
  final String normalized = (value ?? '').trim().toLowerCase();
  return normalized.isNotEmpty && normalized != '0' && normalized != 'false';
}

/// `~/.a2ui/cache/update_check.json`, or
/// `%APPDATA%\a2ui\cache\update_check.json` on Windows. `null` when the home
/// variable is unset or names a directory that does not exist.
io.File? _resolveStateFile(
  Map<String, String> environment, {
  required bool isWindows,
}) {
  final String home = (environment[isWindows ? 'APPDATA' : 'HOME'] ?? '')
      .trim();
  if (home.isEmpty || !io.Directory(home).existsSync()) {
    return null;
  }
  return io.File(
    p.join(home, isWindows ? 'a2ui' : '.a2ui', 'cache', 'update_check.json'),
  );
}

_State _readState(io.File file) {
  try {
    final Object? decoded = jsonDecode(file.readAsStringSync());
    if (decoded is Map<String, Object?>) {
      return _State.fromJson(decoded);
    }
  } catch (_) {
    // A missing or unreadable file means nothing is known yet.
  }
  return const _State();
}

bool _writeState(io.File file, _State state) {
  try {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(state.toJson()));
    return true;
  } catch (_) {
    return false;
  }
}

/// What the state file holds.
final class _State {
  /// When the tag list was last requested.
  final DateTime? lastChecked;

  /// Newest release seen in a response.
  final String? latestVersion;

  /// When a notice was last returned.
  final DateTime? lastNotified;

  const _State({this.lastChecked, this.latestVersion, this.lastNotified});

  factory _State.fromJson(Map<String, Object?> json) {
    DateTime? time(String key) {
      final Object? value = json[key];
      return value is String ? DateTime.tryParse(value)?.toUtc() : null;
    }

    final Object? latest = json['latest_version'];
    return _State(
      lastChecked: time('last_checked'),
      latestVersion: latest is String ? latest : null,
      lastNotified: time('last_notified'),
    );
  }

  /// A copy in which each non-null argument replaces the stored value.
  _State copyWith({
    DateTime? lastChecked,
    String? latestVersion,
    DateTime? lastNotified,
  }) => _State(
    lastChecked: lastChecked ?? this.lastChecked,
    latestVersion: latestVersion ?? this.latestVersion,
    lastNotified: lastNotified ?? this.lastNotified,
  );

  Map<String, Object?> toJson() => {
    'last_checked': ?lastChecked?.toIso8601String(),
    'latest_version': ?latestVersion,
    'last_notified': ?lastNotified?.toIso8601String(),
  };
}

/// A release version of the form `X.Y.Z`.
final class _Version implements Comparable<_Version> {
  static final RegExp _pattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');

  final int major;
  final int minor;
  final int patch;

  const _Version(this.major, this.minor, this.patch);

  /// Parses [text], or returns `null` when it is not exactly `X.Y.Z`. A
  /// version with a pre-release or build suffix is not a release version.
  static _Version? tryParse(String text) {
    final RegExpMatch? match = _pattern.firstMatch(text);
    if (match == null) {
      return null;
    }
    final int? major = int.tryParse(match.group(1)!);
    final int? minor = int.tryParse(match.group(2)!);
    final int? patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) {
      return null;
    }
    return _Version(major, minor, patch);
  }

  @override
  int compareTo(_Version other) {
    if (major != other.major) {
      return major.compareTo(other.major);
    }
    if (minor != other.minor) {
      return minor.compareTo(other.minor);
    }
    return patch.compareTo(other.patch);
  }

  @override
  String toString() => '$major.$minor.$patch';
}
