#include "flutter_window.h"

#include <shellapi.h>
#include <wininet.h>
#include <wtsapi32.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cwchar>
#include <cwctype>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayIconMessage = WM_APP + 42;
constexpr UINT kTrayIconId = 1001;
constexpr UINT_PTR kAutostartShowTimerId = 1002;
constexpr UINT kAutostartFailsafeMs = 4000;
constexpr ULONGLONG kSessionEndingWaitBudgetMs = 2500ULL;
constexpr DWORD kMaxJournalBytes = 65536;

constexpr wchar_t kShowWindowMessageName[] =
    L"sub.thewyj.uk.meridian.ShowWindow";
constexpr wchar_t kTaskbarCreatedMessageName[] = L"TaskbarCreated";
constexpr wchar_t kRunRegPath[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunRegValueName[] = L"Meridian";

std::wstring GetCurrentExecutablePath() {
  std::vector<wchar_t> buffer(MAX_PATH, L'\0');
  for (;;) {
    SetLastError(ERROR_SUCCESS);
    const DWORD len = GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (len == 0) {
      return L"";
    }
    if (len < buffer.size() - 1) {
      return std::wstring(buffer.data(), len);
    }
    if (buffer.size() >= 32768) {
      return L"";
    }
    buffer.resize(std::min<size_t>(buffer.size() * 2, 32768), L'\0');
  }
}

std::wstring NormalizePathForCompare(std::wstring path) {
  while (!path.empty() && std::iswspace(path.front())) {
    path.erase(path.begin());
  }
  while (!path.empty() && std::iswspace(path.back())) {
    path.pop_back();
  }
  std::replace(path.begin(), path.end(), L'/', L'\\');
  return path;
}

std::wstring ExtractExecutableFromCommandLine(const std::wstring& cmd) {
  size_t i = 0;
  while (i < cmd.size() && std::iswspace(cmd[i])) {
    ++i;
  }
  if (i >= cmd.size()) return L"";
  if (cmd[i] == L'"') {
    ++i;
    const size_t close = cmd.find(L'"', i);
    if (close == std::wstring::npos) {
      return cmd.substr(i);
    }
    return cmd.substr(i, close - i);
  }
  const size_t space = cmd.find_first_of(L" \t", i);
  if (space == std::wstring::npos) {
    return cmd.substr(i);
  }
  return cmd.substr(i, space - i);
}

std::wstring BuildAutostartCommand() {
  std::wstring exe_path = GetCurrentExecutablePath();
  if (exe_path.empty()) return L"";
  return L"\"" + exe_path + L"\" --autostart";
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
  if (st != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ) ||
      size <= sizeof(wchar_t)) {
    RegCloseKey(key);
    if (out_status) *out_status = st;
    return false;
  }

  std::vector<wchar_t> raw((size / sizeof(wchar_t)) + 2, L'\0');
  DWORD read_size = static_cast<DWORD>(raw.size() * sizeof(wchar_t));
  st = RegQueryValueExW(key, kRunRegValueName, nullptr, &type,
                        reinterpret_cast<LPBYTE>(raw.data()), &read_size);
  RegCloseKey(key);
  if (out_status) *out_status = st;
  if (st != ERROR_SUCCESS) {
    return false;
  }

  std::wstring value(raw.data());
  if (type == REG_EXPAND_SZ) {
    const DWORD needed = ExpandEnvironmentStringsW(value.c_str(), nullptr, 0);
    if (needed > 0 && needed <= 32768) {
      std::vector<wchar_t> expanded(needed, L'\0');
      const DWORD written =
          ExpandEnvironmentStringsW(value.c_str(), expanded.data(), needed);
      if (written > 0 && written <= needed) {
        value.assign(expanded.data());
      }
    }
  }

  const std::wstring registered_exe =
      NormalizePathForCompare(ExtractExecutableFromCommandLine(value));
  const std::wstring current_exe =
      NormalizePathForCompare(GetCurrentExecutablePath());
  if (registered_exe.empty() || current_exe.empty()) {
    return false;
  }
  return _wcsicmp(registered_exe.c_str(), current_exe.c_str()) == 0;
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

int GetTrayIconDim(HWND hwnd, int metric_index) {
  UINT dpi = 96;
  HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  if (monitor) {
    const UINT monitor_dpi = FlutterDesktopGetDpiForMonitor(monitor);
    if (monitor_dpi > 0) {
      dpi = monitor_dpi;
    }
  }
  using GetSystemMetricsForDpiFn = int(WINAPI*)(int, UINT);
  static GetSystemMetricsForDpiFn get_metrics_for_dpi =
      reinterpret_cast<GetSystemMetricsForDpiFn>(GetProcAddress(
          GetModuleHandleW(L"user32.dll"), "GetSystemMetricsForDpi"));
  if (get_metrics_for_dpi) {
    const int val = get_metrics_for_dpi(metric_index, dpi);
    if (val > 0) {
      return val;
    }
  }
  return GetSystemMetrics(metric_index);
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

std::optional<bool> LookupOptionalBool(const flutter::EncodableMap& map,
                                       const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* b = std::get_if<bool>(&it->second)) {
      return *b;
    }
  }
  return std::nullopt;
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

// --- Minimal zero-dependency JSON parser for WM_ENDSESSION WinINet fallback ---

struct JournalSnapshot {
  DWORD flags = PROXY_TYPE_DIRECT;
  std::string proxy_server;
  std::string proxy_override;
  std::string auto_config_url;
  bool read_succeeded = false;
  bool has_snapshot = false;
};

struct JournalRecord {
  JournalSnapshot original;
  std::string applied_mode;
  int applied_port = 0;
  std::string applied_pac_url;
};

void SkipJsonWs(const std::string& s, size_t* pos) {
  while (*pos < s.size()) {
    const char c = s[*pos];
    if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
      ++(*pos);
    } else {
      break;
    }
  }
}

