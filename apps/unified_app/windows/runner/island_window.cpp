#include "island_window.h"

#include <flutter/dart_project.h>
#include <flutter/standard_method_codec.h>
#include <commctrl.h>
#include <shellscalingapi.h>

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>
#include <variant>

#pragma comment(lib, "shcore.lib")
#pragma comment(lib, "comctl32.lib")

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

constexpr wchar_t kWindowClassName[] = L"SUBCONSCIOUS_ISLAND_WINDOW";
constexpr char kHostChannel[] = "company.ancilla.subconscious/island";
constexpr char kViewChannel[] = "company.ancilla.subconscious/island_view";
constexpr char kViewArgument[] = "--subconscious-island-view";

// Must match IslandMetrics in lib/features/meeting_island/island_view.dart.
// The window opens at the compact size (IslandMetrics.compactHeight, one row);
// the view asks for more height ("resize") while it shows the detected state
// with its folder picker (IslandMetrics.detectedHeight, 76).
constexpr double kExpandedWidth = 380;
constexpr double kExpandedHeight = 40;
constexpr double kCollapsedSize = 48;
// The app's one corner radius. Must match AppRadii.value in the shared UI kit.
constexpr double kCornerRadius = 3;
// Window opacity (0 to 255) while nobody is pointing at the island: half.
constexpr BYTE kIdleAlpha = 128;
// Gap below the top of the work area for the default position.
constexpr double kDefaultTopMargin = 12;

// The first Windows 10 build (version 2004) that accepts
// WDA_EXCLUDEFROMCAPTURE; older builds fail the call.
constexpr DWORD kExcludeFromCaptureBuild = 19041;

using flutter::EncodableMap;
using flutter::EncodableValue;

const EncodableValue* Find(const EncodableMap& map, const char* key) {
  const auto it = map.find(EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

const EncodableMap* FindMap(const EncodableMap& map, const char* key) {
  const EncodableValue* value = Find(map, key);
  return value ? std::get_if<EncodableMap>(value) : nullptr;
}

bool ReadDouble(const EncodableMap& map, const char* key, double* out) {
  const EncodableValue* value = Find(map, key);
  if (!value) return false;
  if (const auto* d = std::get_if<double>(value)) {
    *out = *d;
    return std::isfinite(*d);
  }
  if (const auto* i = std::get_if<int32_t>(value)) {
    *out = *i;
    return true;
  }
  if (const auto* l = std::get_if<int64_t>(value)) {
    *out = static_cast<double>(*l);
    return true;
  }
  return false;
}

bool ReadBool(const EncodableMap& map, const char* key, bool fallback) {
  const EncodableValue* value = Find(map, key);
  if (!value) return fallback;
  const auto* b = std::get_if<bool>(value);
  return b ? *b : fallback;
}

DWORD WindowsBuildNumber() {
  using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
  const HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  if (!ntdll) return 0;
  const auto rtl_get_version = reinterpret_cast<RtlGetVersionFn>(
      ::GetProcAddress(ntdll, "RtlGetVersion"));
  if (!rtl_get_version) return 0;
  OSVERSIONINFOW info = {};
  info.dwOSVersionInfoSize = sizeof(info);
  if (rtl_get_version(&info) != 0) return 0;
  return info.dwBuildNumber;
}

bool CaptureExclusionExpected() {
  return WindowsBuildNumber() >= kExcludeFromCaptureBuild;
}

// The scale (1.0 at 96 dpi) of the monitor nearest to |point|.
double ScaleAt(POINT point) {
  const HMONITOR monitor = ::MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST);
  UINT dpi_x = 96;
  UINT dpi_y = 96;
  if (FAILED(::GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y)) ||
      dpi_x == 0) {
    return 1.0;
  }
  return dpi_x / 96.0;
}

RECT WorkAreaNearest(const RECT& rect) {
  MONITORINFO info = {};
  info.cbSize = sizeof(info);
  const HMONITOR monitor = ::MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST);
  if (::GetMonitorInfoW(monitor, &info)) return info.rcWork;
  return RECT{0, 0, ::GetSystemMetrics(SM_CXSCREEN),
              ::GetSystemMetrics(SM_CYSCREEN)};
}

