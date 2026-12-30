plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Local builds and tag CI use the same signing layout, outside the checkout.
val signingDir = file(System.getenv("MULTINEST_SIGNING_DIR")
    ?: "${System.getProperty("user.home")}/.config/multinest/android")
val releaseStore = signingDir.resolve("release.p12")
val passwordFile = signingDir.resolve("password")
val releasePassword = passwordFile.takeIf { it.isFile }?.readText()?.trimEnd()

android {
    namespace = "com.muse.manager.muse_manager"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // Keep the original ID so existing browser profiles remain addressable.
        applicationId = "com.muse.manager.muse_manager"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            storeFile = releaseStore
            storeType = "PKCS12"
            storePassword = releasePassword
            keyAlias = "multinest"
            keyPassword = releasePassword
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    doFirst {
        check(releaseStore.isFile && !releasePassword.isNullOrEmpty()) {
            "Missing MultiNest signing key. Restore the original key or see RELEASING.md."
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.webkit:webkit:1.12.1")
}
