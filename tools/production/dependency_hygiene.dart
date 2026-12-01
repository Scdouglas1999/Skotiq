import 'dart:io';

import 'src/audit_scope.dart';
import 'src/cli.dart';
import 'src/dart_imports.dart';

const _jsonOutputPath = 'docs/production-readiness/dependency-hygiene.json';
const _markdownOutputPath = 'docs/production-readiness/dependency-hygiene.md';

const _workspaceRoots = <String>['apps', 'packages'];
void main(List<String> args) {
  final failOnViolation = !args.contains('--no-fail-on-violation');
  final scope = AuditScope.fromArgs(args);
  final violations = <_DependencyViolation>[];
  final packageReports = <_PackageReport>[];

  for (final packageDir in dartPackageDirs(_workspaceRoots)) {
    final pubspecPath = '$packageDir/pubspec.yaml';
    final parsed = Pubspec.read(pubspecPath);
    final declaredDependencies = {
      ...parsed.dependencies.keys,
      ...parsed.overrides,
    };
    final packageName = parsed.name;
    if (packageName == null || packageName.isEmpty) {
      violations.add(
        _DependencyViolation(
          pubspecPath: pubspecPath,
          packageName: 'unknown',
          dependencyName: 'name',
          reason: 'missing package name',
        ),
      );
      continue;
    }

    if (!Directory('$packageDir/lib').existsSync()) {
      packageReports.add(
        _PackageReport(
          packageName: packageName,
          path: packageDir,
          importedPackageCount: 0,
          declaredDependencyCount: declaredDependencies.length,
          missingDirectDependencies: const [],
        ),
      );
      continue;
    }

    final importedPackages = <String>{};
    for (final path in scope.files(
      ['$packageDir/lib'],
      extensions: const {'.dart'},
      excludeDirs: const {},
      generated: true,
    )) {
      for (final d in dartDirectives(File(path).readAsLinesSync())) {
        if (!d.isPart && d.package != null) importedPackages.add(d.package!);
      }
    }

    final missing =
        importedPackages
            .where(
              (pkg) =>
                  pkg != packageName &&
                  pkg != 'flutter' &&
                  pkg != 'flutter_test' &&
                  !declaredDependencies.contains(pkg),
            )
            .toList()
          ..sort();

    for (final dep in missing) {
      violations.add(
        _DependencyViolation(
          pubspecPath: pubspecPath,
          packageName: packageName,
          dependencyName: dep,
          reason: 'missing direct dependency imported from lib/',
        ),
      );
    }

    packageReports.add(
      _PackageReport(
        packageName: packageName,
        path: packageDir,
        importedPackageCount: importedPackages.length,
        declaredDependencyCount: declaredDependencies.length,
        missingDirectDependencies: missing,
      ),
    );
  }

  packageReports.sort((a, b) => a.path.compareTo(b.path));
  violations.sort((a, b) => a.display.compareTo(b.display));

  final report = {
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'passed': violations.isEmpty,
    'packageCount': packageReports.length,
    'violationCount': violations.length,
    'workspaceRoots': _workspaceRoots,
    'violations': violations.map((violation) => violation.toJson()).toList(),
    'packages': packageReports.map((report) => report.toJson()).toList(),
  };
  writeJsonReport(_jsonOutputPath, report);
  writeTextReport(
    _markdownOutputPath,
    _renderMarkdown(packageReports: packageReports, violations: violations),
  );

  stdout.writeln('Dependency hygiene check complete.');
  stdout.writeln('Packages scanned: ${packageReports.length}');
  stdout.writeln('Violations: ${violations.length}');
  stdout.writeln('JSON: $_jsonOutputPath');
  stdout.writeln('Markdown: $_markdownOutputPath');

  if (violations.isEmpty) {
    stdout.writeln('Dependency hygiene check passed.');
    return;
  }

  stderr.writeln('Dependency hygiene violations:');
  for (final violation in violations) {
    stderr.writeln('  ${violation.display}');
  }
  if (failOnViolation) {
    exit(1);
  }
}

String _renderMarkdown({
  required List<_PackageReport> packageReports,
  required List<_DependencyViolation> violations,
}) {
  final buffer = StringBuffer()
    ..writeln('# Dependency Hygiene Audit')
    ..writeln()
    ..writeln('- Packages scanned: `${packageReports.length}`')
    ..writeln('- Violations: `${violations.length}`')
    ..writeln()
    ..writeln(
      'This audit scans each workspace package `lib/` tree for `package:` '
      'imports and verifies each imported package is declared directly in that '
      'package pubspec. It does not audit transitive vulnerability status.',
    );

  if (violations.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('## Violations')
      ..writeln();
    for (final violation in violations) {
      buffer.writeln('- ${violation.display}');
    }
  }

  buffer
    ..writeln()
    ..writeln('## Packages')
    ..writeln()
    ..writeln('| Package | Path | Imports | Declared dependencies | Missing |')
    ..writeln('| --- | --- | ---: | ---: | ---: |');
  for (final report in packageReports) {
    buffer.writeln(
      '| `${report.packageName}` | `${report.path}` | '
      '${report.importedPackageCount} | ${report.declaredDependencyCount} | '
      '${report.missingDirectDependencies.length} |',
    );
  }

  return buffer.toString();
}

class _DependencyViolation {
  final String pubspecPath;
  final String packageName;
  final String dependencyName;
  final String reason;

  const _DependencyViolation({
    required this.pubspecPath,
    required this.packageName,
    required this.dependencyName,
    required this.reason,
  });

  String get display =>
      '$pubspecPath: $reason "$dependencyName" for package "$packageName"';

  Map<String, Object?> toJson() => {
    'pubspecPath': pubspecPath,
    'packageName': packageName,
    'dependencyName': dependencyName,
    'reason': reason,
  };
}

class _PackageReport {
  final String packageName;
  final String path;
  final int importedPackageCount;
  final int declaredDependencyCount;
  final List<String> missingDirectDependencies;

  const _PackageReport({
    required this.packageName,
    required this.path,
    required this.importedPackageCount,
    required this.declaredDependencyCount,
    required this.missingDirectDependencies,
  });

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'path': path,
    'importedPackageCount': importedPackageCount,
    'declaredDependencyCount': declaredDependencyCount,
    'missingDirectDependencies': missingDirectDependencies,
  };
}
