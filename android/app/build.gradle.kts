import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProps = Properties()
val keystorePropsFile = rootProject.file("key.properties")
if (keystorePropsFile.exists()) {
    FileInputStream(keystorePropsFile).use { keystoreProps.load(it) }
}
val releaseStorePath = keystoreProps.getProperty("storeFile")
    ?: System.getenv("MERIDIAN_KEYSTORE_PATH")
val releaseStorePassword = keystoreProps.getProperty("storePassword")
    ?: System.getenv("MERIDIAN_KEYSTORE_PASSWORD")
val releaseKeyAlias = keystoreProps.getProperty("keyAlias")
    ?: System.getenv("MERIDIAN_KEY_ALIAS")
val releaseKeyPassword = keystoreProps.getProperty("keyPassword")
    ?: System.getenv("MERIDIAN_KEY_PASSWORD")
val hasReleaseSigning = !releaseStorePath.isNullOrBlank() &&
    !releaseStorePassword.isNullOrBlank() &&
    !releaseKeyAlias.isNullOrBlank() &&
    !releaseKeyPassword.isNullOrBlank() &&
    file(releaseStorePath).exists()

val requireReleaseSigning = (
    project.findProperty("requireReleaseSigning")?.toString()
        ?: System.getenv("ORG_GRADLE_PROJECT_requireReleaseSigning")
)
    ?.equals("true", ignoreCase = true) == true
if (requireReleaseSigning && !hasReleaseSigning) {
    throw GradleException(
        "Release signing is required (-PrequireReleaseSigning=true) but keystore properties/env vars are missing or storeFile does not exist.",
    )
}

val configuredTargetAbi = (
    project.findProperty("targetAbi")?.toString()
        ?: System.getenv("MERIDIAN_TARGET_ABI")
        ?: System.getenv("ORG_GRADLE_PROJECT_targetAbi")
)?.trim().orEmpty()
val expectedCoreAbis: List<String> = if (configuredTargetAbi.isNotEmpty()) {
    listOf(configuredTargetAbi)
} else {
    listOf("arm64-v8a", "x86_64")
}

android {
    namespace = "sub.thewyj.uk.meridian"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Official Meridian V1.0.0 Android applicationId (domain + product name, lowercase).
        applicationId = "sub.thewyj.uk.meridian"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (configuredTargetAbi.isNotEmpty()) {
            ndk {
                abiFilters.clear()
                abiFilters.add(configuredTargetAbi)
            }
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    if (configuredTargetAbi.isNotEmpty()) {
        packaging {
            jniLibs {
                val otherAbis = listOf("arm64-v8a", "x86_64", "armeabi-v7a", "x86")
                    .filter { it != configuredTargetAbi }
                for (other in otherAbis) {
                    excludes += "lib/$other/**"
                }
            }
        }
    }

    buildTypes {
        release {
            // Never silently ship debug-signed APKs as formal release.
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation(files("libs/clash-core.jar"))
    // Pure Apache-2.0 QR decoder (GPL-3.0 compatible; no proprietary ML Kit/GMS).
    implementation("com.google.zxing:core:3.5.3")
}

val verifyNativeCoreLibs = tasks.register("verifyNativeCoreLibs") {
    group = "verification"
    description = "Fails packaging if required src/main/jniLibs/<abi>/libclash.so artifacts are missing."
    doLast {
        val jniRoot = file("src/main/jniLibs")
        val missing = expectedCoreAbis.filter { abi ->
            val soFile = file("src/main/jniLibs/$abi/libclash.so")
            !soFile.isFile || soFile.length() == 0L
        }
        if (missing.isNotEmpty()) {
            throw GradleException(
                "Missing native core library libclash.so for ABI(s): ${missing.joinToString(", ")} " +
                    "under ${jniRoot.absolutePath}. Run tool/build_android_core.ps1 first.",
            )
        }
        val coreJar = file("libs/clash-core.jar")
        if (!coreJar.isFile || coreJar.length() == 0L) {
            throw GradleException(
                "Missing ${coreJar.absolutePath}. Run tool/build_android_core.ps1 first.",
            )
        }
    }
}

// Gate APK/AAB packaging without blocking pure JVM unit tests (testDebugUnitTest).
tasks.configureEach {
    if (name.matches(Regex("""^merge.*JniLibFolders$""")) ||
        name.matches(Regex("""^package(Debug|Release|Profile)$"""))
    ) {
        dependsOn(verifyNativeCoreLibs)
    }
}

flutter {
    source = "../.."
}
