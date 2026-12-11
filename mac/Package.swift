// swift-tools-version: 5.9
import PackageDescription
import Foundation

let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path

#if arch(arm64)
let coreFFIHostTarget = "aarch64-apple-darwin"
#elseif arch(x86_64)
let coreFFIHostTarget = "x86_64-apple-darwin"
#else
#error("active Mac Core FFI supports Apple arm64 and x86_64 hosts only")
#endif

let defaultCoreFFILibraryPath = "\(repositoryRoot)/.build/core-ffi/\(coreFFIHostTarget)/ffi-release"
let coreFFILibraryPath = ProcessInfo.processInfo.environment["SC_MAC_CORE_FFI_LIBRARY_PATH"]
    ?? defaultCoreFFILibraryPath
let defaultCommercialFFILibraryPath = "\(repositoryRoot)/.build/commercial-ffi/\(coreFFIHostTarget)/ffi-release"
let commercialFFILibraryPath = ProcessInfo.processInfo.environment["SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH"]
    ?? defaultCommercialFFILibraryPath
let defaultCommercialRuntimeSDKLibraryPath = "\(repositoryRoot)/.build/commercial-runtime-sdk/apple-universal/lib"
let commercialRuntimeSDKLibraryPath = ProcessInfo.processInfo.environment[
    "SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH"
] ?? defaultCommercialRuntimeSDKLibraryPath
let defaultCommercialRuntimeSDKIncludePath = "\(repositoryRoot)/commercial/sdk/include"
let commercialRuntimeSDKIncludePath = ProcessInfo.processInfo.environment[
    "SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH"
] ?? defaultCommercialRuntimeSDKIncludePath
let commercialRuntimeSDKArchive = "\(commercialRuntimeSDKLibraryPath)/libcommercial_sdk_ffi.a"
let commercialRuntimeSDKEnabled = FileManager.default.fileExists(atPath: commercialRuntimeSDKArchive)
    && FileManager.default.fileExists(
        atPath: "\(commercialRuntimeSDKIncludePath)/commercial_sdk.h"
    )
let guiComposition = ProcessInfo.processInfo.environment["SC_MAC_GUI_COMPOSITION"] ?? "standard"
if !FileManager.default.fileExists(
    atPath: "\(coreFFILibraryPath)/libsuperconnect_core.a"
) {
    fatalError(
        "mac_canonical_rust_core_required: \(coreFFILibraryPath)/libsuperconnect_core.a"
    )
}
if !FileManager.default.fileExists(
    atPath: "\(commercialFFILibraryPath)/libsuperconnect_commercial.a"
) {
    fatalError(
        "mac_commercial_license_verifier_required: \(commercialFFILibraryPath)/libsuperconnect_commercial.a"
    )
}
let canonicalCoreRetentionLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-Xlinker", "-u", "-Xlinker", "_sc_core_abi_identity_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_input_sequenced_encode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_input_sequenced_decode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_capability_intent_wire_encode_v2",
        "-Xlinker", "-u", "-Xlinker", "_sc_capability_intent_wire_decode_v2",
        "-Xlinker", "-u", "-Xlinker", "_sc_capability_intent_profile_wire_encode_v2",
        "-Xlinker", "-u", "-Xlinker", "_sc_capability_intent_profile_wire_decode_v2",
        "-Xlinker", "-u", "-Xlinker", "_sc_video_config_wire_encode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_video_config_wire_decode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_session_hello_wire_encode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_session_hello_wire_decode_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_context_derive_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_sealer_new_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_sealer_free_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_opener_new_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_opener_free_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_seal_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_record_open_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_new_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_free_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_observe_record_version_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_apply_session_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_record_material_prepared_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_records_activated_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_pop_effect_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_snapshot_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_seal_frame_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_push_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_next_inbound_v1",
        "-Xlinker", "-u", "-Xlinker", "_sc_secure_connection_consume_inbound_v1",
    ]),
]
let appLinkerSettings: [LinkerSetting] = [
    .linkedFramework("AppKit"),
    .linkedFramework("SwiftUI"),
    .linkedFramework("ServiceManagement"),
] + canonicalCoreRetentionLinkerSettings
let commercialRetentionLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-L", commercialFFILibraryPath,
        "-Xlinker", "-u", "-Xlinker", "_sc_commercial_grant_verify_v1",
    ]),
    .linkedLibrary("superconnect_commercial"),
]
let commercialRuntimeSDKTargetDependencies: [Target.Dependency] = commercialRuntimeSDKEnabled
    ? ["SuperconnectCommercialRuntimeFFI"]
    : []
let commercialRuntimeSDKSwiftSettings: [SwiftSetting] = commercialRuntimeSDKEnabled
    ? [.define("SC_COMMERCIAL_RUNTIME_SDK")]
    : []