// Moves |rect| (keeping its size) inside the work area of the monitor it is
// nearest to: an island saved on a monitor that is gone, or dragged off an edge,
// comes back into view.
RECT Clamped(const RECT& rect) {
  const RECT area = WorkAreaNearest(rect);
  const LONG width = rect.right - rect.left;
  const LONG height = rect.bottom - rect.top;
  LONG left = std::min(rect.left, area.right - width);
  LONG top = std::min(rect.top, area.bottom - height);
  left = std::max(left, area.left);
  top = std::max(top, area.top);
  return RECT{left, top, left + width, top + height};
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        wide.data(), length);
  return wide;
}

}  // namespace

IslandHost::IslandHost(flutter::BinaryMessenger* messenger)
    : main_messenger_(messenger) {
  host_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, kHostChannel, &flutter::StandardMethodCodec::GetInstance());
  host_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleHostCall(call, std::move(result));
  });
}

IslandHost::~IslandHost() {
  host_channel_->SetMethodCallHandler(nullptr);
  Close();
}

void IslandHost::HandleHostCall(
    const flutter::MethodCall<Value>& call,
    std::unique_ptr<flutter::MethodResult<Value>> result) {
  const std::string& method = call.method_name();
  if (method == "capabilities") {
    EncodableMap capabilities;
    capabilities[EncodableValue("available")] = EncodableValue(true);
    capabilities[EncodableValue("hiddenFromCapture")] = EncodableValue(
        window_ ? hidden_from_capture_ : CaptureExclusionExpected());
    result->Success(EncodableValue(capabilities));
    return;
  }
  if (method == "hide") {
    Close();
    result->Success();
    return;
  }
  const auto* arguments = std::get_if<EncodableMap>(call.arguments());
  if (method == "show") {
    if (!arguments) {
      result->Error("invalid_arguments", "Expected an argument map.");
      return;
    }
    std::string error;
    if (!Open(*arguments, &error)) {
      result->Error("island_failed", error);
      return;
    }
    result->Success();
    return;
  }
  if (method == "update") {
    if (!arguments) {
      result->Error("invalid_arguments", "Expected an argument map.");
      return;
    }
    if (window_) {
      if (const EncodableValue* state = Find(*arguments, "state")) {
        payload_[EncodableValue("state")] = *state;
      }
      if (const EncodableValue* look = Find(*arguments, "look")) {
        payload_[EncodableValue("look")] = *look;
      }
      // Keep the island above windows that became topmost after it opened.
      ::SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
      PushState();
    }
    result->Success();
    return;
  }
  result->NotImplemented();
}

