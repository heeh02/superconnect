#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_runtime.hpp"
#include "win/windows_commercial_storage.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <iterator>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <bcrypt.h>
#include <shlobj.h>
#include <windows.h>
#endif

namespace superconnect {

#ifdef _WIN32
namespace {

using Bytes = std::vector<std::uint8_t>;
constexpr std::size_t kMaximumProtectedDeviceBytes = 4'096;
// Keep the baseline entropy so a previously generated DPAPI device key remains the same device
// identity across this composition wave.
constexpr char kDeviceEntropy[] = "Superconnect:SC-LICENSE-v1:Windows-user-cache";
constexpr char kDeviceMagic[] = "SC-WINDOWS-P256-v1";
constexpr char kRuntimeInstallationEntropy[] =
    "Superconnect:CommercialRuntime:Windows-installation-v1";
constexpr char kRuntimeInstallationMagic[] = "SC-WINDOWS-RUNTIME-INSTALL-v1";

std::mutex gDeviceProofMutex;
std::optional<WindowsListenerFence> gCompletedDeviceProof;

std::optional<std::filesystem::path> device_key_path() {
    const auto root = windows_commercial_local_app_data();
    if (!root) return std::nullopt;
    return *root / L"Superconnect" / L"Device" / L"device-p256.bin";
}

std::optional<std::filesystem::path> runtime_installation_path() {
    const auto root = windows_commercial_local_app_data();
    if (!root) return std::nullopt;
    return *root / L"Superconnect" / L"Commercial" / L"runtime-installation.bin";
}

void append_u32(Bytes& output, std::uint32_t value) {
    output.push_back(static_cast<std::uint8_t>(value & 0xFFU));
    output.push_back(static_cast<std::uint8_t>((value >> 8U) & 0xFFU));
    output.push_back(static_cast<std::uint8_t>((value >> 16U) & 0xFFU));
    output.push_back(static_cast<std::uint8_t>((value >> 24U) & 0xFFU));
}

std::optional<std::uint32_t> take_u32(std::span<const std::uint8_t> input, std::size_t& offset) {
    if (offset + 4 > input.size()) return std::nullopt;
    const auto value = static_cast<std::uint32_t>(input[offset])
        | (static_cast<std::uint32_t>(input[offset + 1]) << 8U)
        | (static_cast<std::uint32_t>(input[offset + 2]) << 16U)
        | (static_cast<std::uint32_t>(input[offset + 3]) << 24U);
    offset += 4;
    return value;
}

struct DeviceKeyMaterial final {
    Bytes publicKey;
    Bytes privateKey;
};

std::optional<DeviceKeyMaterial> load_device_key_material() {
    const auto path = device_key_path();
    if (!path) return std::nullopt;
    auto record = windows_commercial_read_file(*path, kMaximumProtectedDeviceBytes + 256);
    if (!record || record->size() < sizeof(kDeviceMagic) - 1 + 8) return std::nullopt;
    std::size_t offset = sizeof(kDeviceMagic) - 1;
    if (!std::equal(
            std::begin(kDeviceMagic), std::end(kDeviceMagic) - 1, record->begin())) {
        windows_commercial_wipe(*record);
        return std::nullopt;
    }
    const auto publicSize = take_u32(*record, offset);
    if (!publicSize || *publicSize != 65 || offset + *publicSize > record->size()) {
        windows_commercial_wipe(*record);
        return std::nullopt;
    }
    Bytes publicKey(record->begin() + static_cast<std::ptrdiff_t>(offset),
                    record->begin() + static_cast<std::ptrdiff_t>(offset + *publicSize));
    offset += *publicSize;
    const auto protectedSize = take_u32(*record, offset);
    if (!protectedSize || *protectedSize == 0 || *protectedSize > kMaximumProtectedDeviceBytes
        || offset + *protectedSize != record->size()) {
        windows_commercial_wipe(*record);
        windows_commercial_wipe(publicKey);
        return std::nullopt;
    }
    auto privateKey = windows_commercial_unprotect(
        std::span<const std::uint8_t>(record->data() + offset, *protectedSize),
        kDeviceEntropy, kMaximumProtectedDeviceBytes);
    windows_commercial_wipe(*record);
    if (!privateKey || privateKey->empty() || publicKey.front() != 0x04) {
        if (privateKey) windows_commercial_wipe(*privateKey);
        windows_commercial_wipe(publicKey);
        return std::nullopt;
    }
    return DeviceKeyMaterial{std::move(publicKey), std::move(*privateKey)};
}

std::optional<std::array<std::uint8_t, 32>> sha256(std::span<const std::uint8_t> input) {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    std::vector<std::uint8_t> object;
    std::array<std::uint8_t, 32> digest{};
    ULONG objectLength = 0;
    ULONG digestLength = 0;
    ULONG propertyBytes = 0;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
            &algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) return std::nullopt;
    const bool properties = BCRYPT_SUCCESS(BCryptGetProperty(
        algorithm, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&objectLength),
        sizeof(objectLength), &propertyBytes, 0))
        && BCRYPT_SUCCESS(BCryptGetProperty(
            algorithm, BCRYPT_HASH_LENGTH, reinterpret_cast<PUCHAR>(&digestLength),
            sizeof(digestLength), &propertyBytes, 0))
        && objectLength != 0 && digestLength == digest.size();
    if (properties) {
        object.resize(objectLength);
        if (BCRYPT_SUCCESS(BCryptCreateHash(
                algorithm, &hash, object.data(), objectLength, nullptr, 0, 0))
            && BCRYPT_SUCCESS(BCryptHashData(
                hash, const_cast<PUCHAR>(reinterpret_cast<const UCHAR*>(input.data())),
                static_cast<ULONG>(input.size()), 0))
            && BCRYPT_SUCCESS(BCryptFinishHash(
                hash, digest.data(), static_cast<ULONG>(digest.size()), 0))) {
            BCryptDestroyHash(hash);
            BCryptCloseAlgorithmProvider(algorithm, 0);
            windows_commercial_wipe(object);
            return digest;
        }
    }
    if (hash) BCryptDestroyHash(hash);
    if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    windows_commercial_wipe(object);
    return std::nullopt;
}

