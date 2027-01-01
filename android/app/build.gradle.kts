import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val isCi = System.getenv("CI") == "true"
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeystoreProperties = keystorePropertiesFile.exists()
if (hasKeystoreProperties) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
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

    flavorDimensions += "env"

    productFlavors {
        create("prod") {
            dimension = "env"
            manifestPlaceholders["appName"] = "NutriCut"
        }
        create("dev") {
            dimension = "env"
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            manifestPlaceholders["appName"] = "NutriCut DEV"
        }
    }

    signingConfigs {
        create("release") {
            if (hasKeystoreProperties) {
                val configuredPath = keystoreProperties.getProperty("storeFile")
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: "upload-keystore.jks"
                val resolvedStoreFile = listOf(
                    file(configuredPath),
                    rootProject.file(configuredPath),
                    rootProject.file("app/$configuredPath"),
                ).firstOrNull { it.exists() }
                    ?: throw GradleException(
                        "Keystore de release não encontrado para storeFile='$configuredPath'"
                    )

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
        getByName("release") {
            signingConfig = if (hasKeystoreProperties) {
                signingConfigs.getByName("release")
            } else {
                // Safe fallback for local builds and CI dev flavor when prod keystore is absent;
                // CI prod release is strictly guarded in taskGraph.whenReady below.
                signingConfigs.getByName("debug")
            }
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }
}

gradle.taskGraph.whenReady {
    val buildingProdRelease = allTasks.any { task ->
        val name = task.name.lowercase()
        name.contains("prod") && name.contains("release")
    }
    if (isCi && buildingProdRelease && !hasKeystoreProperties) {
        throw GradleException(
            "key.properties não encontrado em ${keystorePropertiesFile.absolutePath} para build prod release no CI."
        )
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
