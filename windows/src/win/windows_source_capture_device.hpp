#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <wrl/client.h>

namespace superconnect {

// Capture and downstream texture consumers can run on different threads.
// Use a hardware context and enable D3D multithread protection when supported.
[[nodiscard]] bool create_windows_source_capture_device(
    Microsoft::WRL::ComPtr<ID3D11Device>& device,
    Microsoft::WRL::ComPtr<ID3D11DeviceContext>& context
) noexcept;

}  // namespace superconnect

#endif
