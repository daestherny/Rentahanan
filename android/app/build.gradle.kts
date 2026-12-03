plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningVariables = listOf(
    "RENTAHANAN_KEYSTORE_PATH",
    "RENTAHANAN_KEYSTORE_PASSWORD",
    "RENTAHANAN_KEY_ALIAS",
    "RENTAHANAN_KEY_PASSWORD",
)
if (gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }) {
    val missing = releaseSigningVariables.filter { System.getenv(it).isNullOrBlank() }
    require(missing.isEmpty()) { "Missing release signing environment variables: ${missing.joinToString()}" }
}

android {
    signingConfigs {
        create("production") {
            storeFile = System.getenv("RENTAHANAN_KEYSTORE_PATH")?.let { file(it) }
            storePassword = System.getenv("RENTAHANAN_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("RENTAHANAN_KEY_ALIAS")
            keyPassword = System.getenv("RENTAHANAN_KEY_PASSWORD")
        }
    }
    namespace = "com.example.rentahanan_sqlite_final"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.rentahanan_sqlite_final"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("production")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