bool IslandHost::Open(const Map& arguments, std::string* error) {
  if (window_) {
    // Already open: that is an update.
    if (const EncodableValue* state = Find(arguments, "state")) {
      payload_[EncodableValue("state")] = *state;
    }
    if (const EncodableValue* look = Find(arguments, "look")) {
      payload_[EncodableValue("look")] = *look;
    }
    PushState();
    return true;
  }

  const EncodableMap* placement = FindMap(arguments, "placement");
  collapsed_ = placement && ReadBool(*placement, "collapsed", false);
  payload_.clear();
  if (const EncodableValue* state = Find(arguments, "state")) {
    payload_[EncodableValue("state")] = *state;
  }
  if (const EncodableValue* look = Find(arguments, "look")) {
    payload_[EncodableValue("look")] = *look;
  }
  payload_[EncodableValue("collapsed")] = EncodableValue(collapsed_);

  static const bool class_registered = [] {
    WNDCLASSW window_class = {};
    window_class.lpfnWndProc = IslandHost::WindowProc;
    window_class.hInstance = ::GetModuleHandleW(nullptr);
    window_class.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    return ::RegisterClassW(&window_class) != 0;
  }();
  if (!class_registered) {
    *error = "Could not register the island window class.";
    return false;
  }

  // Where it goes, in physical pixels. A saved position is used on whatever
  // monitor it is on, pulled into that monitor's work area; the default is
  // the top centre of the primary monitor.
  double saved_x = 0;
  double saved_y = 0;
  const bool has_position = placement &&
                            ReadDouble(*placement, "x", &saved_x) &&
                            ReadDouble(*placement, "y", &saved_y);
  POINT anchor = {0, 0};
  if (has_position) {
    anchor = {static_cast<LONG>(std::lround(saved_x)),
              static_cast<LONG>(std::lround(saved_y))};
  }
  const double scale = ScaleAt(anchor);
  const double logical_width = collapsed_ ? kCollapsedSize : kExpandedWidth;
  const double logical_height = collapsed_ ? kCollapsedSize : kExpandedHeight;
  const LONG width = static_cast<LONG>(std::lround(logical_width * scale));
  const LONG height = static_cast<LONG>(std::lround(logical_height * scale));
  RECT rect;
  if (has_position) {
    rect = {anchor.x, anchor.y, anchor.x + width, anchor.y + height};
  } else {
    const HMONITOR primary =
        ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info = {};
    info.cbSize = sizeof(info);
    ::GetMonitorInfoW(primary, &info);
    const LONG left =
        info.rcWork.left + ((info.rcWork.right - info.rcWork.left) - width) / 2;
    const LONG top = info.rcWork.top +
                     static_cast<LONG>(std::lround(kDefaultTopMargin * scale));
    rect = {left, top, left + width, top + height};
  }
  rect = Clamped(rect);

  window_ = ::CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED,
      kWindowClassName, L"Subconscious island", WS_POPUP, rect.left, rect.top,
      width, height, nullptr, nullptr, ::GetModuleHandleW(nullptr), this);
  if (!window_) {
    *error = "Could not create the island window.";
    return false;
  }
  SetActive(false);  // half transparent until the pointer is on it

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments({kViewArgument});
  RECT client;
  ::GetClientRect(window_, &client);
  view_controller_ = std::make_unique<flutter::FlutterViewController>(
      client.right - client.left, client.bottom - client.top, project);
  if (!view_controller_->engine() || !view_controller_->view()) {
    *error = "Could not start the island's Flutter engine.";
    Close();
    return false;
  }

  view_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      view_controller_->engine()->messenger(), kViewChannel,
      &flutter::StandardMethodCodec::GetInstance());
  view_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleViewCall(call, std::move(result));
  });

  const HWND child = view_controller_->view()->GetNativeWindow();
  ::SetParent(child, window_);
  ::MoveWindow(child, 0, 0, client.right - client.left,
               client.bottom - client.top, TRUE);
  ApplyShape();
  ApplyCaptureExclusion();

  // Show the window once the first frame is drawn, never a black rectangle.
  const uint64_t generation = ++generation_;
  view_controller_->engine()->SetNextFrameCallback([this, generation]() {
    if (generation == generation_ && window_) {
      ::ShowWindow(window_, SW_SHOWNOACTIVATE);
    }
  });
  view_controller_->ForceRedraw();
  return true;
}

void IslandHost::Close() {
  ++generation_;
  dragging_ = false;
  // The tooltip is owned by the island window: it never outlives it.
  HideTooltip();
  if (tooltip_) {
    ::DestroyWindow(tooltip_);
    tooltip_ = nullptr;
  }
  view_channel_.reset();
  const HWND window = window_;
  window_ = nullptr;
  view_controller_.reset();
  if (window) ::DestroyWindow(window);
}

void IslandHost::PushState() {
  if (!view_channel_) return;
  view_channel_->InvokeMethod("state",
                              std::make_unique<Value>(Value(payload_)));
}