let commercialRuntimeSDKLinkerSettings: [LinkerSetting] = commercialRuntimeSDKEnabled
    ? [
        .unsafeFlags(["-L", commercialRuntimeSDKLibraryPath]),
        .linkedLibrary("commercial_sdk_ffi"),
    ]
    : []
let macCommercialTargetDependencies: [Target.Dependency] =
    ["SuperconnectBaselineEntitlement"] + commercialRuntimeSDKTargetDependencies
let macCommercialTargetLinkerSettings: [LinkerSetting] = [
    .linkedFramework("Security"),
    .linkedFramework("CryptoKit"),
] + commercialRuntimeSDKLinkerSettings

let package = Package(
    name: "Superconnect",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SuperconnectDesignSystem", targets: ["SuperconnectDesignSystem"]),
        .library(name: "SuperconnectCore", targets: ["SuperconnectCore"]),
        .library(name: "SuperconnectMacPlatform", targets: ["SuperconnectMacPlatform"]),
        .library(name: "SuperconnectMacCommercial", targets: ["SuperconnectMacCommercial"]),
        .library(name: "SuperconnectBaselineEntitlement", targets: ["SuperconnectBaselineEntitlement"]),
        .library(name: "SuperconnectCommercialFFI", targets: ["SuperconnectCommercialFFI"]),
        .library(name: "SuperconnectPrivateMirrorPrimary", targets: ["SuperconnectPrivateMirrorPrimary"]),
        .library(name: "SuperconnectPrivateReverseSink", targets: ["SuperconnectPrivateReverseSink"]),
        .library(name: "SuperconnectPrivateUdp", targets: ["SuperconnectPrivateUdp"]),
        .executable(name: "superconnect-app-standard-composition", targets: ["superconnect-app-standard-composition"]),
        .executable(name: "superconnect-mac", targets: ["superconnect-mac"]),
        .executable(name: "superconnect-probe", targets: ["superconnect-probe"]),
    ],
    targets: [
        // Value-only collaboration palette and reusable SwiftUI styles. This target deliberately
        // contains no product-tier or platform-runtime behavior and is shared by all adapters.
        .target(
            name: "SuperconnectDesignSystem",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),

        // Reverse-engineered private CoreGraphics ObjC interfaces (CGVirtualDisplay*).
        .target(name: "CGVirtualDisplayPrivate"),

        .target(
            name: "SuperconnectCoreFFI",
            path: "Sources/SuperconnectCoreFFI",
            publicHeadersPath: "include"
        ),
        .target(
            name: "SuperconnectCommercialFFI",
            path: "Sources/SuperconnectCommercialFFI",
            publicHeadersPath: "include",
            linkerSettings: commercialRetentionLinkerSettings
        ),

        // L0–L3 transport-agnostic core. Wire codecs, auth primitives, and the semantic Session
        // reducer execute in the Rust archive; Swift retains the platform effect drivers.
        .target(
            name: "SuperconnectCore",
            dependencies: ["SuperconnectCoreFFI"],
            linkerSettings: [
                .unsafeFlags(["-L", coreFFILibraryPath]),
                .linkedLibrary("superconnect_core"),
            ]
        ),

        // macOS-owned persistence and signing facts. The portable Session receives only the
        // resulting value identity and secure-store abstraction; it never reaches into defaults
        // or Keychain itself.
        .target(
            name: "SuperconnectMacPlatform",
            dependencies: ["SuperconnectCore"],
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(
            name: "SuperconnectMacCommercial",
            dependencies: macCommercialTargetDependencies,
            swiftSettings: commercialRuntimeSDKSwiftSettings,
            linkerSettings: macCommercialTargetLinkerSettings
        ),

        // L4 macOS producer: virtual display, screen capture, hardware encode,
        // input injection. Uses private + system frameworks → macOS only.
        .target(
            name: "SuperconnectProducer",
            dependencies: ["SuperconnectCore", "SuperconnectCoreFFI", "CGVirtualDisplayPrivate"],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),

        // L4 private Mac sink runtime: TCP listener, H.264/HEVC decoder, and AppKit render surface.
        .target(
            name: "SuperconnectPrivateReverseSink",
            dependencies: ["SuperconnectCore", "SuperconnectCoreFFI", "SuperconnectDesignSystem"],
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
            ]
        ),

        // Product-composition proof root for the sole Standard sender product.
        .target(
            name: "SuperconnectAppStandardComposition",
            dependencies: [
                "SuperconnectCore",
                "SuperconnectMacPlatform",
                "SuperconnectMacCommercial",
                "SuperconnectBaselineEntitlement",
                "SuperconnectPrivateMirrorPrimary",
                "SuperconnectPrivateReverseSink",
                "SuperconnectPrivateUdp",
                "SuperconnectProducer",
            ],
            path: "Sources/SuperconnectAppBaselineComposition"
        ),
        .target(
            name: "SuperconnectBaselineEntitlement",
            dependencies: ["SuperconnectCommercialFFI"]
        ),
        .target(
            name: "SuperconnectPrivateMirrorPrimary",
            dependencies: ["SuperconnectCore", "SuperconnectProducer"],
            linkerSettings: [.linkedFramework("CoreGraphics")]
        ),
        .target(
            name: "SuperconnectPrivateUdp",
            dependencies: ["SuperconnectCore", "SuperconnectCoreFFI"]
        ),
        .executableTarget(
            name: "superconnect-app-standard-composition",
            dependencies: ["SuperconnectAppStandardComposition"],
            path: "Sources/superconnect-app-standard-composition"
        ),

        // The Mac app: Phase 0 connectivity client + Phase 1 `--produce` host.
        .executableTarget(
            name: "superconnect-mac",
            dependencies: ["SuperconnectCore", "SuperconnectMacPlatform", "SuperconnectProducer"]
        ),

        // Phase 1 probe: validate virtual display + capture + encode pipeline.
        .executableTarget(name: "superconnect-probe", dependencies: ["SuperconnectProducer", "SuperconnectCore"]),

        // Cross-language conformance: asserts proto/vectors.json.
        .testTarget(
            name: "SuperconnectCoreTests",
            dependencies: ["SuperconnectCore", "SuperconnectCoreFFI", "SuperconnectPrivateUdp"],
            swiftSettings: [
                .define("SC_RUST_SESSION_TESTS"),
            ]
        ),
        .testTarget(
            name: "SuperconnectMacPlatformTests",
            dependencies: [
                "SuperconnectMacPlatform",
                "SuperconnectMacCommercial",
                "SuperconnectBaselineEntitlement",
                "SuperconnectCore",
            ],
            resources: [
                .copy("commercial-runtime-config.json"),
                .copy("sc-license-v2-native-fixture.json"),
            ],
            swiftSettings: commercialRuntimeSDKSwiftSettings
        ),

        // Experimental consumer: Producer→Consumer codec round-trip (encode → decode → verify),
        // so the reverse media path's decoder is validated WITHOUT a device or the tablet-host side.
        .testTarget(
            name: "SuperconnectConsumerTests",
            dependencies: [
                "SuperconnectPrivateMirrorPrimary",
                "SuperconnectPrivateReverseSink",
                "SuperconnectProducer",
                "SuperconnectDesignSystem",
            ]
        ),
    ]
)

