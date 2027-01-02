#include <windows.h>
#include <bcrypt.h>
#include <shellapi.h>

#include <cstdint>
#include <cstdlib>
#include <cwchar>
#include <cwctype>
#include <string>
#include <vector>

namespace {

constexpr wchar_t kDefaultMutex[] =
    L"Local\\sub.thewyj.uk.meridian.SingleInstance";
constexpr wchar_t kInstallerParams[] =
    L"/CLOSEAPPLICATIONS /RESTARTAPPLICATIONS";
constexpr DWORD kParentWaitTimeoutMs = 30000;
constexpr DWORD kMutexWaitTimeoutMs = 15000;
constexpr DWORD kMutexPollIntervalMs = 150;
constexpr DWORD kPostExitSettleMs = 250;
constexpr DWORD kHashChunkBytes = 65536;

std::wstring ToLowerAscii(std::wstring s) {
  for (auto& ch : s) {
    if (ch >= L'A' && ch <= L'Z') {
      ch = static_cast<wchar_t>(ch - L'A' + L'a');
    }
  }
  return s;
}

bool IsValidHex64(const std::wstring& s) {
  if (s.size() != 64) return false;
  for (wchar_t ch : s) {
    const bool is_digit = (ch >= L'0' && ch <= L'9');
    const bool is_lower = (ch >= L'a' && ch <= L'f');
    const bool is_upper = (ch >= L'A' && ch <= L'F');
    if (!is_digit && !is_lower && !is_upper) return false;
  }
  return true;
}

bool IsRegularNonReparseFile(const std::wstring& path) {
  if (path.empty()) return false;
  const DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) return false;
  if ((attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) return false;
  if ((attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return false;
  return true;
}

std::wstring ParentDirectory(const std::wstring& path) {
  const size_t pos = path.find_last_of(L"\\/");
  if (pos == std::wstring::npos) return L"";
  return path.substr(0, pos);
}

bool ParseUint32(const std::wstring& text, DWORD* out) {
  if (text.empty()) return false;
  wchar_t* end = nullptr;
  const unsigned long val = wcstoul(text.c_str(), &end, 10);
  if (end == text.c_str() || *end != L'\0') return false;
  *out = static_cast<DWORD>(val);
  return true;
}

bool WaitForTargetProcess(DWORD target_pid) {
  if (target_pid == 0 || target_pid == GetCurrentProcessId()) return true;
  HANDLE proc = OpenProcess(SYNCHRONIZE, FALSE, target_pid);
  if (!proc) {
    // Already exited (ERROR_INVALID_PARAMETER) -> safe to proceed.
    return GetLastError() == ERROR_INVALID_PARAMETER;
  }
  const DWORD wait = WaitForSingleObject(proc, kParentWaitTimeoutMs);
  CloseHandle(proc);
  return wait == WAIT_OBJECT_0;
}

bool WaitForMutexReleased(const std::wstring& mutex_name) {
  if (mutex_name.empty()) return true;
  const ULONGLONG deadline = GetTickCount64() + kMutexWaitTimeoutMs;
  for (;;) {
    SetLastError(ERROR_SUCCESS);
    HANDLE h = OpenMutexW(SYNCHRONIZE, FALSE, mutex_name.c_str());
    if (!h) {
      const DWORD err = GetLastError();
      if (err == ERROR_FILE_NOT_FOUND) {
        return true;
      }
      if (err != ERROR_ACCESS_DENIED) {
        return false;
      }
    } else {
      CloseHandle(h);
    }
    if (GetTickCount64() >= deadline) {
      return false;
    }
    Sleep(kMutexPollIntervalMs);
  }
}

bool ComputeFileSha256Hex(const std::wstring& path, std::wstring* out_hex) {
  if (!IsRegularNonReparseFile(path)) return false;
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;

  BCRYPT_ALG_HANDLE alg = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  DWORD hash_obj_len = 0;
  DWORD hash_len = 0;
  DWORD cb = 0;
  bool ok = false;

  if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) >=
          0 &&
      BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH,
                        reinterpret_cast<PUCHAR>(&hash_obj_len),
                        sizeof(hash_obj_len), &cb, 0) >= 0 &&
      BCryptGetProperty(alg, BCRYPT_HASH_LENGTH,
                        reinterpret_cast<PUCHAR>(&hash_len), sizeof(hash_len),
                        &cb, 0) >= 0 &&
      hash_len == 32) {
    std::vector<UCHAR> hash_obj(hash_obj_len);
    if (BCryptCreateHash(alg, &hash, hash_obj.data(), hash_obj_len, nullptr, 0,
                         0) >= 0) {
      std::vector<UCHAR> buf(kHashChunkBytes);
      bool read_ok = true;
      for (;;) {
        DWORD read_bytes = 0;
        if (!ReadFile(file, buf.data(), static_cast<DWORD>(buf.size()),
                      &read_bytes, nullptr)) {
          read_ok = false;
          break;
        }
        if (read_bytes == 0) break;
        if (BCryptHashData(hash, buf.data(), read_bytes, 0) < 0) {
          read_ok = false;
          break;
        }
      }
      if (read_ok) {
        std::vector<UCHAR> digest(hash_len);
        if (BCryptFinishHash(hash, digest.data(), hash_len, 0) >= 0) {
          static constexpr wchar_t kHex[] = L"0123456789abcdef";
          out_hex->clear();
          out_hex->reserve(64);
          for (UCHAR b : digest) {
            out_hex->push_back(kHex[(b >> 4) & 0x0F]);
            out_hex->push_back(kHex[b & 0x0F]);
          }
          ok = true;
        }
      }
    }
  }

