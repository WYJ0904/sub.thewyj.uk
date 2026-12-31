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
/// Uses `PIPE_NOWAIT` + `PeekNamedPipe` inside a dedicated Dart Isolate so:
/// - UI thread never blocks on pipe I/O;
/// - simultaneous reads and writes never deadlock on a synchronous handle;
/// - `close()` aborts waiting/reading cleanly within a few milliseconds.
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
  bool _isConnected = false;
  bool _closed = false;

  bool get isConnected => _isConnected;
  Stream<Uint8List> get frames => _frames.stream;
  Stream<void> get onConnected => _connected.stream;
  Stream<String?> get onDisconnected => _disconnected.stream;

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
      _PipeIsolateInit(pipeName: pipeName, eventPort: _eventPort!.sendPort),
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
  const _PipeIsolateInit({required this.pipeName, required this.eventPort});
  final String pipeName;
  final SendPort eventPort;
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

final class _PipeCloseCommand {
  const _PipeCloseCommand(this.ackPort);
  final SendPort ackPort;
}

// ---------------------------------------------------------------------------
// Win32 kernel32 bindings
// ---------------------------------------------------------------------------

const int _pipeAccessDuplex = 0x00000003;
const int _pipeTypeByte = 0x00000000;
const int _pipeReadmodeByte = 0x00000000;
const int _pipeNowait = 0x00000001;
const int _pipeRejectRemoteClients = 0x00000008;
const int _invalidHandleValue = -1;

const int _errBrokenPipe = 109;
const int _errNoData = 232;
const int _maxIpcFrameSize = 64 * 1024 * 1024;

