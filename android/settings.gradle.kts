pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.0.1" apply false
    id("com.android.library") version "9.0.1" apply false
    id("org.jetbrains.kotlin.android") version "2.3.20" apply false
}

include(":app")

// map-patina's native Android module (com.patina.map): built standalone against its own
// settings.gradle.kts normally, but included here as a subproject so it shares this build's
// Kotlin/AGP toolchain and can be depended on from :app. Its own settings.gradle.kts is
// ignored in this mode -- pluginManagement above pins the same AGP version it expects.
include(":map_patina_android")
project(":map_patina_android").projectDir = File("../../map-patina/platform/android")
