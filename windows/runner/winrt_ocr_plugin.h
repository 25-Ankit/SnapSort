#ifndef RUNNER_WINRT_OCR_PLUGIN_H_
#define RUNNER_WINRT_OCR_PLUGIN_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>

#include <memory>

// Bridges Windows.Media.Ocr.OcrEngine to Dart on MethodChannel
// 'snapsort/winrt_ocr'. Uses the OCR engine bundled with Windows, so no extra
// DLLs are shipped.
class WinrtOcrPlugin {
 public:
  explicit WinrtOcrPlugin(flutter::BinaryMessenger* messenger);
  ~WinrtOcrPlugin();

  WinrtOcrPlugin(const WinrtOcrPlugin&) = delete;
  WinrtOcrPlugin& operator=(const WinrtOcrPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_WINRT_OCR_PLUGIN_H_
