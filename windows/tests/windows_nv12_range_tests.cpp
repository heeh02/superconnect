// A paired, synthetic observation only. No input, network, display capture or application data.
#include <windows.h>
#include <dwmapi.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include "win/d3d11_video_renderer.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <string_view>
#include <vector>

using Microsoft::WRL::ComPtr;
using superconnect::D3D11VideoRenderer;
using superconnect::Nv12NominalRange;
namespace {
constexpr int width = 512, height = 192;
int clientWidth = width, clientHeight = height;
constexpr std::array<int,4> yLevels{16, 64, 128, 235};
void require(bool ok, const char* what) { if (!ok) throw std::runtime_error(what); }
LRESULT CALLBACK proc(HWND w, UINT m, WPARAM a, LPARAM b) {
    if (m==WM_PAINT) { PAINTSTRUCT p{}; BeginPaint(w,&p); EndPaint(w,&p); return 0; }
    if (m==WM_ERASEBKGND) return 1;
    return DefWindowProcW(w,m,a,b);
}
bool owned(HWND w) {
    DWORD pid=0;
    const auto tid=GetWindowThreadProcessId(w,&pid);
    RECT r{};
    return pid==GetCurrentProcessId() && tid==GetCurrentThreadId() && IsWindowVisible(w)
        && !IsIconic(w) && GetClientRect(w,&r) && r.right==clientWidth && r.bottom==clientHeight;
}
void pump(HWND w) {
    MSG m{};
    while (PeekMessageW(&m,nullptr,0,0,PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
    require(owned(w),"owned-window-required");
}
struct Surface {
    HWND w{};
    Surface() {
        require(SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)!=FALSE,"dpi");
        WNDCLASSW wc{};
        wc.hInstance=GetModuleHandleW(nullptr); wc.lpfnWndProc=proc;
        wc.lpszClassName=L"SuperconnectGreyProbe"; wc.hCursor=LoadCursorW(nullptr,IDC_ARROW);
        require(RegisterClassW(&wc)!=0,"class");
        RECT box{0,0,width,height};
        constexpr DWORD style=WS_OVERLAPPED|WS_CAPTION|WS_SYSMENU;
        require(AdjustWindowRectExForDpi(&box,style,FALSE,0,GetDpiForSystem())!=FALSE,"dimensions");
        w=CreateWindowExW(0,wc.lpszClassName,L"Superconnect - synthetic NV12 grayscale",
            style,CW_USEDEFAULT,CW_USEDEFAULT,box.right-box.left,box.bottom-box.top,
            nullptr,nullptr,wc.hInstance,nullptr);
        require(w!=nullptr,"window");
        ShowWindow(w,SW_SHOWNOACTIVATE); UpdateWindow(w); pump(w);
    }
    ~Surface() { if (IsWindow(w)) DestroyWindow(w); }
};
struct Snapshot {
    HDC dc=CreateCompatibleDC(nullptr);
    HBITMAP image{};
    HGDIOBJ previous{};
    unsigned char* bytes{};
    Snapshot() {
        BITMAPINFO bi{};
        bi.bmiHeader.biSize=sizeof(BITMAPINFOHEADER); bi.bmiHeader.biWidth=clientWidth;
        bi.bmiHeader.biHeight=-clientHeight; bi.bmiHeader.biPlanes=1; bi.bmiHeader.biBitCount=32;
        bi.bmiHeader.biCompression=BI_RGB;
        void* data{};
        image=CreateDIBSection(dc,&bi,DIB_RGB_COLORS,&data,nullptr,0);
        require(dc&&image&&data,"bitmap");
        previous=SelectObject(dc,image);
        require(previous&&previous!=HGDI_ERROR,"select");
        bytes=static_cast<unsigned char*>(data);
    }
    void capture(HWND w) const {
        std::fill_n(bytes,clientWidth*clientHeight*4,static_cast<unsigned char>(0xCE));
        require(owned(w),"pre-capture-ownership");
        require(PrintWindow(w,dc,PW_CLIENTONLY|PW_RENDERFULLCONTENT)!=FALSE,"print-client");
        GdiFlush();
        require(owned(w),"post-capture-ownership");
    }
    ~Snapshot() { SelectObject(dc,previous); DeleteObject(image); DeleteDC(dc); }
};
void describe(ID3D11Device* device) {
    ComPtr<IDXGIDevice> dxgi; ComPtr<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC desc{};
    require(SUCCEEDED(device->QueryInterface(IID_PPV_ARGS(&dxgi)))
        && SUCCEEDED(dxgi->GetAdapter(&adapter)) && SUCCEEDED(adapter->GetDesc(&desc)),"adapter");
    char name[300]{};
    require(WideCharToMultiByte(CP_UTF8,0,desc.Description,-1,name,sizeof(name),nullptr,nullptr)>0,"adapter-name");
    std::printf("DEVICE name=%s ven=%04X dev=%04X luidHigh=%08X luidLow=%08X feature=%04X\n",
        name,desc.VendorId,desc.DeviceId,unsigned(desc.AdapterLuid.HighPart),unsigned(desc.AdapterLuid.LowPart),
        unsigned(device->GetFeatureLevel()));
}
using Centers=std::array<int,4>;
Centers measure(const Snapshot& shot, bool reversed) {
    Centers centers{};
    const int stripe=clientWidth/4;
    for(int i=0;i<4;++i) {
        int const x0=(reversed?3-i:i)*stripe+stripe/2;
        int lo=255,hi=0;
        std::array<int,3> sum{};
        for(int y=clientHeight/2-8;y<clientHeight/2+8;++y)
            for(int x=x0-8;x<x0+8;++x)
                for(int c=0;c<3;++c) {
                    int const value=shot.bytes[4*(y*clientWidth+x)+(2-c)];
                    lo=std::min(lo,value); hi=std::max(hi,value); sum[c]+=value;
                }
        for(auto& s:sum) s=(s+128)/256;
        const int y=yLevels[i], expected=((y-16)*255+109)/219;
        centers[i]=(sum[0]+sum[1]+sum[2]+1)/3;
        std::printf("PATCH path=%s Y=%d U=128 V=128 xCenter=%d yCenter=%d pixels=256 R=%d G=%d B=%d min=%d max=%d referenceExpanded=%d\n",
            reversed?"texture":"upload",y,x0,clientHeight/2,sum[0],sum[1],sum[2],lo,hi,expected);
        require(hi-lo<=4,"nonuniform-or-non-neutral");
    }
    return centers;
}
Centers sample(D3D11VideoRenderer& renderer, HWND w, bool reversed, Nv12NominalRange range) {
    constexpr int stripe = width/4;
    std::vector<std::uint8_t> yuv(width*height*3/2,128);
    for(int y=0;y<height;++y) for(int x=0;x<width;++x)
        yuv[width*y+x]=static_cast<std::uint8_t>(yLevels[reversed ? 3-x/stripe : x/stripe]);
    ComPtr<ID3D11Texture2D> texture;
    if (reversed) {
        D3D11_TEXTURE2D_DESC td{};
        td.Width=width; td.Height=height; td.MipLevels=td.ArraySize=td.SampleDesc.Count=1;
        td.Usage=D3D11_USAGE_DEFAULT; td.Format=DXGI_FORMAT_NV12;
        require(SUCCEEDED(renderer.device()->CreateTexture2D(&td,nullptr,&texture)),"texture");
        ComPtr<ID3D11DeviceContext> context;
        renderer.device()->GetImmediateContext(&context);
        context->UpdateSubresource(texture.Get(),0,nullptr,yuv.data(),width,0);
    }
    int accepted=0;
    for(int i=0;i<8 && accepted<3;++i) {
        pump(w);
        const auto p=reversed ? renderer.present_texture(texture.Get(),0,range)
                              : renderer.present_nv12(yuv,range);
        require(p.renderSubmitted && p.surfaceAccepted,"render");
        if (p.presentedClientWidth==clientWidth && p.presentedClientHeight==clientHeight) ++accepted;
        require(SUCCEEDED(DwmFlush()),"dwm"); Sleep(35);
    }
    require(accepted==3,"insufficient-accepted-presents");
    pump(w); Snapshot shot; shot.capture(w);
    std::printf("OBSERVE path=%s input=%dx%d outputClient=%dx%d accepted=%d order=%s\n",
        reversed?"texture":"upload",width,height,clientWidth,clientHeight,accepted,reversed?"descending":"ascending");
    return measure(shot,reversed);
}
void check_media_types() {
    require(SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE)), "MFStartup");
    struct Scope { ~Scope() { MFShutdown(); } } scope;
    ComPtr<IMFMediaType> type;
    require(SUCCEEDED(MFCreateMediaType(&type)), "media-type");
    using enum Nv12NominalRange;
    require(superconnect::nv12_media_range(*type.Get()) == studio, "missing-tag");
    const auto check = [&](UINT32 mf, Nv12NominalRange expected) {
        require(SUCCEEDED(type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, mf)), "set-range");
        require(superconnect::nv12_media_range(*type.Get()) == expected, "range-mapping");
    };
    check(MFNominalRange_0_255, full);
    ComPtr<IMFMediaType> current;
    require(SUCCEEDED(MFCreateMediaType(&current)),"current-type");
    require(superconnect::nv12_media_range(*type.Get(),current.Get())==full,"accepted-full");
    require(SUCCEEDED(current->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235))
        && superconnect::nv12_media_range(*type.Get(),current.Get())==studio,"current-studio");
    check(MFNominalRange_16_235, studio);
    require(SUCCEEDED(current->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_0_255))
        && superconnect::nv12_media_range(*type.Get(),current.Get())==full,"current-full");
    check(MFNominalRange_Unknown, studio);
    check(MFNominalRange_48_208, driverDefault);
    check(MFNominalRange_64_127, driverDefault);
    check(12345, driverDefault);
    std::puts("PASS mapping missing=studio unknown=studio explicitStudio=studio explicitFull=full unsupported=driverDefault");
}

