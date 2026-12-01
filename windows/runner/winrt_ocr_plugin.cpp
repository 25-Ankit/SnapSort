#include "winrt_ocr_plugin.h"

#include <flutter/encodable_value.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/base.h>

#include <exception>
#include <string>
#include <thread>
#include <utility>
#include <variant>

namespace {

constexpr char kChannelName[] = "snapsort/winrt_ocr";
constexpr char kRecognizeTextMethod[] = "recognizeText";

// Convert a UTF-8 Dart string to a UTF-16 path for WinRT.
std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int length =
      ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(),
                            static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) return {};
  std::wstring wide(static_cast<size_t>(length), L'\0');
  const int converted =
      ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(),
                            static_cast<int>(utf8.size()), wide.data(), length);
  if (converted <= 0) return {};
  wide.resize(static_cast<size_t>(converted));
  return wide;
}

std::string ExtractPath(
    const flutter::MethodCall<flutter::EncodableValue>& call) {
  const auto* arguments = call.arguments();
  if (arguments == nullptr) return {};

  // Preferred shape: {"path": "C:\\...\\shot.png"}.
  if (const auto* map =
          std::get_if<flutter::EncodableMap>(arguments)) {
    const auto it = map->find(flutter::EncodableValue("path"));
    if (it != map->end()) {
      if (const auto* path = std::get_if<std::string>(&it->second)) {
        return *path;
      }
    }
  }

  // Also accept a bare path string for compatibility.
  if (const auto* path = std::get_if<std::string>(arguments)) {
    return *path;
  }

  return {};
}

// Blocking WinRT OCR. Runs on a worker thread so the Flutter platform thread
// stays responsive while Windows recognizes the image.
std::string RecognizeText(const std::wstring& path) {
  using winrt::Windows::Graphics::Imaging::BitmapAlphaMode;
  using winrt::Windows::Graphics::Imaging::BitmapDecoder;
  using winrt::Windows::Graphics::Imaging::BitmapPixelFormat;
  using winrt::Windows::Media::Ocr::OcrEngine;
  using winrt::Windows::Storage::FileAccessMode;
  using winrt::Windows::Storage::StorageFile;

  const auto file =
      StorageFile::GetFileFromPathAsync(winrt::hstring(path)).get();
  const auto stream = file.OpenAsync(FileAccessMode::Read).get();
  const auto decoder = BitmapDecoder::CreateAsync(stream).get();
  const auto bitmap =
      decoder
          .GetSoftwareBitmapAsync(BitmapPixelFormat::Bgra8,
                                  BitmapAlphaMode::Premultiplied)
          .get();

  auto engine = OcrEngine::TryCreateFromUserProfileLanguages();
  if (!engine) {
    const auto languages = OcrEngine::AvailableRecognizerLanguages();
    if (languages.Size() > 0) {
      engine = OcrEngine::TryCreateFromLanguage(languages.GetAt(0));
    }
  }
  if (!engine) {
    throw winrt::hresult_error(E_FAIL, L"No OCR language pack is installed.");
  }

  const auto ocr_result = engine.RecognizeAsync(bitmap).get();

  std::string text;
  for (const auto& line : ocr_result.Lines()) {
    if (!text.empty()) text.push_back('\n');
    text += winrt::to_string(line.Text());
  }
  return text;
}

}  // namespace

WinrtOcrPlugin::WinrtOcrPlugin(flutter::BinaryMessenger* messenger)
    : channel_(
          std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
              messenger, kChannelName,
              &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMethodCall(call, std::move(result));
      });
}

WinrtOcrPlugin::~WinrtOcrPlugin() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
}

void WinrtOcrPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() != kRecognizeTextMethod) {
    result->NotImplemented();
    return;
  }

  const std::string path = ExtractPath(call);
  if (path.empty()) {
    result->Error("invalid_arguments", "An image file path is required.");
    return;
  }

  const std::wstring wide_path = Utf8ToWide(path);
  if (wide_path.empty()) {
    result->Error("invalid_arguments", "The image path is not valid UTF-8.");
    return;
  }

  // Detach so OCR never blocks the platform thread. The method result owns the
  // messenger reply callback and can be completed from a worker thread.
  std::thread([wide_path, result = std::move(result)]() mutable {
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
      const std::string text = RecognizeText(wide_path);
      winrt::uninit_apartment();
      result->Success(flutter::EncodableValue(text));
    } catch (const winrt::hresult_error& error) {
      result->Error("winrt_ocr_error", winrt::to_string(error.message()));
    } catch (const std::exception& error) {
      result->Error("ocr_error", error.what());
    } catch (...) {
      result->Error("ocr_error", "Unknown OCR failure.");
    }
  }).detach();
}