  if (hash) BCryptDestroyHash(hash);
  if (alg) BCryptCloseAlgorithmProvider(alg, 0);
  CloseHandle(file);
  return ok;
}

void RelaunchAppIfPresent(const std::wstring& app_exe) {
  if (!IsRegularNonReparseFile(app_exe)) return;
  const std::wstring dir = ParentDirectory(app_exe);
  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.lpVerb = nullptr;
  sei.lpFile = app_exe.c_str();
  sei.lpDirectory = dir.empty() ? nullptr : dir.c_str();
  sei.nShow = SW_SHOWNORMAL;
  ShellExecuteExW(&sei);
}

bool StartsWithArg(const std::wstring& arg, const wchar_t* prefix,
                   std::wstring* out_value) {
  const size_t len = wcslen(prefix);
  if (arg.compare(0, len, prefix) != 0) return false;
  *out_value = arg.substr(len);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE, _In_opt_ HINSTANCE, _In_ wchar_t*,
                      _In_ int) {
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return 1;

  DWORD wait_pid = 0;
  std::wstring installer_path;
  std::wstring app_exe;
  std::wstring expected_sha256;
  std::wstring mutex_name = kDefaultMutex;

  for (int i = 1; i < argc; ++i) {
    const std::wstring arg = argv[i] ? argv[i] : L"";
    std::wstring val;
    if (StartsWithArg(arg, L"--wait-pid=", &val)) {
      if (!ParseUint32(val, &wait_pid)) {
        LocalFree(argv);
        return 1;
      }
    } else if (StartsWithArg(arg, L"--installer=", &val)) {
      installer_path = val;
    } else if (StartsWithArg(arg, L"--app-exe=", &val)) {
      app_exe = val;
    } else if (StartsWithArg(arg, L"--expected-sha256=", &val)) {
      expected_sha256 = ToLowerAscii(val);
    } else if (StartsWithArg(arg, L"--mutex=", &val)) {
      mutex_name = val;
    }
  }
  LocalFree(argv);

  if (!IsRegularNonReparseFile(installer_path)) {
    return 1;
  }
  if (!expected_sha256.empty() && !IsValidHex64(expected_sha256)) {
    return 1;
  }

  if (!WaitForTargetProcess(wait_pid)) {
    return 2;
  }
  if (!WaitForMutexReleased(mutex_name)) {
    return 3;
  }

  Sleep(kPostExitSettleMs);

  if (!expected_sha256.empty()) {
    std::wstring actual_sha256;
    if (!ComputeFileSha256Hex(installer_path, &actual_sha256) ||
        actual_sha256 != expected_sha256) {
      RelaunchAppIfPresent(app_exe);
      return 4;
    }
  }

  const std::wstring installer_dir = ParentDirectory(installer_path);
  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_NOCLOSEPROCESS;
  sei.lpVerb = nullptr;
  sei.lpFile = installer_path.c_str();
  sei.lpParameters = kInstallerParams;
  sei.lpDirectory = installer_dir.empty() ? nullptr : installer_dir.c_str();
  sei.nShow = SW_SHOWNORMAL;

  if (!ShellExecuteExW(&sei)) {
    // UAC rejected or launch failed: bring Meridian back so user is not stranded.
    RelaunchAppIfPresent(app_exe);
    return 5;
  }

  DWORD exit_code = 0;
  if (sei.hProcess) {
    WaitForSingleObject(sei.hProcess, INFINITE);
    if (!GetExitCodeProcess(sei.hProcess, &exit_code)) {
      exit_code = 1;
    }
    CloseHandle(sei.hProcess);
  }

  if (exit_code != 0) {
    // Installer was cancelled or failed: restore the existing app.
    RelaunchAppIfPresent(app_exe);
  }
  return 0;
}
