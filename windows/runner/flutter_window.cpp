#include "flutter_window.h"

#include <commdlg.h>
#include <shellapi.h>
#include <windows.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr int kFlutterMinWindowWidth = 1260;
constexpr int kFlutterMinWindowHeight = 820;

std::string WideToUtf8(const std::wstring& input) {
  if (input.empty()) {
    return std::string();
  }

  const int size_needed = WideCharToMultiByte(
      CP_UTF8, 0, input.c_str(), static_cast<int>(input.size()), nullptr, 0,
      nullptr, nullptr);
  std::string output(size_needed, 0);
  WideCharToMultiByte(CP_UTF8, 0, input.c_str(), static_cast<int>(input.size()),
                      output.data(), size_needed, nullptr, nullptr);
  return output;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }

  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  SetUpMethodChannel();
  DragAcceptFiles(GetHandle(), TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  DragAcceptFiles(GetHandle(), FALSE);
  channel_ = nullptr;

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetUpMethodChannel() {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "json_tool/native",
      &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "pickFile") {
          const std::wstring file_path = OpenFileDialog();
          if (file_path.empty()) {
            result->Success();
            return;
          }
          result->Success(flutter::EncodableValue(WideToUtf8(file_path)));
          return;
        }

        result->NotImplemented();
      });
}

std::wstring FlutterWindow::OpenFileDialog() {
  wchar_t file_path[MAX_PATH] = {0};
  OPENFILENAMEW ofn = {0};
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = GetHandle();
  ofn.lpstrFile = file_path;
  ofn.nMaxFile = MAX_PATH;
  ofn.lpstrFilter =
      L"JSON / 文本文件\0*.json;*.ffd;*.txt\0所有文件\0*.*\0";
  ofn.nFilterIndex = 1;
  ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST;
  ofn.lpstrDefExt = L"json";

  if (GetOpenFileNameW(&ofn) == TRUE) {
    return std::wstring(file_path);
  }

  return L"";
}

void FlutterWindow::HandleFileDrop(HDROP drop_handle) {
  if (!channel_) {
    DragFinish(drop_handle);
    return;
  }

  wchar_t file_path[MAX_PATH] = {0};
  if (DragQueryFileW(drop_handle, 0, file_path, MAX_PATH) > 0) {
    channel_->InvokeMethod(
        "fileDropped",
        std::make_unique<flutter::EncodableValue>(WideToUtf8(file_path)));
  }
  DragFinish(drop_handle);
}

LRESULT FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_GETMINMAXINFO) {
    auto* minmax = reinterpret_cast<MINMAXINFO*>(lparam);
    const UINT dpi = GetDpiForWindow(hwnd);
    const double scale_factor = dpi / 96.0;
    minmax->ptMinTrackSize.x = static_cast<LONG>(kFlutterMinWindowWidth * scale_factor);
    minmax->ptMinTrackSize.y = static_cast<LONG>(kFlutterMinWindowHeight * scale_factor);
    return 0;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_DROPFILES:
      HandleFileDrop(reinterpret_cast<HDROP>(wparam));
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