std::optional<Bytes> generate_device_public_sec1() {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_KEY_HANDLE key = nullptr;
    ULONG publicLength = 0;
    ULONG privateLength = 0;
    Bytes publicBlob;
    Bytes privateBlob;
    std::optional<Bytes> publicSec1;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
            &algorithm, BCRYPT_ECDSA_P256_ALGORITHM, nullptr, 0))) return std::nullopt;
    if (BCRYPT_SUCCESS(BCryptGenerateKeyPair(algorithm, &key, 256, 0))
        && BCRYPT_SUCCESS(BCryptFinalizeKeyPair(key, 0))
        && BCRYPT_SUCCESS(BCryptExportKey(
            key, nullptr, BCRYPT_ECCPUBLIC_BLOB, nullptr, 0, &publicLength, 0))
        && BCRYPT_SUCCESS(BCryptExportKey(
            key, nullptr, BCRYPT_ECCPRIVATE_BLOB, nullptr, 0, &privateLength, 0))) {
        publicBlob.resize(publicLength);
        privateBlob.resize(privateLength);
        if (BCRYPT_SUCCESS(BCryptExportKey(
                key, nullptr, BCRYPT_ECCPUBLIC_BLOB, publicBlob.data(), publicLength,
                &publicLength, 0))
            && BCRYPT_SUCCESS(BCryptExportKey(
                key, nullptr, BCRYPT_ECCPRIVATE_BLOB, privateBlob.data(), privateLength,
                &privateLength, 0))
            && publicBlob.size() >= sizeof(BCRYPT_ECCKEY_BLOB)) {
            const auto* header = reinterpret_cast<const BCRYPT_ECCKEY_BLOB*>(publicBlob.data());
            const auto coordinateBytes = static_cast<std::size_t>(header->cbKey);
            const auto required = sizeof(BCRYPT_ECCKEY_BLOB) + coordinateBytes * 2;
            if (header->cbKey == 32 && publicBlob.size() >= required) {
                Bytes value(65);
                value[0] = 0x04;
                std::copy(
                    publicBlob.begin() + static_cast<std::ptrdiff_t>(sizeof(BCRYPT_ECCKEY_BLOB)),
                    publicBlob.begin() + static_cast<std::ptrdiff_t>(required), value.begin() + 1);
                publicSec1 = std::move(value);
            }
        }
    }
    if (key) BCryptDestroyKey(key);
    if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    windows_commercial_wipe(publicBlob);
    if (!publicSec1 || privateBlob.empty()) {
        windows_commercial_wipe(privateBlob);
        return std::nullopt;
    }
    auto protectedPrivate = windows_commercial_protect(
        privateBlob, kDeviceEntropy, kMaximumProtectedDeviceBytes);
    windows_commercial_wipe(privateBlob);
    if (!protectedPrivate) return std::nullopt;
    Bytes record;
    record.insert(record.end(), std::begin(kDeviceMagic), std::end(kDeviceMagic) - 1);
    append_u32(record, static_cast<std::uint32_t>(publicSec1->size()));
    record.insert(record.end(), publicSec1->begin(), publicSec1->end());
    append_u32(record, static_cast<std::uint32_t>(protectedPrivate->size()));
    record.insert(record.end(), protectedPrivate->begin(), protectedPrivate->end());
    const auto path = device_key_path();
    const bool written = path && windows_commercial_write_file_atomically(*path, record);
    windows_commercial_wipe(record);
    windows_commercial_wipe(*protectedPrivate);
    if (!written) {
        windows_commercial_wipe(*publicSec1);
        return std::nullopt;
    }
    return publicSec1;
}

