#pragma once
#include "../../../ui/generated/windows/receiver_display_mode_contract.generated.hpp"
#include <string_view>

namespace superconnect {
// Platform-owned Chinese resources keyed by the shared semantic contract, not generated display text.
inline const wchar_t* windows_product_copy(std::string_view key) noexcept {
    using namespace receiver_display;
    if(key==copyKeyDevices) return L"设备";
    if(key==copyKeySettings) return L"账户与设置";
    if(key==copyKeySendThisDevice) return L"投出本机";
    if(key==copyKeyReceiveScreen) return L"接收画面";
    if(key==copyKeyConnect) return L"开始投屏";
    if(key==copyKeyStop) return L"停止投屏";
    if(key==copyKeyDisconnect) return L"停止并关闭";
    if(key==copyKeyFullscreen) return L"全屏 (F11)";
    if(key==copyKeyViewOnly) return L"仅查看";
    if(key==copyKeyActive) return L"正在控制此设备";
    if(key==copyKeyAvailable) return L"仅查看 · 可开启控制";
    if(key==copyKeyPeerNotReady) return L"仅查看 · 对端暂未开启控制";
    if(key==copyKeyInvalidAddress) return L"请输入有效的接收设备地址，例如 192.168.1.20。";
    return L"";
}
} // namespace superconnect
