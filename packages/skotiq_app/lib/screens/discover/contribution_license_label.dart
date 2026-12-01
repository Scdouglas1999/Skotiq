import 'package:skotiq_core/models.dart';

extension ContributionLicenseLabel on ContributionLicense {
  String get label => switch (this) {
        ContributionLicense.cc0 =>
          'CC0: public domain (no attribution required)',
        ContributionLicense.ccBy => 'CC BY: credit required, any use',
        ContributionLicense.ccBySa => 'CC BY-SA: credit + share-alike',
        ContributionLicense.ccByNc => 'CC BY-NC: credit, non-commercial only',
        ContributionLicense.private => 'Private: not shared',
      };
}