bool valid_runtime_identifier(std::string_view value) noexcept {
    return value.size() == 43 && std::all_of(value.begin(), value.end(), [](unsigned char byte) {
        return (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z')
            || (byte >= '0' && byte <= '9') || byte == '-' || byte == '_';
    });
}

std::optional<std::string> load_or_create_installation_id(std::string_view thumbprint) {
    const auto path = runtime_installation_path();
    if (!path || !valid_runtime_identifier(thumbprint)) return std::nullopt;
    if (auto protectedBytes = windows_commercial_read_file(*path, 512)) {
        auto clear = windows_commercial_unprotect(
            *protectedBytes, kRuntimeInstallationEntropy, 256);
        windows_commercial_wipe(*protectedBytes);
        if (clear) {
            const std::string_view record(
                reinterpret_cast<const char*>(clear->data()), clear->size());
            const std::string prefix = std::string(kRuntimeInstallationMagic) + "\n"
                + std::string(thumbprint) + "\n";
            if (record.size() == prefix.size() + 43 && record.substr(0, prefix.size()) == prefix) {
                const std::string identifier(record.substr(prefix.size()));
                windows_commercial_wipe(*clear);
                if (valid_runtime_identifier(identifier)) return identifier;
            } else {
                windows_commercial_wipe(*clear);
            }
        }
    }

    std::array<std::uint8_t, 32> random{};
    if (!BCRYPT_SUCCESS(BCryptGenRandom(
            nullptr, random.data(), static_cast<ULONG>(random.size()),
            BCRYPT_USE_SYSTEM_PREFERRED_RNG))) return std::nullopt;
    const auto identifier = windows_base64url_encode(random);
    windows_commercial_wipe(random);
    if (!identifier || !valid_runtime_identifier(*identifier)) return std::nullopt;
    const std::string record = std::string(kRuntimeInstallationMagic) + "\n"
        + std::string(thumbprint) + "\n" + *identifier;
    auto protectedBytes = windows_commercial_protect(
        std::span<const std::uint8_t>(
            reinterpret_cast<const std::uint8_t*>(record.data()), record.size()),
        kRuntimeInstallationEntropy, 256);
    if (!protectedBytes) return std::nullopt;
    const bool stored = windows_commercial_write_file_atomically(*path, *protectedBytes);
    windows_commercial_wipe(*protectedBytes);
    return stored ? identifier : std::nullopt;
}

std::optional<Bytes> der_signature(std::span<const std::uint8_t> raw) {
    if (raw.size() != 64) return std::nullopt;
    auto integer = [](std::span<const std::uint8_t> value) {
        std::size_t offset = 0;
        while (offset + 1 < value.size() && value[offset] == 0) ++offset;
        const bool pad = (value[offset] & 0x80U) != 0;
        Bytes output;
        output.reserve(value.size() - offset + (pad ? 1 : 0) + 2);
        output.push_back(0x02);
        output.push_back(static_cast<std::uint8_t>(
            value.size() - offset + (pad ? 1 : 0)));
        if (pad) output.push_back(0);
        output.insert(
            output.end(), value.begin() + static_cast<std::ptrdiff_t>(offset), value.end());
        return output;
    };
    const auto r = integer(raw.first(32));
    const auto s = integer(raw.subspan(32, 32));
    const auto sequenceLength = r.size() + s.size();
    if (sequenceLength > 127) return std::nullopt;
    Bytes output;
    output.reserve(sequenceLength + 2);
    output.push_back(0x30);
    output.push_back(static_cast<std::uint8_t>(sequenceLength));
    output.insert(output.end(), r.begin(), r.end());
    output.insert(output.end(), s.begin(), s.end());
    return output;
}

struct SignedDeviceMessage final {
    Bytes publicKey;
    Bytes signatureDER;
};

std::optional<SignedDeviceMessage> sign_device_message(
    std::span<const std::uint8_t> message
) {
    auto material = load_device_key_material();
    if (!material) {
        static_cast<void>(windows_platform_device_key_thumbprint());
        material = load_device_key_material();
    }
    if (!material) return std::nullopt;
    auto digest = sha256(message);
    if (!digest) {
        windows_commercial_wipe(material->privateKey);
        windows_commercial_wipe(material->publicKey);
        return std::nullopt;
    }
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_KEY_HANDLE key = nullptr;
    Bytes rawSignature(64);
    ULONG signatureLength = 0;
    const bool imported = BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
        &algorithm, BCRYPT_ECDSA_P256_ALGORITHM, nullptr, 0))
        && BCRYPT_SUCCESS(BCryptImportKeyPair(
            algorithm, nullptr, BCRYPT_ECCPRIVATE_BLOB, &key,
            material->privateKey.data(), static_cast<ULONG>(material->privateKey.size()), 0));
    const bool signedValue = imported && BCRYPT_SUCCESS(BCryptSignHash(
        key, nullptr, digest->data(), static_cast<ULONG>(digest->size()),
        rawSignature.data(), static_cast<ULONG>(rawSignature.size()), &signatureLength, 0))
        && signatureLength == rawSignature.size();
    if (key) BCryptDestroyKey(key);
    if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    windows_commercial_wipe(*digest);
    windows_commercial_wipe(material->privateKey);
    auto publicKey = std::move(material->publicKey);
    if (!signedValue) {
        windows_commercial_wipe(rawSignature);
        windows_commercial_wipe(publicKey);
        return std::nullopt;
    }
    const auto der = der_signature(rawSignature);
    windows_commercial_wipe(rawSignature);
    if (!der) {
        windows_commercial_wipe(publicKey);
        return std::nullopt;
    }
    return SignedDeviceMessage{std::move(publicKey), std::move(*der)};
}

