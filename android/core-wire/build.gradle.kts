plugins {
    id("com.android.library")
}

android {
    namespace = "com.superconnect.core.wire"
    compileSdk = 35
    buildToolsVersion = "35.0.0"
    ndkVersion = "27.2.12479018"

    defaultConfig {
        minSdk = 24
        ndk { abiFilters += "arm64-v8a" }
        externalNativeBuild {
            cmake {
                // NDK r27 needs an explicit opt-in for 16 KiB page-size devices.
                arguments += "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"
                arguments += "-DSC_REPO_ROOT=${rootProject.projectDir.parentFile.absolutePath}"
            }
        }
    }
    flavorDimensions += "edition"
    productFlavors {
        create("standard") {
            dimension = "edition"
            externalNativeBuild { cmake { arguments += "-DSC_ANDROID_STANDARD_SOURCE_SESSION=ON" } }
        }
        create("root") {
            dimension = "edition"
            // The internal package is only an alternate app identity. It must consume the same
            // full Standard receiver/source JNI composition and Rust ABI as the maintained flavor.
            externalNativeBuild { cmake { arguments += "-DSC_ANDROID_STANDARD_SOURCE_SESSION=ON" } }
        }
    }
    externalNativeBuild {
        cmake {
            path = file("CMakeLists.txt")
            version = "3.22.1"
        }
    }
}
