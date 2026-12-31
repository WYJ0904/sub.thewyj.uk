#include "flutter_window.h"

#include <shellapi.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayIconMessage = WM_APP + 42;
constexpr UINT kTrayIconId = 1001;

constexpr wchar_t kRunRegPath[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunRegValueName[] = L"Meridian";

std::wstring BuildAutostartCommand() {
  wchar_t exePath[MAX_PATH]{};
  DWORD len = GetModuleFileNameW(nullptr, exePath, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return L"";
  return std::wstring(L"\"") + exePath + L"\" --autostart";
}

bool IsLaunchAtStartupEnabled(LSTATUS* out_status = nullptr) {
  HKEY key = nullptr;
  LSTATUS st = RegOpenKeyExW(HKEY_CURRENT_USER, kRunRegPath, 0, KEY_READ, &key);
  if (st != ERROR_SUCCESS) {
    if (out_status) *out_status = st;
    return false;
  }
  DWORD type = 0;
  DWORD size = 0;
  st = RegQueryValueExW(key, kRunRegValueName, nullptr, &type, nullptr, &size);
  RegCloseKey(key);
  if (out_status) *out_status = st;
  return st == ERROR_SUCCESS &&
         (type == REG_SZ || type == REG_EXPAND_SZ) &&
         size > sizeof(wchar_t);
}

LSTATUS SetLaunchAtStartupEnabled(bool enabled) {
  HKEY key = nullptr;
  LSTATUS st = RegCreateKeyExW(HKEY_CURRENT_USER, kRunRegPath, 0, nullptr, 0,
                               KEY_WRITE, nullptr, &key, nullptr);
  if (st != ERROR_SUCCESS) return st;
  if (enabled) {
    std::wstring cmd = BuildAutostartCommand();
    if (cmd.empty()) {
      RegCloseKey(key);
      return ERROR_PATH_NOT_FOUND;
    }
    const DWORD bytes = static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t));
    st = RegSetValueExW(key, kRunRegValueName, 0, REG_SZ,
                        reinterpret_cast<const BYTE*>(cmd.c_str()), bytes);
  } else {
    st = RegDeleteValueW(key, kRunRegValueName);
    if (st == ERROR_FILE_NOT_FOUND) st = ERROR_SUCCESS;
  }
  RegCloseKey(key);
  return st;
}

constexpr UINT kCmdShowWindow = 4001;
constexpr UINT kCmdModeRule = 4010;
constexpr UINT kCmdModeGlobal = 4011;
constexpr UINT kCmdModeDirect = 4012;
constexpr UINT kCmdToggleSysProxy = 4020;
constexpr UINT kCmdToggleTun = 4021;
constexpr UINT kCmdCopyEnv = 4030;
constexpr UINT kCmdQuit = 4099;

std::wstring Utf8ToWide(const std::string& input) {
  if (input.empty()) return std::wstring();
  int len = MultiByteToWideChar(CP_UTF8, 0, input.c_str(),
                                static_cast<int>(input.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, input.c_str(),
                      static_cast<int>(input.size()), out.data(), len);
  return out;
}

std::string LookupString(const flutter::EncodableMap& map, const char* key,
                         const std::string& fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* s = std::get_if<std::string>(&it->second)) {
      return *s;
    }
  }
  return fallback;
}

bool LookupBool(const flutter::EncodableMap& map, const char* key,
                bool fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* b = std::get_if<bool>(&it->second)) {
      return *b;
    }
  }
  return fallback;
}

int LookupInt(const flutter::EncodableMap& map, const char* key, int fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* v = std::get_if<int32_t>(&it->second)) {
      return *v;
    }
    if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
      return static_cast<int>(*v64);
    }
  }
  return fallback;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  DestroyTrayIcon();
}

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
  SetupDesktopChannel();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();
  return true;
}

