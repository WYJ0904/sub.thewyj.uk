#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cwchar>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr int kMinWindowWidthLogical = 720;
constexpr int kMinWindowHeightLogical = 520;

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = Win32Window::kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return Win32Window::kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(Win32Window::kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  if (dpi == 0) {
    dpi = 96;
  }
  double scale_factor = dpi / 96.0;

  int window_w = Scale(static_cast<int>(size.width), scale_factor);
  int window_h = Scale(static_cast<int>(size.height), scale_factor);
  int window_x = origin.x;
  int window_y = origin.y;

  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (GetMonitorInfoW(monitor, &mi)) {
    const int work_w = mi.rcWork.right - mi.rcWork.left;
    const int work_h = mi.rcWork.bottom - mi.rcWork.top;
    if (work_w > 0 && work_h > 0) {
      const int max_w = std::min(work_w, static_cast<int>(work_w * 0.92));
      const int max_h = std::min(work_h, static_cast<int>(work_h * 0.92));
      window_w = std::min(window_w, max_w > 0 ? max_w : work_w);
      window_h = std::min(window_h, max_h > 0 ? max_h : work_h);
    }
    if (mi.rcWork.left == 0 && mi.rcWork.top == 0 && origin.x >= 0 &&
        origin.y >= 0) {
      window_x = Scale(origin.x, scale_factor);
      window_y = Scale(origin.y, scale_factor);
    }
    if (window_x + window_w > mi.rcWork.right) {
      window_x = mi.rcWork.right - window_w;
    }
    if (window_y + window_h > mi.rcWork.bottom) {
      window_y = mi.rcWork.bottom - window_h;
    }
    window_x = std::max<int>(window_x, mi.rcWork.left);
    window_y = std::max<int>(window_y, mi.rcWork.top);
  } else {
    window_x = Scale(origin.x, scale_factor);
    window_y = Scale(origin.y, scale_factor);
  }

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW, window_x, window_y,
      window_w, window_h, nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      RECT newRect = *reinterpret_cast<const RECT*>(lparam);
      HMONITOR dest_monitor =
          MonitorFromRect(&newRect, MONITOR_DEFAULTTONEAREST);
      MONITORINFO mi{};
      mi.cbSize = sizeof(mi);
      if (dest_monitor && GetMonitorInfoW(dest_monitor, &mi)) {
        const LONG work_w = mi.rcWork.right - mi.rcWork.left;
        const LONG work_h = mi.rcWork.bottom - mi.rcWork.top;
        LONG newWidth = newRect.right - newRect.left;
        LONG newHeight = newRect.bottom - newRect.top;
        if (work_w > 0 && newWidth > work_w) {
          newWidth = work_w;
        }
        if (work_h > 0 && newHeight > work_h) {
          newHeight = work_h;
        }
        LONG newLeft = newRect.left;
        LONG newTop = newRect.top;
        if (newLeft + newWidth > mi.rcWork.right) {
          newLeft = mi.rcWork.right - newWidth;
        }
        if (newTop + newHeight > mi.rcWork.bottom) {
          newTop = mi.rcWork.bottom - newHeight;
        }
        newLeft = std::max(newLeft, mi.rcWork.left);
        newTop = std::max(newTop, mi.rcWork.top);
        newRect.left = newLeft;
        newRect.top = newTop;
        newRect.right = newLeft + newWidth;
        newRect.bottom = newTop + newHeight;
      }

      SetWindowPos(hwnd, nullptr, newRect.left, newRect.top,
                   newRect.right - newRect.left, newRect.bottom - newRect.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }

    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      UINT dpi = monitor ? FlutterDesktopGetDpiForMonitor(monitor) : 96;
      if (dpi == 0) {
        dpi = 96;
      }
      const double scale = dpi / 96.0;
      LONG min_w = static_cast<LONG>(Scale(kMinWindowWidthLogical, scale));
      LONG min_h = static_cast<LONG>(Scale(kMinWindowHeightLogical, scale));
      MONITORINFO mi{};
      mi.cbSize = sizeof(mi);
      if (monitor && GetMonitorInfoW(monitor, &mi)) {
        const LONG work_w = mi.rcWork.right - mi.rcWork.left;
        const LONG work_h = mi.rcWork.bottom - mi.rcWork.top;
        if (work_w > 0 && min_w > work_w) {
          min_w = work_w;
        }
        if (work_h > 0 && min_h > work_h) {
          min_h = work_h;
        }
      }
      mmi->ptMinTrackSize.x = min_w;
      mmi->ptMinTrackSize.y = min_h;
      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE && child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;

    case WM_SETTINGCHANGE:
      if (lparam != 0 &&
          _wcsicmp(reinterpret_cast<const wchar_t*>(lparam),
                   L"ImmersiveColorSet") == 0) {
        UpdateTheme(hwnd);
        return 0;
      }
      break;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

void Win32Window::SetDarkTitleBar(std::optional<bool> dark_mode) {
  dark_mode_override_ = dark_mode;
  if (window_handle_) {
    UpdateTheme(window_handle_);
  }
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  Win32Window* self = GetThisFromHandle(window);
  if (self && self->dark_mode_override_.has_value()) {
    BOOL enable_dark_mode = self->dark_mode_override_.value() ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
    return;
  }

  DWORD light_mode = 1;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
