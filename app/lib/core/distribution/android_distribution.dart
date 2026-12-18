/// Where an Android build is distributed. iOS builds ignore it.
enum AndroidDistribution { googlePlay, apk }

/// Builds name Google Play by default. A direct APK build opts out with
/// --dart-define=VIZOR_DEGOOGLED=true, which Android Gradle validates.
const buildAndroidDistribution = bool.fromEnvironment('VIZOR_DEGOOGLED')
    ? AndroidDistribution.apk
    : AndroidDistribution.googlePlay;
