#ifndef RUNNER_ISLAND_WINDOW_H_
#define RUNNER_ISLAND_WINDOW_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>

// The desktop "island": a small floating panel that is the control surface of
// the meeting recorder (the meeting that was detected and where it is saved,
// Record, the recording clock, Stop, the saved file or the error).
//
// It is its own top-level window, separate from the main window, so it stays
// on screen when the main window is minimised, unfocused or elsewhere. The
// window is exactly as big as the island (so everything outside it is the
// desktop's own and receives clicks), always on top, never activated (a click
// does not take focus from the meeting app the user is in), kept out
// of the taskbar and Alt+Tab, and excluded from screen capture where Windows
// supports it (Windows 10 version 2004 and later).
//
// The window hosts a second, short-lived Flutter engine that runs the app's
// own Dart code with --subconscious-island-view and only draws the island. The
// main engine owns the meeting state: it opens, updates and closes this window
// over the "company.ancilla.subconscious/island" channel and receives the user's
// button presses and the island's position back on the same channel. The view
// resizes the window for the state it shows (a compact row, or taller for the
// folder picker) with the "resize" call, and shows native tooltips on request
// (the "tooltip" call).
class IslandHost {
 public:
  // |messenger| is the main engine's messenger.
  explicit IslandHost(flutter::BinaryMessenger* messenger);
  ~IslandHost();

  IslandHost(const IslandHost&) = delete;
  IslandHost& operator=(const IslandHost&) = delete;

 private:
  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;

  void HandleHostCall(
      const flutter::MethodCall<Value>& call,
      std::unique_ptr<flutter::MethodResult<Value>> result);
  void HandleViewCall(
      const flutter::MethodCall<Value>& call,
      std::unique_ptr<flutter::MethodResult<Value>> result);

  // Opens the window for the payload of a "show" call.
  bool Open(const Map& arguments, std::string* error);
  void Close();
  void PushState();

  // Window geometry. Sizes from Dart are logical pixels; the window works in
  // physical pixels.
  void Resize(double logical_width, double logical_height);
  void Reclamp();
  void ApplyShape();
  void SetActive(bool active);
  void NotifyPlacement();
  double Scale() const;

  void ApplyCaptureExclusion();

  // The native tooltip (a tracking TOOLTIPS_CLASS window owned by the island
  // window). The island is exactly as big as its content, so a Flutter tooltip
  // would be clipped. ShowTooltip puts |text| just below the cursor; an empty
  // text hides it.
  bool EnsureTooltip();
  // False when no native tooltip can be shown, so the island shows the label
  // inline instead.
  bool ShowTooltip(const std::wstring& text);
  void HideTooltip();

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam);
  LRESULT HandleMessage(HWND window, UINT message, WPARAM wparam,
                        LPARAM lparam);

  flutter::BinaryMessenger* main_messenger_;
  std::unique_ptr<flutter::MethodChannel<Value>> host_channel_;
  std::unique_ptr<flutter::MethodChannel<Value>> view_channel_;
  std::unique_ptr<flutter::FlutterViewController> view_controller_;
  HWND window_ = nullptr;
  uint64_t generation_ = 0;

  // What the island's engine gets: {state, look, collapsed}.
  Map payload_;
  bool collapsed_ = false;
  bool hidden_from_capture_ = false;

  HWND tooltip_ = nullptr;
  std::wstring tooltip_text_;
  bool tooltip_visible_ = false;

  bool dragging_ = false;
  POINT drag_offset_ = {0, 0};
};

#endif  // RUNNER_ISLAND_WINDOW_H_
