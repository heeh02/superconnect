#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <mfidl.h>
#include <wrl/client.h>

namespace superconnect {

// Worker-owned video processor. Its output texture belongs to the MF sample;
// never reuse a surface while a driver could still be consuming its pixels.
class D3D11SourceNv12 {
public:
    HRESULT configure(ID3D11Texture2D* source, UINT width, UINT height,
                      UINT rateNumerator, UINT rateDenominator);
    HRESULT convert(ID3D11Texture2D* source, IMFSample* sample);
    ID3D11Device* device() const noexcept { return device_.Get(); }
    LUID adapter() const noexcept { return adapter_; }

private:
    Microsoft::WRL::ComPtr<ID3D11Device> device_;
    Microsoft::WRL::ComPtr<ID3D11VideoDevice> video_;
    Microsoft::WRL::ComPtr<ID3D11VideoContext> context_;
    Microsoft::WRL::ComPtr<ID3D11VideoProcessorEnumerator> enumerator_;
    Microsoft::WRL::ComPtr<ID3D11VideoProcessor> processor_;
    D3D11_TEXTURE2D_DESC output_{};
    LUID adapter_{};
    UINT frame_ = 0;
};

}  // namespace superconnect
#endif
