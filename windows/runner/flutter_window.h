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
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool is_autostart = false);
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
  void CancelAutostartShowTimer();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_channel_;

  bool is_autostart_ = false;
  bool initial_show_decided_ = false;
  bool autostart_timer_active_ = false;
  bool wts_registered_ = false;
  bool session_ending_handled_ = false;
  UINT wm_show_window_ = 0;
  UINT taskbar_created_msg_ = 0;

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

  // Optional localized tray menu labels (Chinese defaults for backward compat).
  std::wstring tray_label_show_ = L"显示主窗口";
  std::wstring tray_label_mode_rule_ = L"模式：规则 (Rule)";
  std::wstring tray_label_mode_global_ = L"模式：全局 (Global)";
  std::wstring tray_label_mode_direct_ = L"模式：直连 (Direct)";
  std::wstring tray_label_sysproxy_ = L"系统代理（WinINet）";
  std::wstring tray_label_tun_ = L"虚拟网卡 TUN";
  std::wstring tray_label_copy_env_ = L"复制 PowerShell 代理命令";
  std::wstring tray_label_quit_ = L"退出并恢复代理";
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
