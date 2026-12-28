// Android Standard receiver/source composition. Common TCP, wireless, input and MediaCodec plumbing
// stays in main; the existing full source implementation is compiled through the single Standard
// source set. The product fails closed on the mandatory arm64 Rust core runtime.
import java.util.Properties
import org.gradle.api.tasks.Exec

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Release signing is driven by a gitignored `android/keystore.properties` (storeFile/storePassword/
// keyAlias/keyPassword). Debug builds do not need it. Every formal release artifact depends on the
// fail-closed validator below and never falls back to Android's debug signing identity.
val keystorePropsFile = rootProject.file("keystore.properties")
val keystoreProps = Properties().apply {
    if (keystorePropsFile.isFile) keystorePropsFile.inputStream().use { load(it) }
}
val configuredStorePath = keystoreProps.getProperty("storeFile")?.takeIf { it.isNotBlank() }
// Keep `release` signed even before validation runs. The nonexistent sentinel and empty values make
// AGP's own validateSigning*Release tasks fail if a caller tries to bypass the pre-release validator;
// they can never silently turn a release variant into an unsigned artifact.
val configuredStoreFile = configuredStorePath?.let(rootProject::file)
    ?: rootProject.file(".release-signing-not-configured")

// Explicit local trial build with its own Android sandbox. All ordinary builds keep their IDs.
val standardPreview = providers.gradleProperty("scStandardPreview").map { value ->
    value.toBooleanStrictOrNull() ?: throw GradleException("scStandardPreview must be true or false")
}.orElse(false).get()

android {
    namespace = "com.superconnect.receiver"
    compileSdk = 35
    buildToolsVersion = "35.0.0"
    // The app packaging/strip tasks also resolve an NDK independently of :core-wire. Keep both
    // modules on the same pinned package so AGP cannot fall back to an ambient or incomplete NDK.
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = "com.superconnect.receiver"
        minSdk = 24          // Android 7 — broad coverage incl. older Huawei Android tablets
        targetSdk = 35
        versionCode = 1000004
        versionName = "1.0.0"
        testInstrumentationRunner = "com.superconnect.receiver.SecureMediaLabInstrumentation"
    }

    buildFeatures { buildConfig = true }
    flavorDimensions += "edition"
    productFlavors {
        create("standard") {
            dimension = "edition"
            buildConfigField("boolean", "SC_INTERNAL_ROOT_CONTROL_ACCESS", "false")
            manifestPlaceholders["sc_internal_control_service"] = "false"
        }
        create("root") {
            dimension = "edition"
            buildConfigField("boolean", "SC_INTERNAL_ROOT_CONTROL_ACCESS", "true")
            manifestPlaceholders["sc_internal_control_service"] = "true"
            applicationId = "com.superconnect.receiver.root"
            versionName = "1.0.0-root"
        }
    }

    signingConfigs {
        create("release") {
            storeFile = configuredStoreFile
            storePassword = keystoreProps.getProperty("storePassword") ?: ""
            keyAlias = keystoreProps.getProperty("keyAlias") ?: ""
            keyPassword = keystoreProps.getProperty("keyPassword") ?: ""
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false   // no R8: the receiver leans on reflection-free Kotlin; keep it simple
            signingConfig = signingConfigs.getByName("release")
        }
    }

    // `root` is a maintainer-only debug composition. Never produce a release-looking internal
    // artifact, even if someone asks Gradle for the variant explicitly.
    tasks.matching { it.name.contains("RootRelease") }.configureEach {
        doFirst {
            throw GradleException("internal_root_release_forbidden")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }

    sourceSets["main"].manifest.srcFile("src/main/AndroidManifest.xml")
    sourceSets["main"].java.srcDirs("src/main/kotlin")
    sourceSets["standard"].manifest.srcFile("src/standard/AndroidManifest.xml")
    sourceSets["standard"].java.srcDirs("src/standard/kotlin")
    sourceSets["standard"].res.srcDirs("src/standard/res")
    if (standardPreview) {
        sourceSets.maybeCreate("standardDebug").res.srcDir("src/preview/res")
    }
    // The internal root package reuses the reviewed Standard receiver/source implementation. Its
    // separate flavor supplies only identity/resources; it has no alternate protocol or Core path.
    sourceSets["root"].manifest.srcFile("src/standard/AndroidManifest.xml")
    sourceSets["root"].java.srcDirs("src/standard/kotlin")
    sourceSets["root"].res.srcDirs("src/root/res")
}

if (standardPreview) {
    androidComponents {
        // Exclude unsupported task graphs before AGP creates any packages or signing tasks.
        beforeVariants { candidate ->
            if (candidate.name != "standardDebug") candidate.enable = false
        }
        onVariants(selector().withBuildType("debug").withFlavor("edition" to "standard")) { variant ->
            val id = "com.superconnect.receiver.preview"
            variant.applicationId.set(id)
            variant.androidTest?.applicationId?.set("$id.test")
        }
    }
}

dependencies {
    implementation(project(":protocol"))
    implementation(project(":core-wire"))
}

val validateReleaseSigning = tasks.register<Exec>("validateReleaseSigning") {
    group = "verification"
    description = "Fails unless Android release signing material is complete and non-debug."
    val java = rootProject.file("${System.getProperty("java.home")}/bin/java")
    val validator = rootProject.file("tools/ReleaseSigningValidator.java")
    commandLine(
        java.absolutePath,
        validator.absolutePath,
        keystorePropsFile.absolutePath,
        rootProject.projectDir.absolutePath,
    )
    outputs.upToDateWhen { false }
}

// AGP's APK and bundle release graphs both pass through the flavor-specific pre-release task. Wiring
// the validator here keeps debug/configuration work usable while making every formal Standard release
// artifact fail before compilation or signing when the release identity is absent or invalid.
tasks.matching { it.name.startsWith("pre") && it.name.endsWith("ReleaseBuild") }.configureEach {
    dependsOn(validateReleaseSigning)
}

val checkReleaseSigningBoundaries = tasks.register<Exec>("checkReleaseSigningBoundaries") {
    group = "verification"
    description = "Checks missing, partial, debug, and complete release-signing boundaries."
    commandLine("bash", rootProject.file("tools/tests/check-release-signing-boundaries.sh"))
    environment("JAVA_HOME", System.getProperty("java.home"))
}

tasks.matching { it.name == "check" }.configureEach {
    dependsOn(checkReleaseSigningBoundaries)
}
