import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Pure dart:ffi Windows Named Pipe server speaking FlClash v0.9.5's exact
/// 4-byte little-endian length-prefixed JSON IPC frame protocol with
/// the locked `FlClashCore.exe` (`Mihomo v1.19.34`).
///
/// Security & performance invariants:
/// - `FILE_FLAG_FIRST_PIPE_INSTANCE` prevents pipe squatting by other processes;
/// - Explicit DACL grants `GA` strictly to the current user SID (plus `SYSTEM`
///   and `Administrators` and High mandatory label `S:(ML;;NW;;;HI)` when elevated);
/// - `setExpectedClientPid(pid)` rejects unexpected clients via `DisconnectNamedPipe`;
/// - Non-blocking incremental outgoing writes never stall `_PipeCloseCommand`;
/// - Adaptive polling backoff (4ms active -> 16ms -> 50ms idle) avoids idle wakeups;
/// - `isLeaf: true` Win32 bindings keep `GetLastError()` on the same thread without
///   intervening Dart runtime calls.
class Win32NamedPipeServer {
  Win32NamedPipeServer(this.pipeName);

  final String pipeName;

  Isolate? _isolate;
  ReceivePort? _eventPort;
  SendPort? _commandPort;
  StreamSubscription<dynamic>? _eventSub;

  final StreamController<Uint8List> _frames =
      StreamController<Uint8List>.broadcast();
  final StreamController<void> _connected = StreamController<void>.broadcast();
  final StreamController<String?> _disconnected =
      StreamController<String?>.broadcast();

  Completer<void>? _readyCompleter;
  Completer<void>? _connectCompleter;
  int? _expectedClientPid;
  bool _isConnected = false;
  bool _closed = false;

  bool get isConnected => _isConnected;
  Stream<Uint8List> get frames => _frames.stream;
  Stream<void> get onConnected => _connected.stream;
  Stream<String?> get onDisconnected => _disconnected.stream;

  /// Restricts pipe connections strictly to the spawned core process PID.
  /// If a client is already connected with a different PID, the pipe isolate
  /// immediately disconnects it.
  void setExpectedClientPid(int pid) {
    if (pid <= 0) return;
    _expectedClientPid = pid;
    _commandPort?.send(_PipeSetExpectedPidCommand(pid));
  }