std::optional<WindowsCommercialDeviceProof> sign_device_proof(
    const WindowsCommercialDeviceChallenge& challenge
) {
    auto material = load_device_key_material();
    if (!material) {
        static_cast<void>(windows_platform_device_key_thumbprint());
        material = load_device_key_material();
    }
    if (!material) return std::nullopt;
    auto message = windows_device_proof_message(challenge, material->publicKey);
    windows_commercial_wipe(material->privateKey);
    windows_commercial_wipe(material->publicKey);
    if (!message) return std::nullopt;
    auto signedMessage = sign_device_message(*message);
    windows_commercial_wipe(*message);
    if (!signedMessage) return std::nullopt;
    return WindowsCommercialDeviceProof{
        challenge.challengeId,
        std::move(signedMessage->publicKey),
        std::move(signedMessage->signatureDER),
    };
}

}  // namespace
#endif

std::optional<std::array<std::uint8_t, 32>> windows_platform_device_key_thumbprint() {
#ifdef _WIN32
    auto material = load_device_key_material();
    if (material) {
        const auto result = sha256(material->publicKey);
        windows_commercial_wipe(material->privateKey);
        windows_commercial_wipe(material->publicKey);
        return result;
    }
    auto publicKey = generate_device_public_sec1();
    if (!publicKey || publicKey->size() != 65) return std::nullopt;
    const auto result = sha256(*publicKey);
    windows_commercial_wipe(*publicKey);
    return result;
#else
    return std::nullopt;
#endif
}

