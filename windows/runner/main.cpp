#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstdlib>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {
constexpr wchar_t kWaitPidPrefix[] = L"--admin-restart-wait-pid=";
constexpr wchar_t kSingleInstanceMutex[] =
    L"Local\\sub.thewyj.uk.meridian.SingleInstance";
constexpr DWORD kWaitTimeoutMs = 10000;

// When relaunched with UAC elevation, wait for the previous non-elevated
// Meridian process to exit and release the single-instance mutex and core.
void WaitForAdminRestartSource(const std::wstring& cmd_line) {
  const size_t pos = cmd_line.find(kWaitPidPrefix);
  if (pos == std::wstring::npos) return;
  const wchar_t* start = cmd_line.c_str() + pos + wcslen(kWaitPidPrefix);
  wchar_t* end = nullptr;
  unsigned long target_pid = wcstoul(start, &end, 10);
  if (target_pid == 0 || target_pid == GetCurrentProcessId()) return;

  HANDLE proc = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION,
                            FALSE, static_cast<DWORD>(target_pid));
  if (!proc) return;
  WaitForSingleObject(proc, kWaitTimeoutMs);
  CloseHandle(proc);
}

void FocusExistingInstanceWindow() {
  HWND existing = FindWindowW(nullptr, L"Meridian");
  if (!existing) return;
  ShowWindow(existing, SW_RESTORE);
  ShowWindow(existing, SW_SHOW);
  SetForegroundWindow(existing);
}
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::wstring raw_cmd = command_line ? command_line : L"";
  WaitForAdminRestartSource(raw_cmd);

  HANDLE mutex = CreateMutexW(nullptr, FALSE, kSingleInstanceMutex);
  if (mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
    FocusExistingInstanceWindow();
    CloseHandle(mutex);
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(48, 36);
  Win32Window::Size size(1360, 840);
  if (!window.Create(L"Meridian", origin, size)) {
    if (mutex) CloseHandle(mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (mutex) CloseHandle(mutex);
  return EXIT_SUCCESS;
}
