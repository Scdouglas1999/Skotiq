import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';

void main() {
  group('postedProfileError', () {
    ({DbEquipmentProfile row, double? pixelSize}) base({
      String name = 'Valid',
      double focalLength = 0.0,
      double aperture = 0.0,
      int? defaultGain,
      int? defaultOffset,
      double? defaultCoolingTemp,
      double? defaultCenteringExposure,
      int defaultBinX = 1,
      int defaultBinY = 1,
      String? filterNames,
      String? filterFocusOffsets,
      String? meridianFlipOverrides,
      double? focalRatio,
      double? pixelSize,
      double telescopeFocalLength = 0.0,
      double telescopeAperture = 0.0,
      int sortOrder = 0,
    }) {
      return (
        row: DbEquipmentProfile(
          id: 1,
          name: name,
          focalLength: focalLength,
          aperture: aperture,
          telescopeFocalLength: telescopeFocalLength,
          telescopeAperture: telescopeAperture,
          defaultGain: defaultGain,
          defaultOffset: defaultOffset,
          defaultCoolingTemp: defaultCoolingTemp,
          defaultCenteringExposure: defaultCenteringExposure,
          defaultBinX: defaultBinX,
          defaultBinY: defaultBinY,
          coolOnConnect: false,
          filterNames: filterNames,
          filterFocusOffsets: filterFocusOffsets,
          meridianFlipOverrides: meridianFlipOverrides,
          focalRatio: focalRatio,
          sortOrder: sortOrder,
          isDefault: false,
          isActive: false,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
        pixelSize: pixelSize,
      );
    }

    String? check(({DbEquipmentProfile row, double? pixelSize}) posted) =>
        postedProfileError(posted.row, pixelSize: posted.pixelSize);

    test('a well-formed profile passes', () {
      expect(
        check(
          base(
            focalLength: 550,
            aperture: 100,
            defaultGain: 100,
            defaultCenteringExposure: 5,
            filterNames: '["R","G","B"]',
          ),
        ),
        isNull,
      );
    });

    test('blank / overlong name is rejected', () {
      expect(check(base(name: '   ')), isNotNull);
      expect(
        check(base(name: 'x' * (EquipmentProfileLimits.nameMaxLength + 1))),
        isNotNull,
      );
    });

    test('non-finite / negative optics are rejected', () {
      expect(check(base(focalLength: -1)), isNotNull);
      expect(check(base(aperture: double.nan)), isNotNull);
    });

    // Unvalidated, `POST /api/profiles` answers 200 and persists focalLength
    // 999999999 with aperture 0.0001, which reads back as f/9999999990000.00
    // and lands in the FITS FOCALLEN card.
    test('implausible optics are rejected on the wire', () {
      expect(check(base(focalLength: 999999999, aperture: 0.0001)), isNotNull);
      expect(check(base(focalLength: 999999999)), isNotNull);
      expect(check(base(aperture: 0.0001)), isNotNull);
      // In-range fields whose ratio is impossible.
      expect(check(base(focalLength: 40000, aperture: 2)), isNotNull);
    });

    test('an implausible stored focal ratio is rejected', () {
      expect(
        check(
          base(focalLength: 550, aperture: 100, focalRatio: 9999999990000.0),
        ),
        isNotNull,
      );
      expect(
        check(base(focalLength: 550, aperture: 100, focalRatio: 5.5)),
        isNull,
      );
    });

    test('an implausible pixel size is rejected', () {
      expect(
        check(base(focalLength: 550, aperture: 100, pixelSize: 99999)),
        isNotNull,
      );
    });

    // The editor prefers `telescopeFocalLength` when repopulating the form, so
    // an unbounded value there comes back as the profile's focal length.
    test('implausible legacy telescope optics are rejected', () {
      expect(check(base(telescopeFocalLength: 999999999)), isNotNull);
      expect(check(base(telescopeAperture: 0.0001)), isNotNull);
      expect(
        check(base(telescopeFocalLength: 2032, telescopeAperture: 203.2)),
        isNull,
      );
    });

    test('negative gain/offset and non-finite cooling are rejected', () {
      expect(check(base(defaultGain: -1)), isNotNull);
      expect(check(base(defaultOffset: -5)), isNotNull);
      expect(check(base(defaultCoolingTemp: double.infinity)), isNotNull);
    });

    test('out-of-range centering exposure and binning are rejected', () {
      expect(check(base(defaultCenteringExposure: 90000)), isNotNull);
      expect(check(base(defaultBinX: 5)), isNotNull);
    });

    test('malformed or duplicate filterNames JSON is rejected', () {
      expect(check(base(filterNames: 'not json[')), isNotNull);
      expect(check(base(filterNames: '["Ha","ha"]')), isNotNull);
    });

    test('focal ratio, pixel size, and sort order must be physical', () {
      expect(check(base(focalRatio: 0)), isNotNull);
      expect(check(base(pixelSize: -1)), isNotNull);
      expect(check(base(sortOrder: -1)), isNotNull);
    });

    test(
      'filter focus offsets must be an integer map for configured filters',
      () {
        expect(
          check(base(filterNames: '["L"]', filterFocusOffsets: '{')),
          isNotNull,
        );
        expect(
          check(base(filterNames: '["L"]', filterFocusOffsets: '{"L":1.5}')),
          isNotNull,
        );
        expect(
          check(base(filterNames: '["L"]', filterFocusOffsets: '{"R":10}')),
          isNotNull,
        );
        expect(
          check(base(filterNames: '["L"]', filterFocusOffsets: '{"L":-10}')),
          isNull,
        );
      },
    );

    test('meridian flip overrides must be a valid bounded partial object', () {
      expect(check(base(meridianFlipOverrides: '[]')), isNotNull);
      expect(
        check(base(meridianFlipOverrides: '{"maxRetries":11}')),
        isNotNull,
      );
      expect(check(base(meridianFlipOverrides: '{"maxRetries":4}')), isNull);
    });
  });
}