void FlutterWindow::SetupDesktopChannel() {
  desktop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "sub.thewyj.uk.meridian/win_desktop",
          &flutter::StandardMethodCodec::GetInstance());

  desktop_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "initTray") {
          InitTrayIcon();
          result->Success(flutter::EncodableValue(tray_created_));
          return;
        }
        if (method == "updateTray") {
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            tray_tooltip_ =
                Utf8ToWide(LookupString(*map, "tooltip", "Meridian"));
            tray_core_running_ = LookupBool(*map, "coreRunning", false);
            tray_mode_ = LookupString(*map, "mode", "rule");
            tray_sysproxy_enabled_ =
                LookupBool(*map, "systemProxyEnabled", false);
            tray_tun_enabled_ = LookupBool(*map, "tunEnabled", false);
            tray_mixed_port_ = LookupInt(*map, "mixedPort", 17890);
            close_to_tray_ =
                LookupBool(*map, "closeToTray", close_to_tray_) &&
                tray_created_;
          }
          if (tray_enabled_) {
            if (!tray_created_) {
              InitTrayIcon();
            } else {
              UpdateTrayIcon();
            }
          }
          result->Success(flutter::EncodableValue(tray_created_));
          return;
        }
        if (method == "getDevicePrefState") {
          LSTATUS launch_st = ERROR_SUCCESS;
          const bool launch_enabled = IsLaunchAtStartupEnabled(&launch_st);
          flutter::EncodableMap res;
          res[flutter::EncodableValue("launchEnabled")] =
              flutter::EncodableValue(launch_enabled);
          res[flutter::EncodableValue("launchQueryStatus")] =
              flutter::EncodableValue(static_cast<int64_t>(launch_st));
          res[flutter::EncodableValue("trayEnabled")] =
              flutter::EncodableValue(tray_enabled_);
          res[flutter::EncodableValue("trayCreated")] =
              flutter::EncodableValue(tray_created_);
          res[flutter::EncodableValue("closePolicy")] =
              flutter::EncodableValue(close_policy_);
          res[flutter::EncodableValue("closeToTray")] =
              flutter::EncodableValue(close_to_tray_);
          result->Success(flutter::EncodableValue(std::move(res)));
          return;
        }
        if (method == "setLaunchAtStartup") {
          bool desired = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            desired = LookupBool(*map, "enabled", false);
          }
          const LSTATUS st = SetLaunchAtStartupEnabled(desired);
          const bool actual = IsLaunchAtStartupEnabled();
          flutter::EncodableMap res;
          res[flutter::EncodableValue("ok")] =
              flutter::EncodableValue(st == ERROR_SUCCESS && actual == desired);
          res[flutter::EncodableValue("enabled")] =
              flutter::EncodableValue(actual);
          res[flutter::EncodableValue("errorCode")] = flutter::EncodableValue(
              st == ERROR_SUCCESS
                  ? ""
                  : ("win32_reg_error_" + std::to_string(st)));
          res[flutter::EncodableValue("message")] = flutter::EncodableValue(
              st == ERROR_SUCCESS
                  ? (actual ? "已写入当前用户开机启动项" : "已移除开机启动项")
                  : "写入 Windows 启动项注册表失败");
          result->Success(flutter::EncodableValue(std::move(res)));
          return;
        }
        if (method == "setTrayEnabled") {
          bool desired = true;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            desired = LookupBool(*map, "enabled", true);
          }
          tray_enabled_ = desired;
          if (desired) {
            InitTrayIcon();
          } else {
            DestroyTrayIcon();
            if (close_policy_ == "tray") {
              close_to_tray_ = false;
            }
          }
          const bool ok = desired ? tray_created_ : !tray_created_;
          flutter::EncodableMap res;
          res[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
          res[flutter::EncodableValue("enabled")] =
              flutter::EncodableValue(tray_created_);
          res[flutter::EncodableValue("closeToTray")] =
              flutter::EncodableValue(close_to_tray_);
          res[flutter::EncodableValue("errorCode")] = flutter::EncodableValue(
              ok ? "" : "tray_icon_update_failed");
          res[flutter::EncodableValue("message")] = flutter::EncodableValue(
              ok ? (tray_created_ ? "系统托盘已启用" : "系统托盘已关闭")
                 : "未能创建系统托盘图标");
          result->Success(flutter::EncodableValue(std::move(res)));
          return;
        }
        if (method == "setClosePolicy") {
          std::string policy = "ask";
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            policy = LookupString(*map, "policy", "ask");
          }
          if (policy != "ask" && policy != "tray" && policy != "exit") {
            flutter::EncodableMap res;
            res[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
            res[flutter::EncodableValue("policy")] =
                flutter::EncodableValue(close_policy_);
            res[flutter::EncodableValue("closeToTray")] =
                flutter::EncodableValue(close_to_tray_);
            res[flutter::EncodableValue("errorCode")] =
                flutter::EncodableValue("invalid_close_policy");
            res[flutter::EncodableValue("message")] =
                flutter::EncodableValue("无效的关闭策略");
            result->Success(flutter::EncodableValue(std::move(res)));
            return;
          }
          close_policy_ = policy;
          const bool tray_missing = (policy == "tray" && !tray_created_);
          close_to_tray_ = (policy == "tray" && tray_created_);
          flutter::EncodableMap res;
          res[flutter::EncodableValue("ok")] =
              flutter::EncodableValue(!tray_missing);
          res[flutter::EncodableValue("policy")] =
              flutter::EncodableValue(close_policy_);
          res[flutter::EncodableValue("closeToTray")] =
              flutter::EncodableValue(close_to_tray_);
          res[flutter::EncodableValue("errorCode")] = flutter::EncodableValue(
              tray_missing ? "tray_disabled_or_unavailable" : "");
          res[flutter::EncodableValue("message")] = flutter::EncodableValue(
              tray_missing ? "托盘未启用或不可用，无法隐藏到托盘，关闭时不会直接隐藏窗口"
                           : "已更新关闭策略");
          result->Success(flutter::EncodableValue(std::move(res)));
          return;
        }
        if (method == "setCloseToTray") {
          bool enabled = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            enabled = LookupBool(*map, "enabled", false);
          }
          if (enabled) {
            if (!tray_created_) {
              close_to_tray_ = false;
              result->Success(flutter::EncodableValue(false));
              return;
            }
            close_policy_ = "tray";
            close_to_tray_ = true;
          } else {
            close_to_tray_ = false;
            // Preserve explicit "ask" policy; only transition "tray" -> "exit".
            if (close_policy_ == "tray") {
              close_policy_ = "exit";
            }
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "hideWindow") {
          if (!tray_created_) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          ShowWindow(GetHandle(), SW_HIDE);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "showWindow") {
          ShowAndFocusWindow();
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "destroyTray") {
          DestroyTrayIcon();
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "quitApplication") {
          quitting_ = true;
          DestroyTrayIcon();
          result->Success(flutter::EncodableValue(true));
          PostMessage(GetHandle(), WM_CLOSE, 0, 0);
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::InitTrayIcon() {
  if (!tray_enabled_) return;
  if (tray_created_) {
    UpdateTrayIcon();
    return;
  }
  HWND hwnd = GetHandle();
  if (!hwnd) return;

  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayIconMessage;
  UINT iconRes = IDI_TRAY_IDLE;
  if (tray_tun_enabled_) {
    iconRes = IDI_TRAY_TUN;
  } else if (tray_sysproxy_enabled_) {
    iconRes = IDI_TRAY_SYSPROXY;
  } else if (tray_core_running_) {
    iconRes = IDI_TRAY_CONNECTED;
  }
  nid.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(iconRes), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
  if (!nid.hIcon) {
    nid.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
  }
  wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);

  tray_created_ = Shell_NotifyIconW(NIM_ADD, &nid) == TRUE;
}