if commercialRuntimeSDKEnabled {
    package.targets.append(.target(
        name: "SuperconnectCommercialRuntimeFFI",
        path: "Sources/SuperconnectCommercialRuntimeFFI",
        publicHeadersPath: "include",
        cSettings: [
            .unsafeFlags(["-I", commercialRuntimeSDKIncludePath]),
        ],
        linkerSettings: commercialRuntimeSDKLinkerSettings
    ))
}

let standardAppDependencies: [Target.Dependency] = [
    "SuperconnectAppStandardComposition",
    "SuperconnectBaselineEntitlement",
    "SuperconnectCommercialFFI",
    "SuperconnectCore",
    "SuperconnectCoreFFI",
    "SuperconnectDesignSystem",
    "SuperconnectMacPlatform",
    "SuperconnectMacCommercial",
    "SuperconnectPrivateMirrorPrimary",
    "SuperconnectPrivateReverseSink",
    "SuperconnectPrivateUdp",
    "SuperconnectProducer",
]

switch guiComposition {
case "standard":
    package.products.append(.executable(name: "superconnect-app-standard", targets: ["superconnect-app-standard"]))
    package.targets.append(.executableTarget(
        name: "superconnect-app-standard",
        dependencies: standardAppDependencies,
        path: "Sources/superconnect-app",
        swiftSettings: [
            .define("SC_STANDARD_GUI_COMPOSITION"),
            .define("SC_MAC_PRIVATE_RECEIVER"),
        ],
        linkerSettings: appLinkerSettings + commercialRetentionLinkerSettings
    ))
    package.targets.append(.testTarget(
        name: "SuperconnectAppTests",
        dependencies: [
            "superconnect-app-standard",
            "SuperconnectBaselineEntitlement",
            "SuperconnectMacPlatform",
            "SuperconnectPrivateMirrorPrimary",
            "SuperconnectPrivateReverseSink",
        ],
        swiftSettings: [.define("SC_MAC_PRIVATE_RECEIVER")]
    ))
default:
    fatalError("SC_MAC_GUI_COMPOSITION must be standard or unset")
}