std::optional<WindowsCommercialRuntimeDevice>
windows_platform_commercial_runtime_device() {
#ifdef _WIN32
    auto material = load_device_key_material();
    if (!material) {
        auto generated = generate_device_public_sec1();
        if (generated) windows_commercial_wipe(*generated);
        material = load_device_key_material();
    }
    if (!material) return std::nullopt;
    const auto thumbprint = sha256(material->publicKey);
    const auto thumbprintText = thumbprint
        ? windows_base64url_encode(*thumbprint) : std::nullopt;
    const auto installationId = thumbprintText
        ? load_or_create_installation_id(*thumbprintText) : std::nullopt;
    windows_commercial_wipe(material->privateKey);
    if (!thumbprint || !thumbprintText || !installationId) {
        windows_commercial_wipe(material->publicKey);
        return std::nullopt;
    }
    return WindowsCommercialRuntimeDevice{
        *installationId,
        std::move(material->publicKey),
        *thumbprint,
        *thumbprintText,
    };
#else
    return std::nullopt;
#endif
}

std::optional<std::vector<std::uint8_t>>
windows_platform_sign_commercial_runtime_message(
    std::span<const std::uint8_t> message
) {
#ifdef _WIN32
    if (message.empty() || message.size() > 4096) return std::nullopt;
    auto signedMessage = sign_device_message(message);
    if (!signedMessage) return std::nullopt;
    windows_commercial_wipe(signedMessage->publicKey);
    return std::move(signedMessage->signatureDER);
#else
    static_cast<void>(message);
    return std::nullopt;
#endif
}

std::optional<WindowsCommercialDeviceProof> windows_platform_sign_device_proof(
    const WindowsCommercialDeviceChallenge& challenge
) {
#ifdef _WIN32
    return sign_device_proof(challenge);
#else
    static_cast<void>(challenge);
    return std::nullopt;
#endif
}

void windows_platform_mark_device_proof_completed(WindowsListenerFence fence) noexcept {
#ifdef _WIN32
    std::scoped_lock lock(gDeviceProofMutex);
    gCompletedDeviceProof = fence.valid()
        ? std::optional<WindowsListenerFence>(fence) : std::nullopt;
#else
    static_cast<void>(fence);
#endif
}

bool windows_platform_device_proof_completed(WindowsListenerFence fence) noexcept {
#ifdef _WIN32
    std::scoped_lock lock(gDeviceProofMutex);
    return fence.valid() && gCompletedDeviceProof && *gCompletedDeviceProof == fence;
#else
    static_cast<void>(fence);
    return false;
#endif
}

}  // namespace superconnect