void FlutterWindow::UpdateTrayIcon() {
  if (!tray_created_) return;
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  UINT iconRes = IDI_TRAY_IDLE;
  if (tray_tun_enabled_) {
    iconRes = IDI_TRAY_TUN;
  } else if (tray_sysproxy_enabled_) {
    iconRes = IDI_TRAY_SYSPROXY;
  } else if (tray_core_running_) {
    iconRes = IDI_TRAY_CONNECTED;
  }
  nid.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(iconRes), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
  nid.uFlags = NIF_TIP | (nid.hIcon ? NIF_ICON : 0);
  wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);
  Shell_NotifyIconW(NIM_MODIFY, &nid);
  if (nid.hIcon) {
    DestroyIcon(nid.hIcon);
  }
}

void FlutterWindow::DestroyTrayIcon() {
  if (!tray_created_) return;
  HWND hwnd = GetHandle();
  if (hwnd) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(NOTIFYICONDATAW);
    nid.hWnd = hwnd;
    nid.uID = kTrayIconId;
    Shell_NotifyIconW(NIM_DELETE, &nid);
  }
  tray_created_ = false;
}

void FlutterWindow::ShowAndFocusWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ShowWindow(hwnd, SW_RESTORE);
  ShowWindow(hwnd, SW_SHOW);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::SendTrayAction(const std::string& action) {
  if (!desktop_channel_) return;
  flutter::EncodableMap args;
  args[flutter::EncodableValue("action")] = flutter::EncodableValue(action);
  desktop_channel_->InvokeMethod(
      "trayAction",
      std::make_unique<flutter::EncodableValue>(std::move(args)));
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  HMENU menu = CreatePopupMenu();
  if (!menu) return;

  AppendMenuW(menu, MF_STRING, kCmdShowWindow, L"显示主窗口");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  UINT ruleFlags = MF_STRING | (tray_mode_ == "rule" ? MF_CHECKED : 0);
  UINT globalFlags = MF_STRING | (tray_mode_ == "global" ? MF_CHECKED : 0);
  UINT directFlags = MF_STRING | (tray_mode_ == "direct" ? MF_CHECKED : 0);
  AppendMenuW(menu, ruleFlags, kCmdModeRule, L"模式：规则 (Rule)");
  AppendMenuW(menu, globalFlags, kCmdModeGlobal, L"模式：全局 (Global)");
  AppendMenuW(menu, directFlags, kCmdModeDirect, L"模式：直连 (Direct)");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  UINT sysFlags = MF_STRING | (tray_sysproxy_enabled_ ? MF_CHECKED : 0);
  UINT tunFlags = MF_STRING | (tray_tun_enabled_ ? MF_CHECKED : 0);
  AppendMenuW(menu, sysFlags, kCmdToggleSysProxy, L"系统代理（WinINet）");
  AppendMenuW(menu, tunFlags, kCmdToggleTun, L"虚拟网卡 TUN");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  AppendMenuW(menu, MF_STRING, kCmdCopyEnv, L"复制 PowerShell 代理命令");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdQuit, L"退出并恢复代理");

  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(hwnd);
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y,
                            0, hwnd, nullptr);
  PostMessage(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);

  switch (cmd) {
    case kCmdShowWindow:
      ShowAndFocusWindow();
      break;
    case kCmdModeRule:
      SendTrayAction("mode_rule");
      break;
    case kCmdModeGlobal:
      SendTrayAction("mode_global");
      break;
    case kCmdModeDirect:
      SendTrayAction("mode_direct");
      break;
    case kCmdToggleSysProxy:
      SendTrayAction("toggle_sysproxy");
      break;
    case kCmdToggleTun:
      SendTrayAction("toggle_tun");
      break;
    case kCmdCopyEnv:
      SendTrayAction("copy_env");
      break;
    case kCmdQuit:
      if (desktop_channel_) {
        SendTrayAction("exit");
      } else {
        quitting_ = true;
        DestroyTrayIcon();
        PostMessage(hwnd, WM_CLOSE, 0, 0);
      }
      break;
    default:
      break;
  }
}

void FlutterWindow::OnDestroy() {
  DestroyTrayIcon();
  desktop_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case kTrayIconMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        ShowAndFocusWindow();
      } else if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
      }
      return 0;
    case WM_CLOSE:
      if (close_policy_ == "tray" && close_to_tray_ && tray_created_ &&
          !quitting_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      if (close_policy_ == "ask" && !quitting_ && desktop_channel_) {
        SendTrayAction("close_requested");
        return 0;
      }
      if (!quitting_ && desktop_channel_) {
        quitting_ = true;
        SendTrayAction("exit");
        return 0;
      }
      break;
    case WM_QUERYENDSESSION:
      if (desktop_channel_) {
        desktop_channel_->InvokeMethod("sessionEnding", nullptr);
      }
      return TRUE;
    case WM_ENDSESSION:
      if (wparam != 0 && desktop_channel_) {
        desktop_channel_->InvokeMethod("sessionEnding", nullptr);
      }
      DestroyTrayIcon();
      return 0;
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