  Future<void> open() async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Win32NamedPipeServer is Windows-only');
    }
    if (_closed) {
      throw StateError('Named pipe server is closed');
    }
    if (_isolate != null) return;

    _readyCompleter = Completer<void>();
    _connectCompleter = Completer<void>();
    _eventPort = ReceivePort();
    _eventSub = _eventPort!.listen(_handleIsolateEvent);

    _isolate = await Isolate.spawn(
      _pipeIsolateMain,
      _PipeIsolateInit(
        pipeName: pipeName,
        eventPort: _eventPort!.sendPort,
        expectedClientPid: _expectedClientPid,
      ),
      debugName: 'flclash_pipe_server',
    );

    await _readyCompleter!.future.timeout(const Duration(seconds: 5));
  }

  Future<void> waitUntilConnected({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_isConnected) return;
    if (_connectCompleter == null) {
      throw StateError('Named pipe server is not open');
    }
    await _connectCompleter!.future.timeout(timeout);
  }

  void sendFrame(Uint8List jsonPayload) {
    if (_closed) {
      throw StateError('Named pipe server is closed');
    }
    final port = _commandPort;
    if (port == null) {
      throw StateError('Named pipe server is not ready');
    }
    port.send(_PipeSendCommand(TransferableTypedData.fromList([jsonPayload])));
  }

  void _handleIsolateEvent(dynamic message) {
    if (message is _PipeReadyEvent) {
      _commandPort = message.commandPort;
      final expected = _expectedClientPid;
      if (expected != null && expected > 0) {
        _commandPort!.send(_PipeSetExpectedPidCommand(expected));
      }
      if (_readyCompleter?.isCompleted == false) {
        _readyCompleter!.complete();
      }
      return;
    }
    if (message is _PipeErrorEvent) {
      if (_readyCompleter?.isCompleted == false) {
        _readyCompleter!.completeError(StateError(message.message));
      }
      if (_connectCompleter?.isCompleted == false) {
        _connectCompleter!.completeError(StateError(message.message));
      }
      if (!_disconnected.isClosed) {
        _disconnected.add(message.message);
      }
      return;
    }
    if (message is _PipeConnectedEvent) {
      _isConnected = true;
      if (_connectCompleter?.isCompleted == false) {
        _connectCompleter!.complete();
      }
      if (!_connected.isClosed) _connected.add(null);
      return;
    }
    if (message is _PipeFrameEvent) {
      if (!_frames.isClosed) {
        _frames.add(message.data.materialize().asUint8List());
      }
      return;
    }
    if (message is _PipeDisconnectedEvent) {
      _isConnected = false;
      if (_connectCompleter?.isCompleted == false) {
        _connectCompleter!.completeError(
          StateError(message.reason ?? 'Pipe disconnected before connect'),
        );
      }
      if (!_disconnected.isClosed) {
        _disconnected.add(message.reason);
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _isConnected = false;
    final port = _commandPort;
    if (port != null) {
      final ack = ReceivePort();
      port.send(_PipeCloseCommand(ack.sendPort));
      try {
        await ack.first.timeout(const Duration(milliseconds: 500));
      } catch (_) {}
      ack.close();
    }
    await _eventSub?.cancel();
    _eventPort?.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _commandPort = null;
    if (!_frames.isClosed) await _frames.close();
    if (!_connected.isClosed) await _connected.close();
    if (!_disconnected.isClosed) await _disconnected.close();
  }
}

// ---------------------------------------------------------------------------
// Isolate messages
// ---------------------------------------------------------------------------

final class _PipeIsolateInit {
  const _PipeIsolateInit({
    required this.pipeName,
    required this.eventPort,
    this.expectedClientPid,
  });
  final String pipeName;
  final SendPort eventPort;
  final int? expectedClientPid;
}

final class _PipeReadyEvent {
  const _PipeReadyEvent(this.commandPort);
  final SendPort commandPort;
}

final class _PipeConnectedEvent {
  const _PipeConnectedEvent();
}

final class _PipeFrameEvent {
  const _PipeFrameEvent(this.data);
  final TransferableTypedData data;
}

final class _PipeDisconnectedEvent {
  const _PipeDisconnectedEvent(this.reason);
  final String? reason;
}

final class _PipeErrorEvent {
  const _PipeErrorEvent(this.message);
  final String message;
}

final class _PipeSendCommand {
  const _PipeSendCommand(this.data);
  final TransferableTypedData data;
}

final class _PipeSetExpectedPidCommand {
  const _PipeSetExpectedPidCommand(this.pid);
  final int pid;
}

final class _PipeCloseCommand {
  const _PipeCloseCommand(this.ackPort);
  final SendPort ackPort;
}

// ---------------------------------------------------------------------------
// Win32 structs & bindings
// ---------------------------------------------------------------------------

final class _SecurityAttributes extends Struct {
  @Uint32()
  external int nLength;
  @Uint32()
  // ignore: unused_field
  external int _padding;
  external Pointer<Void> lpSecurityDescriptor;
  @Int32()
  external int bInheritHandle;
}

const int _pipeAccessDuplex = 0x00000003;
const int _fileFlagFirstPipeInstance = 0x00080000;
const int _pipeTypeByte = 0x00000000;
const int _pipeReadmodeByte = 0x00000000;
const int _pipeNowait = 0x00000001;
const int _pipeRejectRemoteClients = 0x00000008;
const int _invalidHandleValue = -1;

const int _tokenQuery = 0x0008;
const int _tokenUserClass = 1;
const int _tokenElevationClass = 20;
const int _sddlRevision1 = 1;

const int _errBrokenPipe = 109;
const int _errNoData = 232;
const int _errPipeConnected = 535;
const int _maxIpcFrameSize = 64 * 1024 * 1024;
const int _writeStallTimeoutMs = 10000;

typedef _CreateNamedPipeWNative = IntPtr Function(
  Pointer<Utf16> lpName,
  Uint32 dwOpenMode,
  Uint32 dwPipeMode,
  Uint32 nMaxInstances,
  Uint32 nOutBufferSize,
  Uint32 nInBufferSize,
  Uint32 nDefaultTimeOut,
  Pointer<_SecurityAttributes> lpSecurityAttributes,
);
typedef _CreateNamedPipeWDart = int Function(
  Pointer<Utf16> lpName,
  int dwOpenMode,
  int dwPipeMode,
  int nMaxInstances,
  int nOutBufferSize,
  int nInBufferSize,
  int nDefaultTimeOut,
  Pointer<_SecurityAttributes> lpSecurityAttributes,
);

typedef _ConnectNamedPipeNative = Int32 Function(
  IntPtr hNamedPipe,
  Pointer<Void> lpOverlapped,
);
typedef _ConnectNamedPipeDart = int Function(
  int hNamedPipe,
  Pointer<Void> lpOverlapped,
);

typedef _PeekNamedPipeNative = Int32 Function(
  IntPtr hNamedPipe,
  Pointer<Void> lpBuffer,
  Uint32 nBufferSize,
  Pointer<Uint32> lpBytesRead,
  Pointer<Uint32> lpTotalBytesAvail,
  Pointer<Uint32> lpBytesLeftThisMessage,
);
typedef _PeekNamedPipeDart = int Function(
  int hNamedPipe,
  Pointer<Void> lpBuffer,
  int nBufferSize,
  Pointer<Uint32> lpBytesRead,
  Pointer<Uint32> lpTotalBytesAvail,
  Pointer<Uint32> lpBytesLeftThisMessage,
);

typedef _ReadFileNative = Int32 Function(
  IntPtr hFile,
  Pointer<Uint8> lpBuffer,
  Uint32 nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);
typedef _ReadFileDart = int Function(
  int hFile,
  Pointer<Uint8> lpBuffer,
  int nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);

typedef _WriteFileNative = Int32 Function(
  IntPtr hFile,
  Pointer<Uint8> lpBuffer,
  Uint32 nNumberOfBytesToWrite,
  Pointer<Uint32> lpNumberOfBytesWritten,
  Pointer<Void> lpOverlapped,
);
typedef _WriteFileDart = int Function(
  int hFile,
  Pointer<Uint8> lpBuffer,
  int nNumberOfBytesToWrite,
  Pointer<Uint32> lpNumberOfBytesWritten,
  Pointer<Void> lpOverlapped,
);

typedef _GetNamedPipeClientProcessIdNative = Int32 Function(
  IntPtr pipe,
  Pointer<Uint32> clientProcessId,
);
typedef _GetNamedPipeClientProcessIdDart = int Function(
  int pipe,
  Pointer<Uint32> clientProcessId,
);

typedef _DisconnectNamedPipeNative = Int32 Function(IntPtr hNamedPipe);
typedef _DisconnectNamedPipeDart = int Function(int hNamedPipe);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

typedef _GetCurrentProcessNative = IntPtr Function();
typedef _GetCurrentProcessDart = int Function();

typedef _OpenProcessTokenNative = Int32 Function(
  IntPtr processHandle,
  Uint32 desiredAccess,
  Pointer<IntPtr> tokenHandle,
);
typedef _OpenProcessTokenDart = int Function(
  int processHandle,
  int desiredAccess,
  Pointer<IntPtr> tokenHandle,
);

typedef _GetTokenInformationNative = Int32 Function(
  IntPtr tokenHandle,
  Uint32 tokenInformationClass,
  Pointer<Void> tokenInformation,
  Uint32 tokenInformationLength,
  Pointer<Uint32> returnLength,
);
typedef _GetTokenInformationDart = int Function(
  int tokenHandle,
  int tokenInformationClass,
  Pointer<Void> tokenInformation,
  int tokenInformationLength,
  Pointer<Uint32> returnLength,
);

typedef _ConvertSidToStringSidWNative = Int32 Function(
  Pointer<Void> sid,
  Pointer<Pointer<Utf16>> stringSid,
);
typedef _ConvertSidToStringSidWDart = int Function(
  Pointer<Void> sid,
  Pointer<Pointer<Utf16>> stringSid,
);

typedef _ConvertSddlToSdWNative = Int32 Function(
  Pointer<Utf16> stringSecurityDescriptor,
  Uint32 stringSdRevision,
  Pointer<Pointer<Void>> securityDescriptor,
  Pointer<Uint32> securityDescriptorSize,
);
typedef _ConvertSddlToSdWDart = int Function(
  Pointer<Utf16> stringSecurityDescriptor,
  int stringSdRevision,
  Pointer<Pointer<Void>> securityDescriptor,
  Pointer<Uint32> securityDescriptorSize,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

/// Builds a restrictive security descriptor granting GA exclusively to the
/// current user SID, plus SYSTEM, Administrators, and High integrity label
/// when running elevated. Returns `nullptr` on failure (fail closed).
Pointer<Void> _buildCurrentUserPipeSd(
  DynamicLibrary k32,
  DynamicLibrary advapi32,
) {
  final getCurrentProcess =
      k32.lookupFunction<_GetCurrentProcessNative, _GetCurrentProcessDart>(
        'GetCurrentProcess',
      );
  final closeHandle =
      k32.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  final localFree =
      k32.lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');
  final openProcessToken = advapi32
      .lookupFunction<_OpenProcessTokenNative, _OpenProcessTokenDart>(
        'OpenProcessToken',
      );
  final getTokenInformation = advapi32
      .lookupFunction<_GetTokenInformationNative, _GetTokenInformationDart>(
        'GetTokenInformation',
      );
  final convertSidToStringSidW = advapi32.lookupFunction<
    _ConvertSidToStringSidWNative,
    _ConvertSidToStringSidWDart
  >('ConvertSidToStringSidW');
  final convertSddlToSdW = advapi32
      .lookupFunction<_ConvertSddlToSdWNative, _ConvertSddlToSdWDart>(
        'ConvertStringSecurityDescriptorToSecurityDescriptorW',
      );

  final tokenPtr = calloc<IntPtr>();
  final retLenPtr = calloc<Uint32>();
  final elevPtr = calloc<Uint32>();
  final sidStrPtr = calloc<Pointer<Utf16>>();
  final sdOutPtr = calloc<Pointer<Void>>();
  Pointer<Uint8> tokenUserBuf = nullptr;
  Pointer<Utf16> sddlPtr = nullptr;

  try {
    if (openProcessToken(getCurrentProcess(), _tokenQuery, tokenPtr) == 0 ||
        tokenPtr.value == 0) {
      return nullptr;
    }
    final token = tokenPtr.value;
    try {
      // Query required buffer size for TokenUser.
      retLenPtr.value = 0;
      getTokenInformation(token, _tokenUserClass, nullptr, 0, retLenPtr);
      final needed = retLenPtr.value;
      if (needed <= 0) return nullptr;

      tokenUserBuf = calloc<Uint8>(needed);
      if (getTokenInformation(
            token,
            _tokenUserClass,
            tokenUserBuf.cast<Void>(),
            needed,
            retLenPtr,
          ) ==
          0) {
        return nullptr;
      }

      // First field of TOKEN_USER is PSID (8 bytes on x64).
      final userSidAddr = Pointer<IntPtr>.fromAddress(tokenUserBuf.address).value;
      if (userSidAddr == 0) return nullptr;
      final userSid = Pointer<Void>.fromAddress(userSidAddr);

      sidStrPtr.value = nullptr;
      if (convertSidToStringSidW(userSid, sidStrPtr) == 0 ||
          sidStrPtr.value == nullptr) {
        return nullptr;
      }
      final String userSidStr;
      try {
        userSidStr = sidStrPtr.value.toDartString();
      } finally {
        localFree(sidStrPtr.value.cast<Void>());
      }

      // Check whether the current token is elevated.
      var isElevated = false;
      elevPtr.value = 0;
      retLenPtr.value = 0;
      if (getTokenInformation(
            token,
            _tokenElevationClass,
            elevPtr.cast<Void>(),
            sizeOf<Uint32>(),
            retLenPtr,
          ) !=
          0) {
        isElevated = elevPtr.value != 0;
      }

      final sddl = isElevated
          ? 'D:P(A;;GA;;;$userSidStr)(A;;GA;;;SY)(A;;GA;;;BA)S:(ML;;NW;;;HI)'
          : 'D:P(A;;GA;;;$userSidStr)';
      sddlPtr = sddl.toNativeUtf16();
      sdOutPtr.value = nullptr;
      if (convertSddlToSdW(sddlPtr, _sddlRevision1, sdOutPtr, nullptr) == 0 ||
          sdOutPtr.value == nullptr) {
        return nullptr;
      }
      return sdOutPtr.value;
    } finally {
      closeHandle(token);
    }
  } finally {
    if (sddlPtr != nullptr) calloc.free(sddlPtr);
    if (tokenUserBuf != nullptr) calloc.free(tokenUserBuf);
    calloc.free(tokenPtr);
    calloc.free(retLenPtr);
    calloc.free(elevPtr);
    calloc.free(sidStrPtr);
    calloc.free(sdOutPtr);
  }
}

void _pipeIsolateMain(_PipeIsolateInit init) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final advapi32 = DynamicLibrary.open('advapi32.dll');
  final createNamedPipeW =
      k32.lookupFunction<_CreateNamedPipeWNative, _CreateNamedPipeWDart>(
        'CreateNamedPipeW',
      );
  final connectNamedPipe =
      k32.lookupFunction<_ConnectNamedPipeNative, _ConnectNamedPipeDart>(
        'ConnectNamedPipe',
        isLeaf: true,
      );
  final peekNamedPipe =
      k32.lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
        'PeekNamedPipe',
        isLeaf: true,
      );
  final readFile = k32.lookupFunction<_ReadFileNative, _ReadFileDart>(
    'ReadFile',
    isLeaf: true,
  );
  final writeFile = k32.lookupFunction<_WriteFileNative, _WriteFileDart>(
    'WriteFile',
    isLeaf: true,
  );
  final getNamedPipeClientProcessId = k32.lookupFunction<
    _GetNamedPipeClientProcessIdNative,
    _GetNamedPipeClientProcessIdDart
  >('GetNamedPipeClientProcessId', isLeaf: true);
  final disconnectNamedPipe = k32.lookupFunction<
    _DisconnectNamedPipeNative,
    _DisconnectNamedPipeDart
  >('DisconnectNamedPipe', isLeaf: true);
  final closeHandle =
      k32.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  final getLastError = k32.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
    'GetLastError',
    isLeaf: true,
  );
  final localFree =
      k32.lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');

  final sdPtr = _buildCurrentUserPipeSd(k32, advapi32);
  if (sdPtr == nullptr) {
    init.eventPort.send(
      _PipeErrorEvent(
        'Failed to construct restrictive DACL for named pipe ${init.pipeName}',
      ),
    );
    return;
  }

  final saPtr = calloc<_SecurityAttributes>();
  final namePtr = init.pipeName.toNativeUtf16();
  final int handle;
  final int createErr;
  try {
    saPtr.ref
      ..nLength = sizeOf<_SecurityAttributes>()
      ..lpSecurityDescriptor = sdPtr
      ..bInheritHandle = 0;
    handle = createNamedPipeW(
      namePtr,
      _pipeAccessDuplex | _fileFlagFirstPipeInstance,
      _pipeTypeByte | _pipeReadmodeByte | _pipeNowait | _pipeRejectRemoteClients,
      1,
      1024 * 1024,
      1024 * 1024,
      0,
      saPtr,
    );
    createErr = handle == _invalidHandleValue ? getLastError() : 0;
  } finally {
    calloc.free(namePtr);
    calloc.free(saPtr);
    localFree(sdPtr);
  }

  if (handle == _invalidHandleValue) {
    init.eventPort.send(
      _PipeErrorEvent(
        'CreateNamedPipeW failed (err=$createErr) for ${init.pipeName}',
      ),
    );
    return;
  }

  final commandPort = ReceivePort();
  final bytesAvailPtr = calloc<Uint32>();
  final bytesReadPtr = calloc<Uint32>();
  final bytesWrittenPtr = calloc<Uint32>();
  final clientPidPtr = calloc<Uint32>();
  const readScratchSize = 65536;
  final readScratchPtr = calloc<Uint8>(readScratchSize);

  var connected = false;
  var connectedClientPid = 0;
  int? expectedClientPid = init.expectedClientPid;
  var closed = false;
  final outQueue = <Uint8List>[];
  Pointer<Uint8> outBufPtr = nullptr;
  var outTotal = 0;
  var outOffset = 0;
  final outStallWatch = Stopwatch();

  var inHeader = Uint8List(4);
  var inHeaderPos = 0;
  Uint8List? inBody;
  var inBodyPos = 0;

  var idleTicks = 0;
  Timer? pollTimer;

  void freeOutBuf() {
    if (outBufPtr != nullptr) {
      calloc.free(outBufPtr);
      outBufPtr = nullptr;
    }
    outTotal = 0;
    outOffset = 0;
    outStallWatch.stop();
    outStallWatch.reset();
  }

  void cleanup({String? disconnectReason, bool sendDisconnect = false}) {
    if (closed) return;
    closed = true;
    pollTimer?.cancel();
    pollTimer = null;
    freeOutBuf();
    outQueue.clear();
    if (connected) {
      disconnectNamedPipe(handle);
      connected = false;
      connectedClientPid = 0;
    }
    closeHandle(handle);
    calloc.free(bytesAvailPtr);
    calloc.free(bytesReadPtr);
    calloc.free(bytesWrittenPtr);
    calloc.free(clientPidPtr);
    calloc.free(readScratchPtr);
    commandPort.close();
    if (sendDisconnect) {
      init.eventPort.send(_PipeDisconnectedEvent(disconnectReason));
    }
  }

  /// Returns true if any bytes were written (activity).
  bool flushOutgoing() {
    var madeProgress = false;
    while (connected && !closed) {
      if (outBufPtr == nullptr) {
        if (outQueue.isEmpty) break;
        final payload = outQueue.removeAt(0);
        final frameLen = 4 + payload.length;
        final ptr = calloc<Uint8>(frameLen);
        final view = ptr.asTypedList(frameLen);
        ByteData.sublistView(view, 0, 4).setUint32(0, payload.length, Endian.little);
        view.setRange(4, frameLen, payload);
        outBufPtr = ptr;
        outTotal = frameLen;
        outOffset = 0;
        outStallWatch
          ..reset()
          ..start();
      }

      final remaining = outTotal - outOffset;
      bytesWrittenPtr.value = 0;
      final ok = writeFile(
        handle,
        outBufPtr + outOffset,
        remaining,
        bytesWrittenPtr,
        nullptr,
      );
      final err = ok == 0 ? getLastError() : 0;
      final wrote = bytesWrittenPtr.value;
      if (wrote > 0) {
        outOffset += wrote;
        madeProgress = true;
        outStallWatch
          ..reset()
          ..start();
      }
      if (outOffset >= outTotal) {
        freeOutBuf();
        continue;
      }
      if (ok == 0) {
        if (err == _errBrokenPipe) {
          cleanup(
            disconnectReason: 'Pipe write failed (broken pipe)',
            sendDisconnect: true,
          );
          return madeProgress;
        }
        // Check liveness via PeekNamedPipe; if dead, tear down immediately.
        bytesAvailPtr.value = 0;
        final alive = peekNamedPipe(
          handle,
          nullptr,
          0,
          nullptr,
          bytesAvailPtr,
          nullptr,
        );
        if (alive == 0) {
          final peekErr = getLastError();
          if (peekErr != _errNoData) {
            cleanup(
              disconnectReason: 'Pipe write failed (peer closed, err=$peekErr)',
              sendDisconnect: true,
            );
            return madeProgress;
          }
        }
      }
      if (outStallWatch.elapsedMilliseconds > _writeStallTimeoutMs) {
        cleanup(
          disconnectReason: 'Pipe write stalled beyond ${_writeStallTimeoutMs}ms',
          sendDisconnect: true,
        );
        return madeProgress;
      }
      // Pipe buffer temporarily full: yield to event loop so `_PipeCloseCommand`
      // is handled immediately without any synchronous sleep.
      break;
    }
    return madeProgress;
  }

  /// Returns true if any bytes were read (activity).
  bool drainIncoming() {
    var madeProgress = false;
    while (connected && !closed) {
      bytesAvailPtr.value = 0;
      final peekOk = peekNamedPipe(
        handle,
        nullptr,
        0,
        nullptr,
        bytesAvailPtr,
        nullptr,
      );
      if (peekOk == 0) {
        final err = getLastError();
        if (err == _errNoData) {
          return madeProgress;
        }
        if (err == _errBrokenPipe) {
          cleanup(disconnectReason: 'Core closed IPC pipe', sendDisconnect: true);
        } else {
          cleanup(
            disconnectReason: 'PeekNamedPipe failed (err=$err)',
            sendDisconnect: true,
          );
        }
        return madeProgress;
      }
      final avail = bytesAvailPtr.value;
      if (avail == 0) return madeProgress;

      final body = inBody;
      if (body == null) {
        final need = 4 - inHeaderPos;
        final toRead = avail < need ? avail : need;
        bytesReadPtr.value = 0;
        final ok = readFile(handle, readScratchPtr, toRead, bytesReadPtr, nullptr);
        if (ok == 0) {
          final err = getLastError();
          if (err == _errNoData) return madeProgress;
          // Confirm liveness with PeekNamedPipe before dropping.
          bytesAvailPtr.value = 0;
          if (peekNamedPipe(handle, nullptr, 0, nullptr, bytesAvailPtr, nullptr) != 0) {
            return madeProgress;
          }
          cleanup(
            disconnectReason: 'ReadFile header failed (err=$err)',
            sendDisconnect: true,
          );
          return madeProgress;
        }
        final n = bytesReadPtr.value;
        if (n == 0) return madeProgress;
        madeProgress = true;
        inHeader.setRange(inHeaderPos, inHeaderPos + n, readScratchPtr.asTypedList(n));
        inHeaderPos += n;
        if (inHeaderPos == 4) {
          final frameLen =
              ByteData.sublistView(inHeader).getUint32(0, Endian.little);
          if (frameLen > _maxIpcFrameSize) {
            cleanup(
              disconnectReason: 'Frame exceeds max size: $frameLen',
              sendDisconnect: true,
            );
            return madeProgress;
          }
          inHeaderPos = 0;
          if (frameLen == 0) {
            init.eventPort.send(
              _PipeFrameEvent(TransferableTypedData.fromList([Uint8List(0)])),
            );
          } else {
            inBody = Uint8List(frameLen);
            inBodyPos = 0;
          }
        }
      } else {
        final need = body.length - inBodyPos;
        var toRead = avail < need ? avail : need;
        if (toRead > readScratchSize) toRead = readScratchSize;
        bytesReadPtr.value = 0;
        final ok = readFile(handle, readScratchPtr, toRead, bytesReadPtr, nullptr);
        if (ok == 0) {
          final err = getLastError();
          if (err == _errNoData) return madeProgress;
          bytesAvailPtr.value = 0;
          if (peekNamedPipe(handle, nullptr, 0, nullptr, bytesAvailPtr, nullptr) != 0) {
            return madeProgress;
          }
          cleanup(
            disconnectReason: 'ReadFile body failed (err=$err)',
            sendDisconnect: true,
          );
          return madeProgress;
        }
        final n = bytesReadPtr.value;
        if (n == 0) return madeProgress;
        madeProgress = true;
        body.setRange(inBodyPos, inBodyPos + n, readScratchPtr.asTypedList(n));
        inBodyPos += n;
        if (inBodyPos == body.length) {
          final completed = body;
          inBody = null;
          inBodyPos = 0;
          init.eventPort.send(
            _PipeFrameEvent(TransferableTypedData.fromList([completed])),
          );
        }
      }
    }
    return madeProgress;
  }

  late void Function() schedulePoll;
  void onPollTick() {
    if (closed) return;
    if (!connected) {
      final ok = connectNamedPipe(handle, nullptr);
      final connErr = ok == 0 ? getLastError() : 0;
      clientPidPtr.value = 0;
      final pidOk = getNamedPipeClientProcessId(handle, clientPidPtr) != 0;
      final clientPid = clientPidPtr.value;
      // Strictly require a valid positive client PID; never accept `ok != 0`
      // alone or `clientPid == 0`.
      final hasVerifiedClient =
          pidOk && clientPid > 0 && (ok != 0 || connErr == _errPipeConnected);
      if (hasVerifiedClient) {
        final expected = expectedClientPid;
        if (expected != null && expected > 0 && clientPid != expected) {
          disconnectNamedPipe(handle);
          idleTicks = 0;
          schedulePoll();
          return;
        }
        connected = true;
        connectedClientPid = clientPid;
        idleTicks = 0;
        init.eventPort.send(const _PipeConnectedEvent());
        flushOutgoing();
      } else if (connErr == _errPipeConnected) {
        // Connected without retrievable positive client PID -> reject strictly.
        disconnectNamedPipe(handle);
      }
      schedulePoll();
      return;
    }

    final wrote = flushOutgoing();
    final read = !closed && drainIncoming();
    if (closed) return;
    final hasPendingOut = outBufPtr != nullptr || outQueue.isNotEmpty;
    if (wrote || read || hasPendingOut) {
      idleTicks = 0;
    } else if (idleTicks < 100) {
      idleTicks++;
    }
    schedulePoll();
  }

  Duration currentInterval() {
    if (!connected) return const Duration(milliseconds: 4);
    if (idleTicks < 8) return const Duration(milliseconds: 4);
    if (idleTicks < 28) return const Duration(milliseconds: 16);
    return const Duration(milliseconds: 50);
  }

  schedulePoll = () {
    pollTimer?.cancel();
    if (closed) return;
    pollTimer = Timer(currentInterval(), onPollTick);
  };

  void resetToFastPolling() {
    idleTicks = 0;
    if (!closed) {
      pollTimer?.cancel();
      pollTimer = Timer(const Duration(milliseconds: 4), onPollTick);
    }
  }

  commandPort.listen((message) {
    if (message is _PipeSetExpectedPidCommand) {
      expectedClientPid = message.pid;
      if (connected && connectedClientPid != message.pid) {
        cleanup(
          disconnectReason:
              'Rejected unexpected pipe client PID=$connectedClientPid (expected ${message.pid})',
          sendDisconnect: true,
        );
      }
    } else if (message is _PipeSendCommand) {
      outQueue.add(message.data.materialize().asUint8List());
      idleTicks = 0;
      if (connected && !closed) {
        flushOutgoing();
      }
      if (!closed) {
        resetToFastPolling();
      }
    } else if (message is _PipeCloseCommand) {
      cleanup(sendDisconnect: false);
      message.ackPort.send(true);
    }
  });

  schedulePoll();
  init.eventPort.send(_PipeReadyEvent(commandPort.sendPort));
}
