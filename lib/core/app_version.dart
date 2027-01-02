import 'app_update_models.dart';

/// Single source of truth for Meridian application version metadata.
///
/// Must stay synchronized with `pubspec.yaml`, `windows/runner/Runner.rc`,
/// and `windows/packaging/meridian_setup.iss`.
const String kMeridianVersionName = '2.0.0';
const int kMeridianBuildNumber = 20600;
const String kMeridianVersion = '$kMeridianVersionName+$kMeridianBuildNumber';

const SemanticAppVersion kMeridianSemanticVersion = SemanticAppVersion(
  major: 2,
  minor: 0,
  patch: 0,
  buildNumber: kMeridianBuildNumber,
);
