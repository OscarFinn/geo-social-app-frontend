/// Enforces the zone/dependency and naming rules from `ARCHITECTURE.md` by
/// walking `lib/` and parsing imports and top-level provider declarations
/// (line/regex parsing, no analyzer dependency). Each rule's sanctioned
/// exceptions live in a named const below: shrink a list and its check
/// tightens itself.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// core/ files sanctioned to import features/, mapped to the exact imports
/// each is allowed. Empty means core/ is fully features-free.
const Map<String, Set<String>> _coreImportingFeaturesAllowlist = {
  'core/stats/post_stats_provider.dart': {'features/posts/posts_api.dart'},
};

/// Directories pure Dart is supposed to own outright — no Flutter, no
/// Riverpod, no dio (see ARCHITECTURE.md's `core/` table). Matched by
/// lib-relative path prefix, so `core/engines/` covers its subdirectories
/// too.
const List<String> _pureDirPrefixes = [
  'core/codec/',
  'core/models/',
  'core/utils/',
  'core/engines/',
];

const List<String> _bannedPurePackages = [
  'package:flutter/',
  'package:flutter_riverpod/',
  'package:riverpod/',
  'package:dio/',
];

/// Known violations, not sanctioned exceptions — a bug list, separate from
/// the allowlists above. `dart:ui` is deliberately not banned: the engines
/// use its geometry primitives (`Offset`/`Rect`/`Size`) throughout. Empty
/// means every pure-directory file is clean.
const Map<String, Set<String>> _pureDirBannedPackageViolations = {};

/// ui/ files sanctioned to declare a provider inline, mapped to the names
/// each declares. Empty means no ui/ file declares a provider.
const Map<String, Set<String>> _providerInUiAllowlist = {};

/// System nouns a provider name may lead with — the app's vocabulary of
/// systems, one prefix per system. `compose` and `focal` name target
/// systems whose current providers don't yet lead with them. Edit like any
/// tunable: adding a system here is the deliberate act that admits it.
const List<String> _systemPrefixRegistry = [
  'auth',
  'camera',
  'cluster',
  'comment',
  'compose',
  'draft',
  'drill',
  'filter',
  'focal',
  'friend',
  'location',
  'map',
  'me',
  'network',
  'panel',
  'post',
  'relationship',
  'router',
  'user',
];

/// Provider names not yet led by a registered system prefix — the Naming
/// scheme's rename queue. Emptying this means every provider name conforms
/// to the registry above.
const Set<String> _nonConformingProviderNames = {
  'activePlaceholderResolverProvider',
  'assetManifestProvider',
  'bandPlannerProvider',
  'capturePhotoProvider',
  'cardBodiesProvider',
  'createPostFnProvider',
  'createPostProvider',
  'debouncedFocalClusterIdProvider',
  'debouncedFocalPostProvider',
  'deletedPostsApiProvider',
  'deletedPostsProvider',
  'editPostFnProvider',
  'getCurrentPositionProvider',
  'healthProbeProvider',
  'isAuthenticatedProvider',
  'lastKnownPositionProvider',
  'memoryProbeProvider',
  'pagedPostsApiProvider',
  'pagedPostsProvider',
  'previewSelectionProvider',
  'publishPostFnProvider',
  'putBytesProvider',
  'requestUploadUrlProvider',
  'resizeImageProvider',
  'sessionExpiredProvider',
  'settledCameraPoseProvider',
  'viewQuadProvider',
  'viewQuadSplitProvider',
};

const String _packagePrefix = 'package:geo_social/';

void main() {
  final files = _dartFilesUnder('lib').map(_FileInfo.new).toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  group('architecture boundaries', () {
    test('nothing outside app/ imports app/', () {
      final offenders = <String>[];
      for (final file in files) {
        if (file.path.startsWith('app/')) continue;
        // Flutter mandates this exact path for the app's entrypoint, so it
        // can't live under app/ itself; its only job is forwarding to
        // app/main.dart.
        if (file.path == 'main.dart') continue;
        for (final import in file.imports) {
          if (import.libRelative?.startsWith('app/') ?? false) {
            offenders.add('${file.path} -> ${import.raw}');
          }
        }
      }
      expect(offenders, isEmpty, reason: 'files outside app/ importing app/');
    });

    test('core/ imports features/ only via the grandfathered crossings', () {
      for (final file in files) {
        if (!file.path.startsWith('core/')) continue;
        final featureImports = {
          for (final import in file.imports)
            if (import.libRelative?.startsWith('features/') ?? false)
              import.libRelative!,
        };
        final allowed =
            _coreImportingFeaturesAllowlist[file.path] ?? const <String>{};
        expect(
          featureImports,
          equals(allowed),
          reason:
              '${file.path}: features/ imports were $featureImports, '
              'allowlist expects $allowed',
        );
      }
    });

    test('pure directories import none of the banned packages, beyond the '
        'reported violations', () {
      for (final file in files) {
        if (!_pureDirPrefixes.any((p) => file.path.startsWith(p))) {
          continue;
        }
        final bannedImports = {
          for (final import in file.imports)
            if (_bannedPurePackages.any((p) => import.raw.startsWith(p)))
              import.raw,
        };
        final allowed =
            _pureDirBannedPackageViolations[file.path] ?? const <String>{};
        expect(
          bannedImports,
          equals(allowed),
          reason:
              '${file.path}: banned imports were $bannedImports, '
              'violations list expects $allowed',
        );
      }
    });

    test('no ui/ file declares a provider, beyond the grandfathered two', () {
      for (final file in files) {
        if (!_isUnderUiDir(file.path)) continue;
        final declared = file.providerNames.toSet();
        final allowed = _providerInUiAllowlist[file.path] ?? const <String>{};
        expect(
          declared,
          equals(allowed),
          reason:
              '${file.path}: providers declared were $declared, '
              'allowlist expects $allowed',
        );
      }
    });

    test('provider names start with a registered system prefix, beyond the '
        'grandfathered queue', () {
      final allNames = [for (final file in files) ...file.providerNames];
      final nonConforming = allNames
          .where((n) => !_conformsToRegistry(n))
          .toSet();
      expect(
        nonConforming,
        equals(_nonConformingProviderNames),
        reason:
            'non-conforming provider names drifted from the grandfather '
            'list (found: $nonConforming)',
      );
    });
  });
}

