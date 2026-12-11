// Android Standard receiver/source composition. Common TCP, wireless, input and MediaCodec plumbing
// stays in main; the existing full source implementation is compiled through the single Standard
// source set. The product fails closed on the mandatory arm64 Rust core runtime.
import java.util.Properties
import java.security.MessageDigest
import groovy.json.JsonSlurper
import org.gradle.api.tasks.Exec

private val ANDROID_DIRECT_RUNTIME_SOURCE_SHA =
    "86b7705f12707df4830b08c85f523069268a0bd6"
private val ANDROID_DIRECT_RUNTIME_HEADER_SHA256 =
    "51f0ddf1217bfcd712f8fe20f198b5cf33f652ce88e73d34318216e0576e4881"
private val ANDROID_DIRECT_RUNTIME_ARCHIVE_SHA256 =
    "0b66fe9bb4036ec717e90d49c5abb05c5645fdf8f1215bde763e39b82eb472a4"
private val ANDROID_DIRECT_RUNTIME_BUILD_JSON_SHA256 =
    "4f6bfb94bfe0f20617fa4ac69c16ce3b872663c166b989af31596c5a3b49b668"

private fun java.io.File.sha256(): String {
    val digest = MessageDigest.getInstance("SHA-256")
    inputStream().use { input ->
        val buffer = ByteArray(128 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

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
// Distribution is not a product tier: the default Standard artifact is AppGallery/Store-only;
// an explicitly requested Direct APK selects the approved Commercial Runtime SDK composition.
val configuredPurchaseChannel = providers.gradleProperty("scPurchaseChannel")
    .orElse("appgallery-store")
    .get()
require(configuredPurchaseChannel in setOf("appgallery-store", "approved-direct-apk")) {
    "purchase channel must be appgallery-store or approved-direct-apk"
}
// Neither Store nor Direct opens the retired browser callback route. Direct SDK 1.3 resumes
// through its hosted Runtime command; keep the legacy deep-link placeholder non-routable.
val configuredCheckoutScheme = "sc-store-no-external-checkout"
val configuredRuntimeConfigPath = providers.gradleProperty("scCommercialRuntimeConfig")
    .orNull?.trim()?.takeIf { it.isNotEmpty() }
val configuredRuntimeSdkRoot = providers.gradleProperty("scCommercialRuntimeSdkRoot")
    .orNull?.trim()?.takeIf { it.isNotEmpty() }
val generatedRuntimeAssets = layout.buildDirectory.dir("generated/sc-commercial-runtime-assets")
val commercialEnvironment = providers.gradleProperty("scCommercialEnvironment").orNull
// Production is a reproducible public composition: callers select the environment, while the
// non-secret authority is pinned here. Staging remains opt-in and still accepts explicit facts.
val commercialServiceOrigin = providers.gradleProperty("scCommercialServiceOrigin").orNull
    ?: if (commercialEnvironment == "production") {
        "https://license-superconnect.geminihe.org"
    } else null
val commercialLicenseIssuer = providers.gradleProperty("scCommercialLicenseIssuer").orNull
    ?: if (commercialEnvironment == "production") {
        "https://license-superconnect.geminihe.org"
    } else null
val commercialLicensePublicKey = providers.gradleProperty("scCommercialLicensePublicKey").orNull
    ?: if (commercialEnvironment == "production") {
        "BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY"
    } else null
val commercialValues = listOf(
    commercialServiceOrigin, commercialLicenseIssuer, commercialLicensePublicKey
)
require(commercialValues.all { it == null } || commercialValues.all { !it.isNullOrBlank() }) {
    "commercial service origin, issuer and public key must be supplied together"
}
require(commercialServiceOrigin == null || commercialEnvironment in setOf("staging", "production")) {
    "configured commercial service requires staging or production environment"
}
if (commercialEnvironment == "production") {
    require(commercialServiceOrigin == "https://license-superconnect.geminihe.org") {
        "production commercial service origin does not match the pinned licensing authority"
    }
    require(commercialLicenseIssuer == "https://license-superconnect.geminihe.org") {
        "production commercial license issuer does not match the pinned licensing authority"
    }
    require(commercialLicensePublicKey ==
        "BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY") {
        "production commercial public key does not match the pinned licensing authority"
    }
}
// These legacy SC-LICENSE-v1 service facts support the Store composition. The Direct Runtime
// takes its separate SDK 1.3 trust from the validated operator config asset.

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
        versionCode = 1000003
        versionName = "1.0.0"
        testInstrumentationRunner = "com.superconnect.receiver.SecureMediaLabInstrumentation"
        manifestPlaceholders["sc_purchase_channel"] = configuredPurchaseChannel
        manifestPlaceholders["sc_checkout_scheme"] = configuredCheckoutScheme
        if (commercialServiceOrigin != null) {
            require(commercialServiceOrigin.matches(Regex("https://[A-Za-z0-9.-]+"))) {
                "commercial service origin must be a path-free HTTPS origin"
            }
            require(commercialLicenseIssuer!!.matches(Regex("https://[A-Za-z0-9.-]+"))) {
                "commercial license issuer must be a path-free HTTPS origin"
            }
            require(commercialLicensePublicKey!!.matches(Regex("[A-Za-z0-9_-]{87}"))) {
                "commercial license public key must be one unpadded 65-byte base64url value"
            }
            require(commercialLicensePublicKey.startsWith("B")) {
                "commercial license public key must encode an uncompressed SEC1 point"
            }
            resValue("string", "sc_commercial_service_origin", commercialServiceOrigin)
            resValue("string", "sc_commercial_license_issuer", commercialLicenseIssuer)
            resValue("string", "sc_commercial_license_public_key", commercialLicensePublicKey)
        }
    }

    buildFeatures { buildConfig = true }

    flavorDimensions += "edition"
    productFlavors {
        create("standard") {
            dimension = "edition"
            buildConfigField("boolean", "SC_INTERNAL_ROOT_ACCESS", "false")
            buildConfigField("boolean", "SC_INTERNAL_ROOT_SOURCE_ACCESS", "false")
            buildConfigField("boolean", "SC_INTERNAL_ROOT_CONTROL_ACCESS", "false")
            manifestPlaceholders["sc_internal_control_service"] = "false"
        }
        create("root") {
            dimension = "edition"
            applicationId = "com.superconnect.receiver.root"
            versionName = "1.0.0-root"
            buildConfigField("boolean", "SC_INTERNAL_ROOT_ACCESS", "true")
            buildConfigField("boolean", "SC_INTERNAL_ROOT_SOURCE_ACCESS", "true")
            buildConfigField("boolean", "SC_INTERNAL_ROOT_CONTROL_ACCESS", "true")
            manifestPlaceholders["sc_purchase_channel"] = "internal-root"
            manifestPlaceholders["sc_checkout_scheme"] = "superconnect-root-disabled"
            manifestPlaceholders["sc_internal_control_service"] = "true"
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
    sourceSets["main"].assets.srcDir(generatedRuntimeAssets)
    sourceSets["standard"].manifest.srcFile("src/standard/AndroidManifest.xml")
    sourceSets["standard"].java.srcDirs("src/standard/kotlin")
    sourceSets["standard"].res.srcDirs("src/standard/res")
    // The internal root package reuses the reviewed Standard receiver/source implementation. Its
    // separate flavor supplies only identity/resources; it has no alternate protocol or Core path.
    sourceSets["root"].manifest.srcFile("src/standard/AndroidManifest.xml")
    sourceSets["root"].java.srcDirs("src/standard/kotlin")
    sourceSets["root"].res.srcDirs("src/root/res")
}

val prepareCommercialRuntimeConfigAssets = tasks.register("prepareCommercialRuntimeConfigAssets") {
    group = "build"
    description = "Copies an explicitly supplied Direct Runtime config into generated assets."
    outputs.dir(generatedRuntimeAssets)
    outputs.upToDateWhen { false }
    doFirst {
        val outputDir = generatedRuntimeAssets.get().asFile
        project.delete(outputDir)
        outputDir.mkdirs()
        val sourcePath = configuredRuntimeConfigPath
        if (sourcePath == null) return@doFirst
        if (configuredPurchaseChannel != "approved-direct-apk") {
            throw GradleException("scCommercialRuntimeConfig_requires_approved_direct_apk")
        }
        val source = rootProject.file(sourcePath)
        if (!source.isFile) {
            throw GradleException("scCommercialRuntimeConfig_file_missing")
        }
        if (source.length() > 16 * 1024) {
            throw GradleException("scCommercialRuntimeConfig_file_too_large")
        }
        val config = runCatching { JsonSlurper().parse(source) as? Map<*, *> }.getOrNull()
            ?: throw GradleException("scCommercialRuntimeConfig_invalid_json")
        val configFields = setOf(
            "contract", "serviceOrigin", "applicationId", "clientTargetId",
            "environment", "sdk", "trustedHostedFlowOrigins", "licenseV2Trust",
        )
        val sdk = config["sdk"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val environment = config["environment"] as? String
        val expectedOrigin = when (environment) {
            "production" -> "https://commercial.geminihe.org"
            "sandbox" -> "https://sandbox-commercial.geminihe.org"
            else -> null
        }
        val expectedKeyId = when (environment) {
            "production" -> "commercial-superconnect-production-1"
            "sandbox" -> "commercial-superconnect-sandbox-1"
            else -> null
        }
        val expectedPublicKey = when (environment) {
            "production" ->
                "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
            "sandbox" ->
                "BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk"
            else -> null
        }
        val trust = config["licenseV2Trust"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val keys = trust["verificationKeys"] as? List<*> ?: emptyList<Any?>()
        val verificationKey = keys.singleOrNull() as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val keyFields = setOf(
            "keyId", "publicKeySec1Base64Url", "verifyFrom", "verifyUntil",
        )
        fun exactPositiveLong(value: Any?): Long? {
            val text = (value as? Number)?.toString() ?: return null
            if (!text.matches(Regex("[1-9][0-9]*"))) return null
            return text.toLongOrNull()
        }
        val verifyFrom = exactPositiveLong(verificationKey["verifyFrom"])
        val verifyUntil = exactPositiveLong(verificationKey["verifyUntil"])
        if (config.keys != configFields ||
            config["contract"] != "COMMERCIAL-SDK-C-v1" ||
            config["serviceOrigin"] != expectedOrigin ||
            config["applicationId"] != "superconnect" ||
            config["clientTargetId"] != "superconnect.android.direct" ||
            sdk.keys != setOf("name", "version", "platform") ||
            sdk["name"] != "commercial-sdk-c" || sdk["version"] != "1.3.0" ||
            sdk["platform"] != "android" ||
            config["trustedHostedFlowOrigins"] != listOf(expectedOrigin) ||
            trust.keys != setOf(
                "tokenType", "issuer", "audience", "policyRevision", "verificationKeys",
            ) ||
            trust["tokenType"] != "SC-LICENSE-v2" ||
            trust["issuer"] != expectedOrigin ||
            trust["audience"] != "com.superconnect.receiver" ||
            (trust["policyRevision"] as? Number)?.toLong() != 2L ||
            keys.size != 1 || verificationKey.keys != keyFields ||
            verificationKey["keyId"] != expectedKeyId ||
            verificationKey["publicKeySec1Base64Url"] != expectedPublicKey ||
            verifyFrom != 1L || verifyUntil != 4_102_444_800L) {
            throw GradleException("scCommercialRuntimeConfig_requires_sdk_1_3_0_v2")
        }
        val sdkRoot = configuredRuntimeSdkRoot
            ?: throw GradleException("scCommercialRuntimeConfig_requires_scCommercialRuntimeSdkRoot")
        val sdkDirectory = rootProject.file(sdkRoot)
        val header = sdkDirectory.resolve("include/commercial_sdk.h")
        val archive = sdkDirectory.resolve("lib/libcommercial_sdk_ffi.a")
        val metadata = sdkDirectory.resolve("build.json")
        if (!header.isFile || !archive.isFile || !metadata.isFile ||
            !header.readText().contains("SC_COMMERCIAL_COMMAND_SIGN_OUT = 4") ||
            !header.readText().contains("sc_commercial_device_proof_signing_message_v1") ||
            !header.readText().contains("sc_commercial_client_verify_cached_license_v2")) {
            throw GradleException("scCommercialRuntimeSdkRoot_missing_canonical_proof_helper")
        }
        val build = runCatching { JsonSlurper().parse(metadata) as? Map<*, *> }.getOrNull()
            ?: throw GradleException("scCommercialRuntimeSdkRoot_identity_mismatch")
        val buildSource = build["source"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val buildAbi = build["abi"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val nativeTools = build["nativeTools"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val buildArchive = build["archive"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val buildHeader = build["header"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val packageMatches = build["contract"] == "COMMERCIAL-NATIVE-SDK-PACKAGE-v1" &&
            metadata.sha256() == ANDROID_DIRECT_RUNTIME_BUILD_JSON_SHA256 &&
            build["target"] == "aarch64-linux-android" &&
            buildSource["gitSha"] == ANDROID_DIRECT_RUNTIME_SOURCE_SHA &&
            buildSource["clean"] == true && buildAbi["version"] == 1 &&
            buildAbi["directionLicenseContract"] == "SC-LICENSE-v2" &&
            buildAbi["directionSdkVersion"] == "1.3.0" &&
            ((buildAbi["requiredFunctions"] as? List<*>)?.contains(
                "sc_commercial_client_verify_cached_license_v2",
            ) == true) &&
            nativeTools["ndkVersion"] == "27.2.12479018" &&
            (nativeTools["androidMinSdk"] as? Number)?.toInt() == 24 &&
            buildArchive["path"] == "lib/libcommercial_sdk_ffi.a" &&
            buildArchive["sha256"] == ANDROID_DIRECT_RUNTIME_ARCHIVE_SHA256 &&
            (buildArchive["size"] as? Number)?.toLong() == archive.length() &&
            buildHeader["path"] == "include/commercial_sdk.h" &&
            buildHeader["sha256"] == ANDROID_DIRECT_RUNTIME_HEADER_SHA256 &&
            (buildHeader["size"] as? Number)?.toLong() == header.length() &&
            archive.sha256() == ANDROID_DIRECT_RUNTIME_ARCHIVE_SHA256 &&
            header.sha256() == ANDROID_DIRECT_RUNTIME_HEADER_SHA256
        if (!packageMatches) {
            throw GradleException("scCommercialRuntimeSdkRoot_identity_mismatch")
        }
        source.copyTo(outputDir.resolve("commercial-runtime-config.json"), overwrite = true)
    }
}

tasks.matching { it.name.startsWith("merge") && it.name.endsWith("Assets") }.configureEach {
    dependsOn(prepareCommercialRuntimeConfigAssets)
}

// Legacy/no-config Direct remains available for development, not a launch release. Reuse the
// existing asset/SDK validator rather than introducing another runtime configuration parser.
val validateDirectReleaseRuntimeInputs = tasks.register("validateDirectReleaseRuntimeInputs") {
    group = "verification"
    description = "Requires the existing Runtime config and pinned SDK for a Direct release."
    dependsOn(prepareCommercialRuntimeConfigAssets)
    doFirst {
        if (configuredPurchaseChannel == "approved-direct-apk" && configuredRuntimeConfigPath == null) {
            throw GradleException("android_direct_release_requires_runtime_config")
        }
    }
}

tasks.matching { it.name == "preStandardReleaseBuild" }.configureEach {
    dependsOn(validateDirectReleaseRuntimeInputs)
}

dependencies {
    implementation(project(":protocol"))
    implementation(project(":core-wire"))
    implementation("com.huawei.hms:iap:6.13.0.300")
    // SecretStore seals the SC-AUTH-v1 per-pair secret with framework AndroidKeyStore AES-256-GCM.
    // Huawei IAP is the only Store SDK and is an untrusted purchase-reference effect. Dropped
    // androidx.security-crypto because the deprecated alpha threw during keystore invalidation and prefs
    // corruption, crashing the wireless handshake. Both helper and release builds now share this Gradle graph.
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
