#include "platform/png_writer.h"

#include <wincodec.h>
#include <windows.h>

#include <cstdio>
#include <vector>

namespace hr::platform {
namespace {

// Balances CoInitializeEx; RPC_E_CHANGED_MODE means COM is already up in another mode: carry on.
class ComScope {
  public:
    ComScope() : hr_(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
    ~ComScope() {
        if (SUCCEEDED(hr_))
            CoUninitialize();
    }
    ComScope(const ComScope&) = delete;
    ComScope& operator=(const ComScope&) = delete;
    HRESULT result() const { return hr_; }

  private:
    HRESULT hr_;
};

template <typename T> class ComPtr {
  public:
    ComPtr() = default;
    ComPtr(const ComPtr&) = delete;
    ComPtr& operator=(const ComPtr&) = delete;
    ~ComPtr() {
        if (ptr_)
            ptr_->Release();
    }
    T** put() { return &ptr_; }
    T* get() const { return ptr_; }
    T* operator->() const { return ptr_; }

  private:
    T* ptr_ = nullptr;
};

bool fail(std::string& error, const char* step, HRESULT result) {
    char text[32];
    std::snprintf(text, sizeof text, "0x%08lX", static_cast<unsigned long>(result));
    error = std::string(step) + " failed: " + text;
    return false;
}

} // namespace

bool write_png(const std::filesystem::path& path, const std::uint32_t* bgra, core::Size size,
               std::string& error) {
    error.clear();
    if (bgra == nullptr || size.width <= 0 || size.height <= 0) {
        error = "invalid image size or pixels";
        return false;
    }

    const ComScope com;
    if (FAILED(com.result()) && com.result() != RPC_E_CHANGED_MODE)
        return fail(error, "CoInitializeEx", com.result());

    ComPtr<IWICImagingFactory> factory;
    HRESULT result = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(factory.put()));
    if (FAILED(result))
        return fail(error, "create WIC factory", result);

    ComPtr<IWICStream> stream;
    result = factory->CreateStream(stream.put());
    if (FAILED(result))
        return fail(error, "create WIC stream", result);
    result = stream->InitializeFromFilename(path.c_str(), GENERIC_WRITE);
    if (FAILED(result))
        return fail(error, "open output file", result);

    ComPtr<IWICBitmapEncoder> encoder;
    result = factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.put());
    if (FAILED(result))
        return fail(error, "create PNG encoder", result);
    result = encoder->Initialize(stream.get(), WICBitmapEncoderNoCache);
    if (FAILED(result))
        return fail(error, "initialize PNG encoder", result);

    ComPtr<IWICBitmapFrameEncode> frame;
    result = encoder->CreateNewFrame(frame.put(), nullptr);
    if (FAILED(result))
        return fail(error, "create PNG frame", result);
    result = frame->Initialize(nullptr);
    if (FAILED(result))
        return fail(error, "initialize PNG frame", result);

    const auto width = static_cast<UINT>(size.width);
    const auto height = static_cast<UINT>(size.height);
    result = frame->SetSize(width, height);
    if (FAILED(result))
        return fail(error, "set PNG size", result);
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    result = frame->SetPixelFormat(&format);
    if (FAILED(result))
        return fail(error, "set PNG pixel format", result);
    if (format != GUID_WICPixelFormat24bppBGR)
        return fail(error, "PNG 24bpp format", E_FAIL);

    // 0x??RRGGBB little-endian is already B,G,R,?: drop the fourth byte of each pixel.
    const std::size_t stride = static_cast<std::size_t>(width) * 3;
    std::vector<BYTE> rgb(stride * height);
    for (std::size_t i = 0; i < static_cast<std::size_t>(width) * height; ++i) {
        const std::uint32_t pixel = bgra[i];
        rgb[i * 3 + 0] = static_cast<BYTE>(pixel & 0xFF);
        rgb[i * 3 + 1] = static_cast<BYTE>((pixel >> 8) & 0xFF);
        rgb[i * 3 + 2] = static_cast<BYTE>((pixel >> 16) & 0xFF);
    }
    result = frame->WritePixels(height, static_cast<UINT>(stride), static_cast<UINT>(rgb.size()),
                                rgb.data());
    if (FAILED(result))
        return fail(error, "write PNG pixels", result);

    result = frame->Commit();
    if (FAILED(result))
        return fail(error, "commit PNG frame", result);
    result = encoder->Commit();
    if (FAILED(result))
        return fail(error, "commit PNG encoder", result);
    return true;
}

} // namespace hr::platform