void exercise(D3D11VideoRenderer& renderer, HWND w, Nv12NominalRange range, const char* stage) {
    std::printf("CASE stage=%s range=%s\n",stage,range==Nv12NominalRange::studio?"studio":"full");
    const auto upload=sample(renderer,w,false,range);
    const auto texture=sample(renderer,w,true,range);
    int error=0;
    for(int i=0;i<4;++i) {
        const int y=yLevels[i];
        const int reference=range==Nv12NominalRange::studio ? ((y-16)*255+109)/219 : y;
        for(int v:{upload[i],texture[i]}) error=std::max(error,std::abs(v-reference));
    }
    std::printf("CHECK maxError=%d tolerance=3\n",error);
    require(error<=3,"range-conversion");
}
}

int main(int argc, char** argv) {
    try {
        check_media_types();
        if(argc==1) return 0;
        require(argc==2 && std::string_view(argv[1])=="--owned-window","invalid-options");
        Surface app;
        D3D11VideoRenderer renderer;
        require(renderer.initialize(app.w) && renderer.configure(width,height),"renderer");
        describe(renderer.device());
        exercise(renderer,app.w,Nv12NominalRange::studio,"initial");
        exercise(renderer,app.w,Nv12NominalRange::full,"switch");
        exercise(renderer,app.w,Nv12NominalRange::studio,"switch-back");
        RECT before{};
        require(GetWindowRect(app.w,&before)!=FALSE,"previous-bounds");
        clientWidth=768;
        clientHeight=288;
        require(SetWindowPos(app.w,nullptr,0,0,before.right-before.left+clientWidth-width,
            before.bottom-before.top+clientHeight-height, SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE)!=FALSE,
            "resize");
        pump(app.w);
        renderer.resize();
        exercise(renderer,app.w,Nv12NominalRange::studio,"rebuild");
        renderer.reset();
        std::puts("PASS ownedWindow=1 paths=2 cases=4 optical=false");
        return 0;
    } catch(const std::exception& e) {
        std::printf("FAIL reason=%s\n",e.what());
        return 2;
    }
}
