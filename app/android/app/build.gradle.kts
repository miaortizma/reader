import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

val oauthSchemeDebug =
    (project.findProperty("COLAB_OAUTH_SCHEME_DEBUG") as String?)
        ?: System.getenv("COLAB_OAUTH_SCHEME_DEBUG")
        ?: "com.miaortizma.reader.debug"

val oauthSchemeRelease =
    (project.findProperty("COLAB_OAUTH_SCHEME_RELEASE") as String?)
        ?: System.getenv("COLAB_OAUTH_SCHEME_RELEASE")
        ?: "com.miaortizma.reader"

android {
    namespace = "com.miaortizma.reader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.miaortizma.reader"
        // Android 9+ (API 28) provides posix_spawn required by stable-diffusion.cpp NDK builds.
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    androidResources {
        noCompress += listOf("onnx", "bin", "txt", "fst", "gguf")
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appName"] = "Reader Dev"
            manifestPlaceholders["appAuthRedirectScheme"] = oauthSchemeDebug
        }
        release {
            manifestPlaceholders["appName"] = "Reader"
            manifestPlaceholders["appAuthRedirectScheme"] = oauthSchemeRelease
            signingConfig =
                if (keystorePropertiesFile.exists()) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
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
