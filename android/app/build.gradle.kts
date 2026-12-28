import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeystoreProperties = keystorePropertiesFile.exists()
if (hasKeystoreProperties) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

val isCi = System.getenv("CI") == "true"
if (isCi && !hasKeystoreProperties) {
    throw GradleException(
        "Release signing error: android/key.properties not found in CI. " +
            "Refusing to fall back to debug signing."
    )
}

android {
    namespace = "com.nutricut.nutricut"
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.nutricut.nutricut"
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        // Dynamic versionCode / versionName injected by Flutter (--build-number / --build-name / pubspec.yaml)
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasKeystoreProperties) {
                val configuredPath = keystoreProperties.getProperty("storeFile")
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: "app/upload-keystore.jks"
                val resolvedStoreFile = rootProject.file(configuredPath).let { candidate ->
                    if (candidate.exists()) candidate else file("upload-keystore.jks")
                }
                if (!resolvedStoreFile.exists()) {
                    throw GradleException(
                        "Release keystore file not found at: ${resolvedStoreFile.absolutePath}"
                    )
                }
                storeFile = resolvedStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                    ?: throw GradleException("Missing storePassword in android/key.properties")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                    ?: throw GradleException("Missing keyAlias in android/key.properties")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                    ?: throw GradleException("Missing keyPassword in android/key.properties")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasKeystoreProperties) {
                signingConfigs.getByName("release")
            } else {
                // Local dev fallback only; CI fails fast above when key.properties is missing
                signingConfigs.getByName("debug")
            }
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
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
