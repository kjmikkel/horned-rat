#include "platform/png_writer.h"

#include "test_paths.h"

#include <catch2/catch_test_macros.hpp>

#include <windows.h>
#include <wincodec.h>

#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

namespace {

using hr::platform::write_png;

struct Decoded {
    hr::core::Size size;
    std::vector<std::uint32_t> pixels; // 0xAARRGGBB
};

template <typename T>
struct ComPtr {
    T* p = nullptr;
    ComPtr() = default;
    ComPtr(const ComPtr&) = delete;
    ComPtr& operator=(const ComPtr&) = delete;
    ~ComPtr() {
        if (p) p->Release();
    }
    T** put() { return &p; }
    T* operator->() const { return p; }
};

// Test-only: decode a PNG to 32bppBGRA with WIC.
Decoded read_png_bgra(const std::filesystem::path& path) {
    Decoded out;
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
        ComPtr<IWICImagingFactory> factory;
        REQUIRE(SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                           IID_PPV_ARGS(factory.put()))));
        ComPtr<IWICBitmapDecoder> decoder;
        REQUIRE(SUCCEEDED(factory->CreateDecoderFromFilename(path.c_str(), nullptr, GENERIC_READ,
                                                             WICDecodeMetadataCacheOnDemand,
                                                             decoder.put())));
        ComPtr<IWICBitmapFrameDecode> frame;
        REQUIRE(SUCCEEDED(decoder->GetFrame(0, frame.put())));
        ComPtr<IWICFormatConverter> converter;
        REQUIRE(SUCCEEDED(factory->CreateFormatConverter(converter.put())));
        REQUIRE(SUCCEEDED(converter->Initialize(frame.p, GUID_WICPixelFormat32bppBGRA,
                                                WICBitmapDitherTypeNone, nullptr, 0.0,
                                                WICBitmapPaletteTypeCustom)));
        UINT w = 0, h = 0;
        REQUIRE(SUCCEEDED(converter->GetSize(&w, &h)));
        out.size = {static_cast<int>(w), static_cast<int>(h)};
        out.pixels.resize(static_cast<std::size_t>(w) * h);
        REQUIRE(SUCCEEDED(converter->CopyPixels(nullptr, w * 4,
                                                static_cast<UINT>(out.pixels.size() * 4),
                                                reinterpret_cast<BYTE*>(out.pixels.data()))));
    }
    if (SUCCEEDED(init)) CoUninitialize();
    return out;
}

} // namespace

TEST_CASE("a written png reads back with the same pixels", "[png]") {
    const std::uint32_t px[6] = {0x00FF0000, 0x0000FF00, 0x000000FF,
                                 0x00FFFFFF, 0x00000000, 0x00123456};
    const auto path = hr::test::temp_file("rgb.png");
    std::string error;
    REQUIRE(write_png(path, px, {3, 2}, error));
    const auto back = read_png_bgra(path);
    CHECK(back.size == hr::core::Size{3, 2});
    REQUIRE(back.pixels.size() == 6);
    for (int i = 0; i < 6; ++i) CHECK((back.pixels[i] & 0x00FFFFFF) == px[i]);
}

TEST_CASE("pixels with alpha 0 are written opaque", "[png]") {
    const std::uint32_t px[4] = {0x00112233, 0x00445566, 0x00778899, 0x00AABBCC};
    const auto path = hr::test::temp_file("opaque.png");
    std::string error;
    REQUIRE(write_png(path, px, {2, 2}, error));
    const auto back = read_png_bgra(path);
    REQUIRE(back.pixels.size() == 4);
    for (int i = 0; i < 4; ++i) {
        CHECK((back.pixels[i] >> 24) == 0xFF);
        CHECK((back.pixels[i] & 0x00FFFFFF) == px[i]);
    }
}

TEST_CASE("writing into a missing folder fails with a message", "[png]") {
    const auto dir = std::filesystem::temp_directory_path() / "horned_rat_no_such_dir";
    std::filesystem::remove_all(dir);
    std::string error;
    const std::uint32_t px = 0;
    CHECK_FALSE(write_png(dir / "x.png", &px, {1, 1}, error));
    CHECK_FALSE(error.empty());
}
