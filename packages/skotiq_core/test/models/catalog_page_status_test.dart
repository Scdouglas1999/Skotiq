import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('this machine and the host read a state word the same way', () {
    for (final state in CatalogInstallStatus.values) {
      final here = CatalogPageStatus.thisMachine(
        CatalogStatus(catalog: SkyCatalog.dso, state: state),
      );
      final host = CatalogPageStatus.host(
        RemoteCatalogStatus(name: 'dso', status: state.name),
      );
      expect(host.state, here.state);
      expect(host.label, here.label);
    }
  });

  test('a partial or corrupted catalog needs repair and is not installed', () {
    for (final word in ['partial', 'corrupted']) {
      final status = CatalogPageStatus.host(
        RemoteCatalogStatus(name: 'dso', status: word),
      );
      expect(status.isInstalled, isFalse);
      expect(status.needsRepair, isTrue);
      expect(status.hasFiles, isTrue);
      expect(status.label, 'Needs repair');
    }
  });

  test('a status word this build does not know is not read as installed', () {
    const status = RemoteCatalogStatus(name: 'dso', status: 'restoring');
    expect(status.isInstalled, isFalse);
    expect(CatalogPageStatus.host(status).needsRepair, isTrue);
  });
}
