plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// The version lives in ../rust/Cargo.toml (the library reports it to the server); versionCode goes up by one for every
// APK that leaves this repo.
val cargoVersion = file("../rust/Cargo.toml").readLines()
    .first { it.startsWith("version") }.substringAfter('"').substringBefore('"')

android {
    namespace = "com.graftedsoftware.sunshine"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "com.graftedsoftware.sunshine"
        minSdk = 30
        targetSdk = 36
        versionCode = 1
        versionName = cargoVersion
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
    }

    // The release key, when the environment names it (CI from secrets, or a local build); otherwise the debug key.
    // A phone only takes an update signed with the key its installed copy was, so every APK handed out uses this one.
    val keystore = System.getenv("SUNSHINE_KEYSTORE")?.takeIf { it.isNotBlank() && file(it).exists() }
    signingConfigs {
        if (keystore != null) {
            create("release") {
                storeFile = file(keystore)
                storePassword = System.getenv("SUNSHINE_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("SUNSHINE_KEY_ALIAS")
                keyPassword = System.getenv("SUNSHINE_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName(if (keystore != null) "release" else "debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets["main"].apply {
        // The settings page is the Windows client's (`windows/ui`), so both stay one file.
        assets.srcDirs("src/main/assets", "../../windows/ui")
        jniLibs.srcDirs(layout.buildDirectory.dir("rustJniLibs"))
    }

    packaging { jniLibs { useLegacyPackaging = false } }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.browser:browser:1.9.0")
}

// The Rust library for both ABIs, with cargo-ndk (`cargo install cargo-ndk`), before every build.
val cargoBuild by tasks.registering(Exec::class) {
    workingDir = file("../rust")
    val out = layout.buildDirectory.dir("rustJniLibs").get().asFile
    environment("ANDROID_NDK_HOME", android.ndkDirectory.absolutePath)
    commandLine("cargo", "ndk", "-t", "arm64-v8a", "-t", "x86_64", "--platform", "30", "-o", out.absolutePath,
        "build", "--release")
}
tasks.named("preBuild") { dependsOn(cargoBuild) }
