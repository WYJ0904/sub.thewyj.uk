import 'app_update_models.dart';

/// Single source of truth for Meridian application version metadata.
///
/// Must stay synchronized with `pubspec.yaml`, `windows/runner/Runner.rc`,
/// and `windows/packaging/meridian_setup.iss`.
const String kMeridianVersionName = '1.5.1';
const int kMeridianBuildNumber = 20501;
const String kMeridianVersion = '$kMeridianVersionName+$kMeridianBuildNumber';

const SemanticAppVersion kMeridianSemanticVersion = SemanticAppVersion(
  major: 1,
  minor: 5,
  patch: 0,
  buildNumber: kMeridianBuildNumber,
);