void IslandHost::HandleViewCall(
    const flutter::MethodCall<Value>& call,
    std::unique_ptr<flutter::MethodResult<Value>> result) {
  const std::string& method = call.method_name();
  const auto* arguments = std::get_if<EncodableMap>(call.arguments());
  if (method == "ready") {
    result->Success(Value(payload_));
    return;
  }
  if (method == "control") {
    if (arguments && host_channel_) {
      host_channel_->InvokeMethod("control",
                                  std::make_unique<Value>(Value(*arguments)));
    }
    result->Success();
    return;
  }
  if (method == "active") {
    // The pointer is on the island or it is being used: fully opaque. Otherwise
    // it is half transparent so it never hides what is behind it.
    SetActive(arguments && ReadBool(*arguments, "active", false));
    result->Success();
    return;
  }
  if (method == "resize") {
    double width = 0;
    double height = 0;
    if (!arguments || !ReadDouble(*arguments, "width", &width) ||
        !ReadDouble(*arguments, "height", &height) || width <= 0 ||
        height <= 0) {
      result->Error("invalid_arguments", "Expected width and height.");
      return;
    }
    collapsed_ = ReadBool(*arguments, "collapsed", collapsed_);
    payload_[EncodableValue("collapsed")] = EncodableValue(collapsed_);
    Resize(width, height);
    NotifyPlacement();
    result->Success();
    return;
  }
  if (method == "dragStart") {
    POINT cursor;
    RECT rect;
    if (window_ && ::GetCursorPos(&cursor) &&
        ::GetWindowRect(window_, &rect)) {
      drag_offset_ = {cursor.x - rect.left, cursor.y - rect.top};
      dragging_ = true;
    }
    result->Success();
    return;
  }
  if (method == "dragMove") {
    POINT cursor;
    if (window_ && dragging_ && ::GetCursorPos(&cursor)) {
      ::SetWindowPos(window_, nullptr, cursor.x - drag_offset_.x,
                     cursor.y - drag_offset_.y, 0, 0,
                     SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    result->Success();
    return;
  }
  if (method == "dragEnd") {
    if (dragging_) {
      dragging_ = false;
      Reclamp();
      NotifyPlacement();
    }
    result->Success();
    return;
  }
  if (method == "tooltip") {
    // A native tooltip near the cursor: the island's window is exactly its
    // content, so a Flutter tooltip would be clipped. The answer says whether
    // it really showed; on false the island shows the label inline.
    std::string text;
    if (arguments) {
      if (const EncodableValue* value = Find(*arguments, "text")) {
        if (const auto* s = std::get_if<std::string>(value)) text = *s;
      }
    }
    result->Success(EncodableValue(ShowTooltip(Utf8ToWide(text))));
    return;
  }
  result->NotImplemented();
}

double IslandHost::Scale() const {
  if (!window_) return 1.0;
  const UINT dpi = ::GetDpiForWindow(window_);
  return dpi == 0 ? 1.0 : dpi / 96.0;
}

void IslandHost::Resize(double logical_width, double logical_height) {
  if (!window_) return;
  RECT rect;
  if (!::GetWindowRect(window_, &rect)) return;
  const double scale = Scale();
  const LONG width = static_cast<LONG>(std::lround(logical_width * scale));
  const LONG height = static_cast<LONG>(std::lround(logical_height * scale));
  // The top-left corner stays where it is, unless that pushes the island off
  // the screen.
  const RECT next =
      Clamped(RECT{rect.left, rect.top, rect.left + width, rect.top + height});
  ::SetWindowPos(window_, HWND_TOPMOST, next.left, next.top, width, height,
                 SWP_NOACTIVATE);
  ApplyShape();
}

bool IslandHost::EnsureTooltip() {
  if (tooltip_) return true;
  if (!window_) return false;
  static const bool controls_ready = [] {
    INITCOMMONCONTROLSEX controls = {};
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_WIN95_CLASSES;
    return ::InitCommonControlsEx(&controls) != FALSE;
  }();
  if (!controls_ready) return false;
  // Owned by the island window (destroyed with it), topmost so it shows above
  // the island, which is itself topmost.
  tooltip_ = ::CreateWindowExW(
      WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr,
      WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP, CW_USEDEFAULT, CW_USEDEFAULT,
      CW_USEDEFAULT, CW_USEDEFAULT, window_, nullptr,
      ::GetModuleHandleW(nullptr), nullptr);
  if (!tooltip_) return false;
  ::SetWindowPos(tooltip_, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  // One tool that is positioned by hand (TTF_TRACK | TTF_ABSOLUTE).
  TOOLINFOW tool = {};
  // The runner's manifest does not ask for Common Controls 6, so the 5.8
  // tooltip is used, and it rejects the full sizeof(TOOLINFOW) (which has a
  // field added in version 6). The V2 size works with both.
  tool.cbSize = TTTOOLINFOW_V2_SIZE;
  tool.uFlags = TTF_TRACK | TTF_ABSOLUTE;
  tool.hwnd = window_;
  tool.uId = 1;
  tool.lpszText = const_cast<LPWSTR>(L"");
  if (!::SendMessageW(tooltip_, TTM_ADDTOOLW, 0,
                      reinterpret_cast<LPARAM>(&tool))) {
    ::DestroyWindow(tooltip_);
    tooltip_ = nullptr;
    return false;
  }
  // Long labels ("Stop recording and save the transcript") stay on one line.
  ::SendMessageW(tooltip_, TTM_SETMAXTIPWIDTH, 0, 600);
  return true;
}

bool IslandHost::ShowTooltip(const std::wstring& text) {
  if (text.empty()) {
    HideTooltip();
    return tooltip_ != nullptr;
  }
  if (!window_ || !EnsureTooltip()) return false;
  tooltip_text_ = text;  // the tool reads it while the tooltip is shown
  TOOLINFOW tool = {};
  tool.cbSize = TTTOOLINFOW_V2_SIZE;
  tool.hwnd = window_;
  tool.uId = 1;
  tool.lpszText = tooltip_text_.data();
  ::SendMessageW(tooltip_, TTM_UPDATETIPTEXTW, 0,
                 reinterpret_cast<LPARAM>(&tool));
  // Just below the cursor (the pointer's own height is about 20 logical px).
  POINT cursor;
  if (!::GetCursorPos(&cursor)) return false;
  const LONG below = static_cast<LONG>(std::lround(22 * Scale()));
  ::SendMessageW(tooltip_, TTM_TRACKPOSITION, 0,
                 MAKELPARAM(cursor.x, cursor.y + below));
  ::SendMessageW(tooltip_, TTM_TRACKACTIVATE, TRUE,
                 reinterpret_cast<LPARAM>(&tool));
  // Keep it above the island, which is itself topmost.
  ::SetWindowPos(tooltip_, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  tooltip_visible_ = ::IsWindowVisible(tooltip_) != FALSE;
  return tooltip_visible_;
}

void IslandHost::HideTooltip() {
  if (!tooltip_ || !window_ || !tooltip_visible_) return;
  tooltip_visible_ = false;
  TOOLINFOW tool = {};
  tool.cbSize = TTTOOLINFOW_V2_SIZE;
  tool.hwnd = window_;
  tool.uId = 1;
  ::SendMessageW(tooltip_, TTM_TRACKACTIVATE, FALSE,
                 reinterpret_cast<LPARAM>(&tool));
}

void IslandHost::Reclamp() {
  if (!window_) return;
  RECT rect;
  if (!::GetWindowRect(window_, &rect)) return;
  const RECT next = Clamped(rect);
  if (next.left != rect.left || next.top != rect.top) {
    ::SetWindowPos(window_, nullptr, next.left, next.top, 0, 0,
                   SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

// The window is the island, a rectangle with the app's rounded corners (3 logical
// pixels, AppRadii.value in the shared UI kit). The corners are not part of the
// window, so clicks there reach whatever is underneath.
void IslandHost::ApplyShape() {
  if (!window_) return;
  RECT client;
  if (!::GetClientRect(window_, &client)) return;
  const int width = client.right - client.left;
  const int height = client.bottom - client.top;
  // CreateRoundRectRgn takes the width and height of the corner's ellipse.
  const int corner =
      static_cast<int>(std::lround(kCornerRadius * Scale())) * 2;
  const HRGN region =
      ::CreateRoundRectRgn(0, 0, width + 1, height + 1, corner, corner);
  // The system owns the region once it is set.
  if (!::SetWindowRgn(window_, region, TRUE)) ::DeleteObject(region);
}

void IslandHost::SetActive(bool active) {
  if (!window_) return;
  ::SetLayeredWindowAttributes(window_, 0, active ? 255 : kIdleAlpha,
                               LWA_ALPHA);
}

void IslandHost::NotifyPlacement() {
  if (!window_ || !host_channel_) return;
  RECT rect;
  if (!::GetWindowRect(window_, &rect)) return;
  EncodableMap placement;
  placement[EncodableValue("x")] = EncodableValue(static_cast<double>(rect.left));
  placement[EncodableValue("y")] = EncodableValue(static_cast<double>(rect.top));
  placement[EncodableValue("collapsed")] = EncodableValue(collapsed_);
  host_channel_->InvokeMethod("placement",
                              std::make_unique<Value>(Value(placement)));
}

// Leaves the window out of screenshots and screen recordings
// (WDA_EXCLUDEFROMCAPTURE, Windows 10 version 2004 / build 19041 and later;
// the call fails on older builds and the window then stays capturable).
// SUBCONSCIOUS_ISLAND_ALLOW_CAPTURE=1 skips it, to photograph the island
// while developing.
void IslandHost::ApplyCaptureExclusion() {
  hidden_from_capture_ = false;
  if (!window_) return;
  wchar_t allow[8] = {};
  if (::GetEnvironmentVariableW(L"SUBCONSCIOUS_ISLAND_ALLOW_CAPTURE", allow,
                                8) > 0) {
    return;
  }
  // Older builds accept the flag but treat it as WDA_MONITOR (the window turns
  // into a black rectangle in captures), which is worse than a visible island.
  if (!CaptureExclusionExpected()) return;
  hidden_from_capture_ =
      ::SetWindowDisplayAffinity(window_, WDA_EXCLUDEFROMCAPTURE) != 0;
}

LRESULT CALLBACK IslandHost::WindowProc(HWND window, UINT message,
                                        WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    ::SetWindowLongPtrW(window, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* host = reinterpret_cast<IslandHost*>(
      ::GetWindowLongPtrW(window, GWLP_USERDATA));
  if (host) return host->HandleMessage(window, message, wparam, lparam);
  return ::DefWindowProcW(window, message, wparam, lparam);
}

LRESULT IslandHost::HandleMessage(HWND window, UINT message, WPARAM wparam,
                                  LPARAM lparam) {
  if (view_controller_) {
    const std::optional<LRESULT> handled =
        view_controller_->HandleTopLevelWindowProc(window, message, wparam,
                                                   lparam);
    if (handled) return *handled;
  }
  switch (message) {
    case WM_MOUSEACTIVATE:
      // A click on the island never takes focus from the application the user
      // is working in (the meeting app).
      return MA_NOACTIVATE;
    case WM_SIZE:
      if (view_controller_ && view_controller_->view()) {
        RECT client;
        ::GetClientRect(window, &client);
        ::MoveWindow(view_controller_->view()->GetNativeWindow(), 0, 0,
                     client.right - client.left, client.bottom - client.top,
                     TRUE);
      }
      return 0;
    case WM_DPICHANGED: {
      const auto* suggested = reinterpret_cast<RECT*>(lparam);
      ::SetWindowPos(window, HWND_TOPMOST, suggested->left, suggested->top,
                     suggested->right - suggested->left,
                     suggested->bottom - suggested->top, SWP_NOACTIVATE);
      ApplyShape();
      return 0;
    }
    case WM_DISPLAYCHANGE:
      Reclamp();
      return 0;
    case WM_FONTCHANGE:
      if (view_controller_ && view_controller_->engine()) {
        view_controller_->engine()->ReloadSystemFonts();
      }
      return 0;
    case WM_NCDESTROY:
      ::SetWindowLongPtrW(window, GWLP_USERDATA, 0);
      break;
  }
  return ::DefWindowProcW(window, message, wparam, lparam);
}
