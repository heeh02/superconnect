package com.superconnect.receiver

import org.json.JSONObject
import java.io.File

private fun successorAndroidConfig(environment: String): JSONObject {
    val successor = JSONObject(File("commercial/sdk/config-successor-v2.json").readText())
    val platforms = successor.getJSONArray("directLicenseV2")
    val android = (0 until platforms.length())
        .map(platforms::getJSONObject)
        .single { it.getString("platform") == "android" }
    return android.getJSONObject("operatorConfigs").getJSONObject(environment)
}

private fun copyConfig(value: JSONObject): JSONObject = JSONObject(value.toString())

fun main() {
    var checks = 0
    fun expect(value: Boolean) {
        check(value)
        checks += 1
    }
    fun rejected(value: JSONObject) {
        expect(runCatching {
            CommercialRuntimeConfiguration.parseOperatorJson(value.toString())
        }.isFailure)
    }

    val sandbox = successorAndroidConfig("sandbox")
    val production = successorAndroidConfig("production")
    val sandboxParsed = CommercialRuntimeConfiguration.parseOperatorJson(sandbox.toString())
    val productionParsed = CommercialRuntimeConfiguration.parseOperatorJson(production.toString())
    expect(sandboxParsed.environment == "sandbox")
    expect(productionParsed.environment == "production")
    expect(sandboxParsed.sdkVersion == "1.3.0" && productionParsed.sdkVersion == "1.3.0")
    expect(sandboxParsed.licenseV2Trust.issuer == sandboxParsed.serviceOrigin)
    expect(productionParsed.licenseV2Trust.issuer == productionParsed.serviceOrigin)
    expect(sandboxParsed.licenseV2Trust.audience == CommercialRuntimeV2Authority.ANDROID_AUDIENCE)
    expect(productionParsed.licenseV2Trust.audience == CommercialRuntimeV2Authority.ANDROID_AUDIENCE)

    val injected = JSONObject(sandboxParsed.toJson("android-installation-fixture", ByteArray(32) { 7 }))
    expect(injected.getJSONObject("device").getString("installationId") ==
        "android-installation-fixture")
    expect(injected.getJSONObject("device").getString("publicKeyThumbprint").length == 43)
    expect(injected.getJSONObject("licenseV2Trust").getString("tokenType") == "SC-LICENSE-v2")
    expect(!sandbox.has("device") && !production.has("device"))

    val wrongAudience = copyConfig(sandbox)
    wrongAudience.getJSONObject("licenseV2Trust").put("audience", "com.superconnect.mac")
    rejected(wrongAudience)

    val wrongKey = copyConfig(sandbox)
    wrongKey.getJSONObject("licenseV2Trust").getJSONArray("verificationKeys")
        .getJSONObject(0)
        .put("publicKeySec1Base64Url", CommercialRuntimeV2Authority.PRODUCTION_KEY_SEC1_BASE64URL)
    rejected(wrongKey)

    val wrongKeyId = copyConfig(sandbox)
    wrongKeyId.getJSONObject("licenseV2Trust").getJSONArray("verificationKeys")
        .getJSONObject(0).put("keyId", CommercialRuntimeV2Authority.PRODUCTION_KEY_ID)
    rejected(wrongKeyId)

    val wrongEnvironment = copyConfig(sandbox).put("environment", "production")
    rejected(wrongEnvironment)

    val wrongOrigin = copyConfig(sandbox).put("serviceOrigin", "https://account.example.test")
    rejected(wrongOrigin)

    val wrongHostedOrigin = copyConfig(sandbox)
    wrongHostedOrigin.put("trustedHostedFlowOrigins", org.json.JSONArray(
        listOf("https://attacker.example"),
    ))
    rejected(wrongHostedOrigin)

    val oldSdk = copyConfig(sandbox)
    oldSdk.getJSONObject("sdk").put("version", "1.1.0")
    rejected(oldSdk)

    val noTrust = copyConfig(sandbox).also { it.remove("licenseV2Trust") }
    rejected(noTrust)

    val staticDevice = copyConfig(sandbox).put("device", JSONObject())
    rejected(staticDevice)

    val reversedWindow = copyConfig(sandbox)
    reversedWindow.getJSONObject("licenseV2Trust").getJSONArray("verificationKeys")
        .getJSONObject(0).put("verifyUntil", 1L).put("verifyFrom", 2L)
    rejected(reversedWindow)

    val changedWindow = copyConfig(sandbox)
    changedWindow.getJSONObject("licenseV2Trust").getJSONArray("verificationKeys")
        .getJSONObject(0).put("verifyFrom", 2L).put("verifyUntil", 4_102_444_800L)
    rejected(changedWindow)

    val fractionalWindow = copyConfig(sandbox)
    fractionalWindow.getJSONObject("licenseV2Trust").getJSONArray("verificationKeys")
        .getJSONObject(0).put("verifyFrom", 1.5).put("verifyUntil", 4_102_444_800L)
    rejected(fractionalWindow)

    val duplicateHost = copyConfig(sandbox)
    duplicateHost.put("trustedHostedFlowOrigins", org.json.JSONArray(
        listOf(sandboxParsed.serviceOrigin, sandboxParsed.serviceOrigin),
    ))
    rejected(duplicateHost)

    println("android commercial Runtime SDK 1.3 config parser checks ok ($checks cases)")
}