void AppendUtf8Codepoint(std::string* out, uint32_t cp) {
  if (cp <= 0x7Fu) {
    out->push_back(static_cast<char>(cp));
  } else if (cp <= 0x7FFu) {
    out->push_back(static_cast<char>(0xC0u | (cp >> 6)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0xFFFFu) {
    out->push_back(static_cast<char>(0xE0u | (cp >> 12)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0x10FFFFu) {
    out->push_back(static_cast<char>(0xF0u | (cp >> 18)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  }
}

bool ParseHex4(const std::string& s, size_t pos, uint32_t* out) {
  if (pos + 4 > s.size()) return false;
  uint32_t val = 0;
  for (size_t i = 0; i < 4; ++i) {
    const char c = s[pos + i];
    uint32_t d = 0;
    if (c >= '0' && c <= '9') {
      d = static_cast<uint32_t>(c - '0');
    } else if (c >= 'a' && c <= 'f') {
      d = static_cast<uint32_t>(c - 'a' + 10);
    } else if (c >= 'A' && c <= 'F') {
      d = static_cast<uint32_t>(c - 'A' + 10);
    } else {
      return false;
    }
    val = (val << 4) | d;
  }
  *out = val;
  return true;
}

bool ParseJsonString(const std::string& s, size_t* pos, std::string* out) {
  SkipJsonWs(s, pos);
  if (*pos >= s.size() || s[*pos] != '"') return false;
  ++(*pos);
  out->clear();
  while (*pos < s.size()) {
    const char c = s[*pos];
    ++(*pos);
    if (c == '"') {
      return true;
    }
    if (c == '\\') {
      if (*pos >= s.size()) return false;
      const char esc = s[*pos];
      ++(*pos);
      switch (esc) {
        case '"':
        case '\\':
        case '/':
          out->push_back(esc);
          break;
        case 'b':
          out->push_back('\b');
          break;
        case 'f':
          out->push_back('\f');
          break;
        case 'n':
          out->push_back('\n');
          break;
        case 'r':
          out->push_back('\r');
          break;
        case 't':
          out->push_back('\t');
          break;
        case 'u': {
          uint32_t cp = 0;
          if (!ParseHex4(s, *pos, &cp)) return false;
          *pos += 4;
          if (cp >= 0xD800u && cp <= 0xDBFFu && *pos + 6 <= s.size() &&
              s[*pos] == '\\' && s[*pos + 1] == 'u') {
            uint32_t low = 0;
            if (ParseHex4(s, *pos + 2, &low) && low >= 0xDC00u &&
                low <= 0xDFFFu) {
              *pos += 6;
              cp = 0x10000u + (((cp - 0xD800u) << 10) | (low - 0xDC00u));
            }
          }
          AppendUtf8Codepoint(out, cp);
          break;
        }
        default:
          return false;
      }
    } else {
      out->push_back(c);
    }
  }
  return false;
}

bool ParseJsonInt64(const std::string& s, size_t* pos, int64_t* out) {
  SkipJsonWs(s, pos);
  if (*pos >= s.size()) return false;
  const char* start = s.c_str() + *pos;
  char* end = nullptr;
  const long long val = std::strtoll(start, &end, 10);
  if (end == start) return false;
  *pos = static_cast<size_t>(end - s.c_str());
  *out = static_cast<int64_t>(val);
  return true;
}

bool ParseJsonBool(const std::string& s, size_t* pos, bool* out) {
  SkipJsonWs(s, pos);
  if (s.compare(*pos, 4, "true") == 0) {
    *pos += 4;
    *out = true;
    return true;
  }
  if (s.compare(*pos, 5, "false") == 0) {
    *pos += 5;
    *out = false;
    return true;
  }
  return false;
}

bool SkipJsonValue(const std::string& s, size_t* pos, int depth) {
  if (depth > 16) return false;
  SkipJsonWs(s, pos);
  if (*pos >= s.size()) return false;
  const char c = s[*pos];
  if (c == '"') {
    std::string dummy;
    return ParseJsonString(s, pos, &dummy);
  }
  if (c == '{') {
    ++(*pos);
    SkipJsonWs(s, pos);
    if (*pos < s.size() && s[*pos] == '}') {
      ++(*pos);
      return true;
    }
    for (;;) {
      std::string key;
      if (!ParseJsonString(s, pos, &key)) return false;
      SkipJsonWs(s, pos);
      if (*pos >= s.size() || s[*pos] != ':') return false;
      ++(*pos);
      if (!SkipJsonValue(s, pos, depth + 1)) return false;
      SkipJsonWs(s, pos);
      if (*pos >= s.size()) return false;
      if (s[*pos] == '}') {
        ++(*pos);
        return true;
      }
      if (s[*pos] != ',') return false;
      ++(*pos);
    }
  }
  if (c == '[') {
    ++(*pos);
    SkipJsonWs(s, pos);
    if (*pos < s.size() && s[*pos] == ']') {
      ++(*pos);
      return true;
    }
    for (;;) {
      if (!SkipJsonValue(s, pos, depth + 1)) return false;
      SkipJsonWs(s, pos);
      if (*pos >= s.size()) return false;
      if (s[*pos] == ']') {
        ++(*pos);
        return true;
      }
      if (s[*pos] != ',') return false;
      ++(*pos);
    }
  }
  if (s.compare(*pos, 4, "null") == 0) {
    *pos += 4;
    return true;
  }
  bool b = false;
  if (ParseJsonBool(s, pos, &b)) return true;
  const char* start = s.c_str() + *pos;
  char* end = nullptr;
  std::strtod(start, &end);
  if (end != start) {
    *pos = static_cast<size_t>(end - s.c_str());
    return true;
  }
  return false;
}

bool ParseJournalSnapshotObject(const std::string& s, size_t* pos,
                                JournalSnapshot* out) {
  SkipJsonWs(s, pos);
  if (*pos >= s.size() || s[*pos] != '{') return false;
  ++(*pos);
  SkipJsonWs(s, pos);
  if (*pos < s.size() && s[*pos] == '}') {
    ++(*pos);
    out->has_snapshot = true;
    return true;
  }
  for (;;) {
    std::string key;
    if (!ParseJsonString(s, pos, &key)) return false;
    SkipJsonWs(s, pos);
    if (*pos >= s.size() || s[*pos] != ':') return false;
    ++(*pos);
    if (key == "flags") {
      int64_t val = PROXY_TYPE_DIRECT;
      if (!ParseJsonInt64(s, pos, &val)) return false;
      out->flags = static_cast<DWORD>(val);
    } else if (key == "proxyServer") {
      if (!ParseJsonString(s, pos, &out->proxy_server)) return false;
    } else if (key == "proxyOverride") {
      if (!ParseJsonString(s, pos, &out->proxy_override)) return false;
    } else if (key == "autoConfigUrl") {
      if (!ParseJsonString(s, pos, &out->auto_config_url)) return false;
    } else if (key == "readSucceeded") {
      if (!ParseJsonBool(s, pos, &out->read_succeeded)) return false;
    } else {
      if (!SkipJsonValue(s, pos, 1)) return false;
    }
    SkipJsonWs(s, pos);
    if (*pos >= s.size()) return false;
    if (s[*pos] == '}') {
      ++(*pos);
      out->has_snapshot = true;
      return true;
    }
    if (s[*pos] != ',') return false;
    ++(*pos);
  }
}

bool ParseJournalJson(const std::string& s, JournalRecord* out) {
  size_t pos = 0;
  SkipJsonWs(s, &pos);
  if (pos >= s.size() || s[pos] != '{') return false;
  ++pos;
  SkipJsonWs(s, &pos);
  if (pos < s.size() && s[pos] == '}') return false;
  for (;;) {
    std::string key;
    if (!ParseJsonString(s, &pos, &key)) return false;
    SkipJsonWs(s, &pos);
    if (pos >= s.size() || s[pos] != ':') return false;
    ++pos;
    if (key == "originalSnapshot") {
      if (!ParseJournalSnapshotObject(s, &pos, &out->original)) return false;
    } else if (key == "appliedMode") {
      if (!ParseJsonString(s, &pos, &out->applied_mode)) return false;
    } else if (key == "appliedPort") {
      int64_t val = 0;
      if (!ParseJsonInt64(s, &pos, &val)) return false;
      out->applied_port = static_cast<int>(val);
    } else if (key == "appliedPacUrl") {
      if (!ParseJsonString(s, &pos, &out->applied_pac_url)) return false;
    } else {
      if (!SkipJsonValue(s, &pos, 1)) return false;
    }
    SkipJsonWs(s, &pos);
    if (pos >= s.size()) return false;
    if (s[pos] == '}') {
      return out->original.has_snapshot;
    }
    if (s[pos] != ',') return false;
    ++pos;
  }
}

std::wstring TrimWide(std::wstring s) {
  while (!s.empty() && std::iswspace(s.front())) {
    s.erase(s.begin());
  }
  while (!s.empty() && std::iswspace(s.back())) {
    s.pop_back();
  }
  return s;
}

bool MatchesLocalAppliedManualProxy(const std::wstring& live_server,
                                    int applied_port) {
  if (applied_port <= 0 || applied_port > 65535) return false;
  const std::wstring trimmed = TrimWide(live_server);
  const std::wstring port_str = std::to_wstring(applied_port);
  const std::wstring candidates[] = {
      L"127.0.0.1:" + port_str,
      L"localhost:" + port_str,
      L"http://127.0.0.1:" + port_str,
  };
  for (const auto& candidate : candidates) {
    if (_wcsicmp(trimmed.c_str(), candidate.c_str()) == 0) {
      return true;
    }
  }
  return false;
}

std::wstring GetSysProxyJournalPath() {
  DWORD needed = GetEnvironmentVariableW(L"APPDATA", nullptr, 0);
  if (needed == 0 || needed > 32768) return L"";
  std::vector<wchar_t> buf(needed, L'\0');
  const DWORD written = GetEnvironmentVariableW(L"APPDATA", buf.data(), needed);
  if (written == 0 || written >= needed) return L"";
  return std::wstring(buf.data(), written) +
         L"\\Meridian\\recovery\\sysproxy_journal.json";
}

bool ReadFileUtf8Bounded(const std::wstring& path, std::string* out) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ,
                            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > kMaxJournalBytes) {
    CloseHandle(file);
    return false;
  }
  out->assign(static_cast<size_t>(size.QuadPart), '\0');
  DWORD total_read = 0;
  const DWORD to_read = static_cast<DWORD>(size.QuadPart);
  while (total_read < to_read) {
    DWORD chunk = 0;
    if (!ReadFile(file, out->data() + total_read, to_read - total_read, &chunk,
                  nullptr) ||
        chunk == 0) {
      CloseHandle(file);
      return false;
    }
    total_read += chunk;
  }
  CloseHandle(file);
  return true;
}

// Fast synchronous C++ WinINet fallback executed ONLY if Dart's async
// sessionEnding restore does not finish within the WM_ENDSESSION wait budget.
// Strictly verifies live WinINet matches the journal's applied endpoint so it
// never overwrites another proxy client's configuration.
void TryFallbackRestoreWinInetFromJournal() {
  const std::wstring journal_path = GetSysProxyJournalPath();
  if (journal_path.empty()) return;

  std::string json;
  if (!ReadFileUtf8Bounded(journal_path, &json)) return;

  JournalRecord record{};
  if (!ParseJournalJson(json, &record)) return;
  if (!record.original.read_succeeded) return;

  INTERNET_PER_CONN_OPTIONW query_opts[3]{};
  query_opts[0].dwOption = INTERNET_PER_CONN_FLAGS;
  query_opts[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  query_opts[2].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;

  INTERNET_PER_CONN_OPTION_LISTW query_list{};
  DWORD list_size = sizeof(query_list);
  query_list.dwSize = sizeof(query_list);
  query_list.pszConnection = nullptr;
  query_list.dwOptionCount = 3;
  query_list.dwOptionError = 0;
  query_list.pOptions = query_opts;

  const BOOL queried =
      InternetQueryOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION,
                           &query_list, &list_size);
  DWORD live_flags = 0;
  std::wstring live_server;
  std::wstring live_pac;
  if (queried) {
    live_flags = query_opts[0].Value.dwValue;
    if (query_opts[1].Value.pszValue) {
      live_server.assign(query_opts[1].Value.pszValue);
      GlobalFree(query_opts[1].Value.pszValue);
    }
    if (query_opts[2].Value.pszValue) {
      live_pac.assign(query_opts[2].Value.pszValue);
      GlobalFree(query_opts[2].Value.pszValue);
    }
  } else {
    // Avoid relying on the non-const buffer after InternetQueryOptionW fails.
    if (query_opts[1].Value.pszValue) {
      GlobalFree(query_opts[1].Value.pszValue);
    }
    if (query_opts[2].Value.pszValue) {
      GlobalFree(query_opts[2].Value.pszValue);
    }
    return;
  }

  bool still_owned = false;
  if (record.applied_mode == "manual") {
    still_owned = (live_flags & PROXY_TYPE_PROXY) != 0 &&
                  MatchesLocalAppliedManualProxy(live_server,
                                                 record.applied_port);
  } else if (record.applied_mode == "pac") {
    const std::wstring expected_pac =
        TrimWide(Utf8ToWide(record.applied_pac_url));
    const std::wstring actual_pac = TrimWide(live_pac);
    still_owned = (live_flags & PROXY_TYPE_AUTO_PROXY_URL) != 0 &&
                  !expected_pac.empty() &&
                  _wcsicmp(actual_pac.c_str(), expected_pac.c_str()) == 0;
  }
  if (!still_owned) return;

  std::wstring orig_server = Utf8ToWide(record.original.proxy_server);
  std::wstring orig_override = Utf8ToWide(record.original.proxy_override);
  std::wstring orig_pac = Utf8ToWide(record.original.auto_config_url);

  INTERNET_PER_CONN_OPTIONW set_opts[4]{};
  set_opts[0].dwOption = INTERNET_PER_CONN_FLAGS;
  set_opts[0].Value.dwValue = record.original.flags;
  set_opts[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  set_opts[1].Value.pszValue = const_cast<wchar_t*>(orig_server.c_str());
  set_opts[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  set_opts[2].Value.pszValue = const_cast<wchar_t*>(orig_override.c_str());
  set_opts[3].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;
  set_opts[3].Value.pszValue = const_cast<wchar_t*>(orig_pac.c_str());

  INTERNET_PER_CONN_OPTION_LISTW set_list{};
  set_list.dwSize = sizeof(set_list);
  set_list.pszConnection = nullptr;
  set_list.dwOptionCount = 4;
  set_list.dwOptionError = 0;
  set_list.pOptions = set_opts;

  if (InternetSetOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION,
                         &set_list, sizeof(set_list))) {
    InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0);
    InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0);
    DeleteFileW(journal_path.c_str());
  }
}

class SessionEndingResult
    : public flutter::MethodResult<flutter::EncodableValue> {
 public:
  SessionEndingResult(std::shared_ptr<std::atomic<bool>> done,
                      std::shared_ptr<std::atomic<bool>> succeeded)
      : done_(std::move(done)), succeeded_(std::move(succeeded)) {}

 protected:
  void SuccessInternal(const flutter::EncodableValue* result) override {
    succeeded_->store(true, std::memory_order_release);
    done_->store(true, std::memory_order_release);
  }
  void ErrorInternal(const std::string& error_code,
                     const std::string& error_message,
                     const flutter::EncodableValue* error_details) override {
    done_->store(true, std::memory_order_release);
  }
  void NotImplementedInternal() override {
    done_->store(true, std::memory_order_release);
  }

 private:
  std::shared_ptr<std::atomic<bool>> done_;
  std::shared_ptr<std::atomic<bool>> succeeded_;
};
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool is_autostart)
    : project_(project), is_autostart_(is_autostart) {}

FlutterWindow::~FlutterWindow() {
  DestroyTrayIcon();
}

void FlutterWindow::CancelAutostartShowTimer() {
  if (!autostart_timer_active_) return;
  HWND hwnd = GetHandle();
  if (hwnd) {
    KillTimer(hwnd, kAutostartShowTimerId);
  }
  autostart_timer_active_ = false;
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  HWND hwnd = GetHandle();
  wm_show_window_ = RegisterWindowMessageW(kShowWindowMessageName);
  if (wm_show_window_ != 0 && hwnd) {
    ChangeWindowMessageFilterEx(hwnd, wm_show_window_, MSGFLT_ALLOW, nullptr);
  }
  taskbar_created_msg_ = RegisterWindowMessageW(kTaskbarCreatedMessageName);
  if (taskbar_created_msg_ != 0 && hwnd) {
    // Allow TaskbarCreated from Medium-IL explorer.exe even when elevated.
    ChangeWindowMessageFilterEx(hwnd, taskbar_created_msg_, MSGFLT_ALLOW,
                                nullptr);
  }
  if (hwnd && WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION)) {
    wts_registered_ = true;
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

  if (is_autostart_) {
    // Wait briefly for Dart to load persisted minimized/tray prefs; guarantee
    // the window is never stranded hidden if Dart does not confirm.
    if (hwnd && SetTimer(hwnd, kAutostartShowTimerId, kAutostartFailsafeMs,
                         nullptr) != 0) {
      autostart_timer_active_ = true;
    } else {
      flutter_controller_->engine()->SetNextFrameCallback([&]() {
        initial_show_decided_ = true;
        this->Show();
      });
    }
  } else {
    flutter_controller_->engine()->SetNextFrameCallback([&]() {
      initial_show_decided_ = true;
      this->Show();
    });
  }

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
        if (method == "isAutostart") {
          result->Success(flutter::EncodableValue(is_autostart_));
          return;
        }
        if (method == "getLaunchArgs") {
          flutter::EncodableMap res;
          res[flutter::EncodableValue("isAutostart")] =
              flutter::EncodableValue(is_autostart_);
          result->Success(flutter::EncodableValue(std::move(res)));
          return;
        }
        if (method == "confirmStartHidden") {
          if (tray_created_) {
            initial_show_decided_ = true;
            CancelAutostartShowTimer();
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Success(flutter::EncodableValue(false));
          }
          return;
        }
        if (method == "setDarkTitleBar") {
          std::optional<bool> dark_override = std::nullopt;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            dark_override = LookupOptionalBool(*map, "dark");
          }
          SetDarkTitleBar(dark_override);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "initTray") {
          InitTrayIcon();
          result->Success(flutter::EncodableValue(tray_created_));
          return;
        }
        if (method == "updateTray") {
          std::optional<bool> requested_close_to_tray = std::nullopt;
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
            requested_close_to_tray = LookupOptionalBool(*map, "closeToTray");

            auto labels_it = map->find(flutter::EncodableValue("menuLabels"));
            if (labels_it != map->end()) {
              if (const auto* labels =
                      std::get_if<flutter::EncodableMap>(&labels_it->second)) {
                const std::string show_lbl =
                    LookupString(*labels, "showWindow", "");
                if (!show_lbl.empty()) tray_label_show_ = Utf8ToWide(show_lbl);
                const std::string rule_lbl =
                    LookupString(*labels, "modeRule", "");
                if (!rule_lbl.empty()) {
                  tray_label_mode_rule_ = Utf8ToWide(rule_lbl);
                }
                const std::string global_lbl =
                    LookupString(*labels, "modeGlobal", "");
                if (!global_lbl.empty()) {
                  tray_label_mode_global_ = Utf8ToWide(global_lbl);
                }
                const std::string direct_lbl =
                    LookupString(*labels, "modeDirect", "");
                if (!direct_lbl.empty()) {
                  tray_label_mode_direct_ = Utf8ToWide(direct_lbl);
                }
                const std::string sys_lbl =
                    LookupString(*labels, "toggleSysProxy", "");
                if (!sys_lbl.empty()) {
                  tray_label_sysproxy_ = Utf8ToWide(sys_lbl);
                }
                const std::string tun_lbl =
                    LookupString(*labels, "toggleTun", "");
                if (!tun_lbl.empty()) tray_label_tun_ = Utf8ToWide(tun_lbl);
                const std::string env_lbl =
                    LookupString(*labels, "copyEnv", "");
                if (!env_lbl.empty()) {
                  tray_label_copy_env_ = Utf8ToWide(env_lbl);
                }
                const std::string quit_lbl = LookupString(*labels, "quit", "");
                if (!quit_lbl.empty()) tray_label_quit_ = Utf8ToWide(quit_lbl);
              }
            }
          }
          if (tray_enabled_) {
            if (!tray_created_) {
              InitTrayIcon();
            } else {
              UpdateTrayIcon();
            }
          }
          // Compute close_to_tray_ AFTER InitTrayIcon() so the first
          // updateTray call does not incorrectly force close_to_tray_ = false.
          if (requested_close_to_tray.has_value()) {
            close_to_tray_ = requested_close_to_tray.value() && tray_created_;
          } else {
            close_to_tray_ = close_to_tray_ && tray_created_;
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
          initial_show_decided_ = true;
          CancelAutostartShowTimer();
          ShowWindow(GetHandle(), SW_HIDE);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "showWindow") {
          initial_show_decided_ = true;
          CancelAutostartShowTimer();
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
          CancelAutostartShowTimer();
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
  HICON loaded = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(iconRes), IMAGE_ICON,
      GetTrayIconDim(hwnd, SM_CXSMICON), GetTrayIconDim(hwnd, SM_CYSMICON), 0));
  const bool owns_icon = (loaded != nullptr);
  nid.hIcon = loaded ? loaded : LoadIconW(nullptr, IDI_APPLICATION);
  wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);

  tray_created_ = Shell_NotifyIconW(NIM_ADD, &nid) == TRUE;
  if (owns_icon) {
    DestroyIcon(loaded);
  }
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
      GetTrayIconDim(hwnd, SM_CXSMICON), GetTrayIconDim(hwnd, SM_CYSMICON), 0));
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
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
  }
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

  AppendMenuW(menu, MF_STRING, kCmdShowWindow, tray_label_show_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  UINT ruleFlags = MF_STRING | (tray_mode_ == "rule" ? MF_CHECKED : 0);
  UINT globalFlags = MF_STRING | (tray_mode_ == "global" ? MF_CHECKED : 0);
  UINT directFlags = MF_STRING | (tray_mode_ == "direct" ? MF_CHECKED : 0);
  AppendMenuW(menu, ruleFlags, kCmdModeRule, tray_label_mode_rule_.c_str());
  AppendMenuW(menu, globalFlags, kCmdModeGlobal,
              tray_label_mode_global_.c_str());
  AppendMenuW(menu, directFlags, kCmdModeDirect,
              tray_label_mode_direct_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  UINT sysFlags = MF_STRING | (tray_sysproxy_enabled_ ? MF_CHECKED : 0);
  UINT tunFlags = MF_STRING | (tray_tun_enabled_ ? MF_CHECKED : 0);
  AppendMenuW(menu, sysFlags, kCmdToggleSysProxy, tray_label_sysproxy_.c_str());
  AppendMenuW(menu, tunFlags, kCmdToggleTun, tray_label_tun_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

  AppendMenuW(menu, MF_STRING, kCmdCopyEnv, tray_label_copy_env_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdQuit, tray_label_quit_.c_str());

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
  CancelAutostartShowTimer();
  if (wts_registered_) {
    HWND hwnd = GetHandle();
    if (hwnd) {
      WTSUnRegisterSessionNotification(hwnd);
    }
    wts_registered_ = false;
  }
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

  if (wm_show_window_ != 0 && message == wm_show_window_) {
    initial_show_decided_ = true;
    CancelAutostartShowTimer();
    ShowAndFocusWindow();
    return 0;
  }

  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_ &&
      tray_enabled_) {
    tray_created_ = false;
    InitTrayIcon();
    return 0;
  }

  switch (message) {
    case kTrayIconMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        ShowAndFocusWindow();
      } else if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
      }
      return 0;
    case WM_TIMER:
      if (wparam == kAutostartShowTimerId) {
        CancelAutostartShowTimer();
        if (!initial_show_decided_) {
          initial_show_decided_ = true;
          this->Show();
        }
        return 0;
      }
      break;
    case WM_CLOSE:
      if (close_policy_ == "tray" && close_to_tray_ && tray_created_ &&
          !quitting_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      if (close_policy_ == "ask" && !quitting_ && desktop_channel_) {
        // Restore minimized windows before showing the close confirmation dialog.
        ShowAndFocusWindow();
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
      // Defer destructive teardown until WM_ENDSESSION confirms session end.
      return TRUE;
    case WM_ENDSESSION:
      if (wparam != 0 && !session_ending_handled_) {
        session_ending_handled_ = true;
        const bool block_reason_set =
            ShutdownBlockReasonCreate(hwnd, L"正在恢复系统代理与网络设置…") ==
            TRUE;

        bool dart_completed = false;
        if (desktop_channel_) {
          auto done = std::make_shared<std::atomic<bool>>(false);
          auto succeeded = std::make_shared<std::atomic<bool>>(false);
          desktop_channel_->InvokeMethod(
              "sessionEnding", nullptr,
              std::make_unique<SessionEndingResult>(done, succeeded));

          const ULONGLONG deadline =
              GetTickCount64() + kSessionEndingWaitBudgetMs;
          bool saw_quit = false;
          int quit_code = 0;
          while (!done->load(std::memory_order_acquire) && !saw_quit) {
            const ULONGLONG now = GetTickCount64();
            if (now >= deadline) {
              break;
            }
            const DWORD remaining = static_cast<DWORD>(deadline - now);
            const DWORD wait_res = MsgWaitForMultipleObjects(
                0, nullptr, FALSE, std::min<DWORD>(remaining, 50), QS_ALLINPUT);
            MSG msg{};
            while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
              if (msg.message == WM_QUIT) {
                saw_quit = true;
                quit_code = static_cast<int>(msg.wParam);
                break;
              }
              TranslateMessage(&msg);
              DispatchMessageW(&msg);
            }
            if (wait_res == WAIT_FAILED) {
              break;
            }
          }
          if (saw_quit) {
            PostQuitMessage(quit_code);
          }
          dart_completed = succeeded->load(std::memory_order_acquire);
        }

        if (!dart_completed) {
          TryFallbackRestoreWinInetFromJournal();
        }

        if (block_reason_set && IsWindow(hwnd)) {
          ShutdownBlockReasonDestroy(hwnd);
        }
        DestroyTrayIcon();
        if ((lparam & ENDSESSION_CLOSEAPP) != 0 && IsWindow(hwnd)) {
          quitting_ = true;
          DestroyWindow(hwnd);
        }
      }
      return 0;
    case WM_POWERBROADCAST:
      if (desktop_channel_) {
        if (wparam == PBT_APMSUSPEND) {
          desktop_channel_->InvokeMethod("powerSuspend", nullptr);
        } else if (wparam == PBT_APMRESUMEAUTOMATIC ||
                   wparam == PBT_APMRESUMESUSPEND) {
          desktop_channel_->InvokeMethod("powerResume", nullptr);
        }
      }
      return TRUE;
    case WM_WTSSESSION_CHANGE:
      if (desktop_channel_) {
        if (wparam == WTS_SESSION_LOCK) {
          desktop_channel_->InvokeMethod("sessionLock", nullptr);
        } else if (wparam == WTS_SESSION_UNLOCK) {
          desktop_channel_->InvokeMethod("sessionUnlock", nullptr);
        }
      }
      return 0;
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
