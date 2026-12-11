#pragma once

#include "commercial/email_activation.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_gui_projection.hpp"

#ifdef _WIN32
#include <windows.h>
#include <optional>
#endif

namespace superconnect {

inline bool windows_restore_purchase_visible(bool receiverAllowed, bool runtimeSelected,
                                             bool sourceAuthorized, bool fullscreen) noexcept {
    return !receiverAllowed || (runtimeSelected && !sourceAuthorized && !fullscreen);
}

inline constexpr wchar_t kWindowsAccountDeletionLabel[] = L"删除账号与授权数据";
inline constexpr wchar_t kWindowsAccountManagementLabel[] = L"管理账号";
inline constexpr wchar_t kWindowsAccountDeletionConfirmation[] =
    L"此操作将删除 Superconnect 账号与设备绑定，并仅在服务器确认后清除此设备上的邮箱会话、待处理结账引用和签名授权。\n\n"
    L"此操作不会申请 Store 或 Paddle 退款，也不会删除支付提供商或法律要求保留的记录。\n\n"
    L"确认删除账号与授权数据？";

struct WindowsActivationRenderModel final {
    WindowsGuiProjection projection;
    const wchar_t* title = L"Superconnect";
    const wchar_t* headline = L"Activate Superconnect";
    const wchar_t* detail = L"Activation is required before the receiver can listen.";
    const wchar_t* action = L"Continue";
};

[[nodiscard]] WindowsActivationRenderModel windows_activation_render_model(
    const EmailActivationSnapshot& activation,
    const WindowsCommercialAccessSnapshot& commercial
) noexcept;

#ifdef _WIN32
class WindowsCommercialComposition;

class WindowsActivationView final {
public:
    static constexpr int requestEmailCodeControl = 4101;
    static constexpr int verifyEmailCodeControl = 4102;
    static constexpr int checkoutControl = 4103;
    static constexpr int restorePurchaseControl = 4104;
    static constexpr int deleteAccountControl = 4105;

    void create_controls(HWND window);
    void destroy_controls() noexcept;
    void hide_controls() const noexcept;
    void layout_controls(HWND window) const;
    void update_controls(
        HWND window,
        const EmailActivationSnapshot& activation,
        const WindowsCommercialAccessSnapshot& commercial,
        bool runtimeSelected,
        bool runtimeAvailable,
        bool managementRuntimeAvailable,
        bool sourceAuthorized,
        bool fullscreen
    ) const;
    [[nodiscard]] std::optional<std::string> email_value() const;
    [[nodiscard]] std::optional<CodeBuffer> code_value();
    [[nodiscard]] bool handle_commercial_command(
        HWND window,
        int control,
        WindowsCommercialComposition& commercial
    );

    void paint(
        HWND window,
        HDC dc,
        const RECT& bounds,
        const EmailActivationSnapshot& activation,
        const WindowsCommercialAccessSnapshot& commercial
    ) const;

private:
    HWND emailEdit_ = nullptr;
    HWND codeEdit_ = nullptr;
    HWND requestButton_ = nullptr;
    HWND verifyButton_ = nullptr;
    HWND checkoutButton_ = nullptr;
    HWND restoreButton_ = nullptr;
    HWND deleteAccountButton_ = nullptr;
};

#endif

}  // namespace superconnect