bool _isUnderUiDir(String libRelativePath) {
  final segments = libRelativePath.split('/');
  return segments.take(segments.length - 1).contains('ui');
}

bool _conformsToRegistry(String providerName) =>
    _systemPrefixRegistry.any((p) => _startsWithSystemWord(providerName, p));

/// Whether [name] leads with system noun [prefix] at a word boundary: the
/// next character is the name's end, an uppercase letter, or a pluralising
/// `s` followed by either. Plain `startsWith` would let short prefixes like
/// `me` falsely match unrelated words (`memoryProbeProvider`).
bool _startsWithSystemWord(String name, String prefix) {
  if (!name.startsWith(prefix)) return false;
  final rest = name.substring(prefix.length);
  if (rest.isEmpty || _startsUpperCase(rest)) return true;
  if (rest.startsWith('s')) {
    final afterS = rest.substring(1);
    return afterS.isEmpty || _startsUpperCase(afterS);
  }
  return false;
}

bool _startsUpperCase(String s) => s[0] != s[0].toLowerCase();

List<File> _dartFilesUnder(String relativeDir) => Directory(relativeDir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

/// One import directive: [raw] is exactly what's between the quotes;
/// [libRelative] is that target resolved to a path relative to `lib/` when
/// it points into this package (`package:geo_social/...` or a relative
/// import) — null for `dart:` imports and other packages.
class _ParsedImport {
  _ParsedImport({required this.raw, required this.libRelative});

  final String raw;
  final String? libRelative;
}

final RegExp _importLine = RegExp(
  r'''^\s*import\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

List<_ParsedImport> _parseImports(String content, String fromDir) => [
  for (final match in _importLine.allMatches(content))
    _ParsedImport(
      raw: match.group(1)!,
      libRelative: _resolveToLibPath(match.group(1)!, fromDir),
    ),
];

String? _resolveToLibPath(String raw, String fromDir) {
  if (raw.startsWith(_packagePrefix)) {
    return raw.substring(_packagePrefix.length);
  }
  if (raw.startsWith('package:') || raw.startsWith('dart:')) return null;
  final segments = fromDir.isEmpty ? <String>[] : fromDir.split('/');
  for (final part in raw.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (segments.isNotEmpty) segments.removeLast();
    } else {
      segments.add(part);
    }
  }
  return segments.join('/');
}

final RegExp _topLevelDeclaration = RegExp(
  r'^(?:final|late final)\s+([A-Za-z_$][A-Za-z0-9_$]*)',
  multiLine: true,
);

// No leading `^`: matchAsPrefix already anchors to the given start index,
// and `^` (without `multiLine`) would instead demand absolute position 0.
final RegExp _leadingIdentifier = RegExp(r'[A-Za-z_$][A-Za-z0-9_$]*');

/// Names of top-level `final`/`late final` declarations whose initializer's
/// head symbol ends in `Provider`, however the call is spelled (`.family`,
/// `.autoDispose`, multi-line generics). Goes by the initializer, not the
/// variable name, so a misnamed provider is still caught.
List<String> _providerDeclarationsIn(String content) {
  final stripped = _withoutComments(content);
  final found = <String>[];
  for (final match in _topLevelDeclaration.allMatches(stripped)) {
    final eq = stripped.indexOf('=', match.end);
    if (eq < 0) continue;
    var i = eq + 1;
    while (i < stripped.length && _isBlank(stripped[i])) {
      i++;
    }
    final head = _leadingIdentifier.matchAsPrefix(stripped, i);
    if (head != null && head.group(0)!.endsWith('Provider')) {
      found.add(match.group(1)!);
    }
  }
  return found;
}

bool _isBlank(String ch) => ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

/// Drops block comments outright and truncates every line at `//`,
/// unconditionally (not string-literal-aware). Safe for this use only:
/// the stripped text is scanned solely for the identifier immediately
/// after a top-level declaration's `=`, never for string contents.
String _withoutComments(String source) {
  final withoutBlocks = source.replaceAll(
    RegExp(r'/\*.*?\*/', dotAll: true),
    '',
  );
  return withoutBlocks
      .split('\n')
      .map((line) {
        final idx = line.indexOf('//');
        return idx < 0 ? line : line.substring(0, idx);
      })
      .join('\n');
}

class _FileInfo {
  _FileInfo(File file) : path = _libRelativePath(file) {
    final content = file.readAsStringSync();
    imports = _parseImports(content, _dirOf(path));
    providerNames = _providerDeclarationsIn(content);
  }

  final String path;
  late final List<_ParsedImport> imports;
  late final List<String> providerNames;
}

String _libRelativePath(File file) {
  final normalized = file.path.replaceAll(r'\', '/');
  const marker = 'lib/';
  final index = normalized.indexOf(marker);
  if (index < 0) throw StateError('file outside lib/: ${file.path}');
  return normalized.substring(index + marker.length);
}

String _dirOf(String libRelativePath) {
  final slash = libRelativePath.lastIndexOf('/');
  return slash < 0 ? '' : libRelativePath.substring(0, slash);
}
