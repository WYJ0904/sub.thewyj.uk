#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

#include "win32_window.h"

// Hosts the Flutter view plus native Windows system tray, close-to-tray,
// and WM_ENDSESSION shutdown hooks (zero extra third-party plugins).
class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupDesktopChannel();
  void InitTrayIcon();
  void UpdateTrayIcon();
  void DestroyTrayIcon();
  void ShowTrayContextMenu();
  void ShowAndFocusWindow();
  void SendTrayAction(const std::string& action);

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_channel_;

  bool tray_created_ = false;
  bool tray_enabled_ = true;
  bool close_to_tray_ = false;
  std::string close_policy_ = "ask";
  bool quitting_ = false;

  // Mirrored strictly from real Dart/OS state.
  std::wstring tray_tooltip_ = L"Meridian";
  bool tray_core_running_ = false;
  std::string tray_mode_ = "rule";
  bool tray_sysproxy_enabled_ = false;
  bool tray_tun_enabled_ = false;
  int tray_mixed_port_ = 17890;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