typedef _CreateNamedPipeWNative = IntPtr Function(
  Pointer<Utf16> lpName,
  Uint32 dwOpenMode,
  Uint32 dwPipeMode,
  Uint32 nMaxInstances,
  Uint32 nOutBufferSize,
  Uint32 nInBufferSize,
  Uint32 nDefaultTimeOut,
  Pointer<Void> lpSecurityAttributes,
);
typedef _CreateNamedPipeWDart = int Function(
  Pointer<Utf16> lpName,
  int dwOpenMode,
  int dwPipeMode,
  int nMaxInstances,
  int nOutBufferSize,
  int nInBufferSize,
  int nDefaultTimeOut,
  Pointer<Void> lpSecurityAttributes,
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

void _pipeIsolateMain(_PipeIsolateInit init) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final createNamedPipeW =
      k32.lookupFunction<_CreateNamedPipeWNative, _CreateNamedPipeWDart>(
        'CreateNamedPipeW',
      );
  final connectNamedPipe =
      k32.lookupFunction<_ConnectNamedPipeNative, _ConnectNamedPipeDart>(
        'ConnectNamedPipe',
      );
  final peekNamedPipe =
      k32.lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
        'PeekNamedPipe',
      );
  final readFile =
      k32.lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');
  final writeFile =
      k32.lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
  final getNamedPipeClientProcessId = k32.lookupFunction<
    _GetNamedPipeClientProcessIdNative,
    _GetNamedPipeClientProcessIdDart
  >('GetNamedPipeClientProcessId');
  final disconnectNamedPipe = k32.lookupFunction<
    _DisconnectNamedPipeNative,
    _DisconnectNamedPipeDart
  >('DisconnectNamedPipe');
  final closeHandle =
      k32.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  final getLastError =
      k32.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>('GetLastError');

  final namePtr = init.pipeName.toNativeUtf16();
  final handle = createNamedPipeW(
    namePtr,
    _pipeAccessDuplex,
    _pipeTypeByte | _pipeReadmodeByte | _pipeNowait | _pipeRejectRemoteClients,
    1,
    1024 * 1024,
    1024 * 1024,
    0,
    nullptr,
  );
  calloc.free(namePtr);

  if (handle == _invalidHandleValue) {
    init.eventPort.send(
      _PipeErrorEvent(
        'CreateNamedPipeW failed (err=${getLastError()}) for ${init.pipeName}',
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
  var closed = false;
  final outQueue = <Uint8List>[];
  var inHeader = Uint8List(4);
  var inHeaderPos = 0;
  Uint8List? inBody;
  var inBodyPos = 0;

  void cleanup({String? disconnectReason, bool sendDisconnect = false}) {
    if (closed) return;
    closed = true;
    if (connected) {
      disconnectNamedPipe(handle);
      connected = false;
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

  bool writeAll(Uint8List frame) {
    final total = frame.length;
    final ptr = calloc<Uint8>(total);
    try {
      ptr.asTypedList(total).setAll(0, frame);
      var offset = 0;
      var retries = 0;
      while (offset < total && !closed) {
        bytesWrittenPtr.value = 0;
        final ok = writeFile(
          handle,
          ptr + offset,
          total - offset,
          bytesWrittenPtr,
          nullptr,
        );
        final wrote = bytesWrittenPtr.value;
        offset += wrote;
        if (ok == 0) {
          // Avoid relying on GetLastError() across Dart FFI boundaries; check pipe liveness via PeekNamedPipe.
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
            return false;
          }
          retries++;
          if (retries > 4000) return false;
          sleep(const Duration(milliseconds: 1));
          continue;
        }
        retries = 0;
      }
      return true;
    } finally {
      calloc.free(ptr);
    }
  }

  void flushOutgoing() {
    while (connected && !closed && outQueue.isNotEmpty) {
      final payload = outQueue.removeAt(0);
      final frame = Uint8List(4 + payload.length);
      final header = ByteData.sublistView(frame, 0, 4);
      header.setUint32(0, payload.length, Endian.little);
      frame.setRange(4, frame.length, payload);
      if (!writeAll(frame)) {
        cleanup(
          disconnectReason: 'Pipe write failed (broken pipe)',
          sendDisconnect: true,
        );
        return;
      }
    }
  }

  void drainIncoming() {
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
        if (err == _errBrokenPipe || err == _errNoData) {
          cleanup(disconnectReason: 'Core closed IPC pipe', sendDisconnect: true);
        } else {
          cleanup(
            disconnectReason: 'PeekNamedPipe failed (err=$err)',
            sendDisconnect: true,
          );
        }
        return;
      }
      final avail = bytesAvailPtr.value;
      if (avail == 0) return;

      final body = inBody;
      if (body == null) {
        final need = 4 - inHeaderPos;
        final toRead = avail < need ? avail : need;
        bytesReadPtr.value = 0;
        final ok = readFile(handle, readScratchPtr, toRead, bytesReadPtr, nullptr);
        if (ok == 0) {
          final err = getLastError();
          if (err == _errNoData) return;
          cleanup(
            disconnectReason: 'ReadFile header failed (err=$err)',
            sendDisconnect: true,
          );
          return;
        }
        final n = bytesReadPtr.value;
        if (n == 0) return;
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
            return;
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
          if (err == _errNoData) return;
          cleanup(
            disconnectReason: 'ReadFile body failed (err=$err)',
            sendDisconnect: true,
          );
          return;
        }
        final n = bytesReadPtr.value;
        if (n == 0) return;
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
  }

  late Timer pollTimer;
  pollTimer = Timer.periodic(const Duration(milliseconds: 4), (_) {
    if (closed) {
      pollTimer.cancel();
      return;
    }
    if (!connected) {
      // Never rely on GetLastError() across Dart FFI boundaries (runtime can overwrite TEB LastError).
      // ConnectNamedPipe + GetNamedPipeClientProcessId reliably detects connected clients.
      final ok = connectNamedPipe(handle, nullptr);
      clientPidPtr.value = 0;
      final hasClient =
          getNamedPipeClientProcessId(handle, clientPidPtr) != 0 &&
          clientPidPtr.value > 0;
      if (ok != 0 || hasClient) {
        connected = true;
        init.eventPort.send(const _PipeConnectedEvent());
        flushOutgoing();
      }
      return;
    }
    flushOutgoing();
    drainIncoming();
    if (closed) {
      pollTimer.cancel();
    }
  });

  commandPort.listen((message) {
    if (message is _PipeSendCommand) {
      outQueue.add(message.data.materialize().asUint8List());
      if (connected && !closed) {
        flushOutgoing();
      }
    } else if (message is _PipeCloseCommand) {
      pollTimer.cancel();
      cleanup(sendDisconnect: false);
      message.ackPort.send(true);
    }
  });

  init.eventPort.send(_PipeReadyEvent(commandPort.sendPort));
}
