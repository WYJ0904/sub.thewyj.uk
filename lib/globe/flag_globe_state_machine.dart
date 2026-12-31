import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Core runtime status (independent from exit verification state).
/// Task 07 will map real FlClash/Mihomo lifecycle events into this enum.
enum GlobeCoreStatus {
  stopped('未启动'),
  starting('启动中'),
  running('运行中'),
  error('核心异常');

  const GlobeCoreStatus(this.label);
  final String label;
}

/// Exit IP / region verification state.
enum GlobeExitVerificationState {
  idle('未验证'),
  probing('出口检测中'),
  verified('出口已验证'),
  failed('连接失败'),
  timedOut('检测超时'),
  offline('离线'),
  unknownRegion('未知出口');

  const GlobeExitVerificationState(this.label);
  final String label;
}

/// Outbound routing mode reserved for Task 07 real exit-path binding.
enum GlobeOutboundMode {
  rule('规则'),
  global('全局'),
  direct('直连');

  const GlobeOutboundMode(this.label);
  final String label;
}

/// Tunable motion parameters for the 3D flag globe.
@immutable
class GlobeMotionConfig {
  const GlobeMotionConfig({
    this.spinDurationMs = defaultSpinDurationMs,
    this.clickWobbleDegrees = defaultClickWobbleDegrees,
    this.clickWobbleDurationMs = defaultClickWobbleDurationMs,
    this.clickCooldownMs = defaultClickCooldownMs,
    this.reducedMotionDurationMs = defaultReducedMotionDurationMs,
  });

  static const int minSpinDurationMs = 550;
  static const int maxSpinDurationMs = 850;
  static const int defaultSpinDurationMs = 650;

  static const double minClickWobbleDegrees = 0.0;
  static const double maxClickWobbleDegrees = 12.0;
  static const double defaultClickWobbleDegrees = 6.0;

  static const int defaultClickWobbleDurationMs = 240;
  static const int defaultClickCooldownMs = 180;
  static const int defaultReducedMotionDurationMs = 120;

  final int spinDurationMs;
  final double clickWobbleDegrees;
  final int clickWobbleDurationMs;
  final int clickCooldownMs;
  final int reducedMotionDurationMs;

  int get clampedSpinDurationMs =>
      spinDurationMs.clamp(minSpinDurationMs, maxSpinDurationMs);

  double get clampedClickWobbleDegrees =>
      clickWobbleDegrees.clamp(minClickWobbleDegrees, maxClickWobbleDegrees);

  GlobeMotionConfig copyWith({
    int? spinDurationMs,
    double? clickWobbleDegrees,
    int? clickWobbleDurationMs,
    int? clickCooldownMs,
    int? reducedMotionDurationMs,
  }) {
    return GlobeMotionConfig(
      spinDurationMs: spinDurationMs ?? this.spinDurationMs,
      clickWobbleDegrees: clickWobbleDegrees ?? this.clickWobbleDegrees,
      clickWobbleDurationMs:
          clickWobbleDurationMs ?? this.clickWobbleDurationMs,
      clickCooldownMs: clickCooldownMs ?? this.clickCooldownMs,
      reducedMotionDurationMs:
          reducedMotionDurationMs ?? this.reducedMotionDurationMs,
    );
  }
}

/// Verified exit snapshot committed ONLY by the latest active transaction ID.
@immutable
class VerifiedExitSnapshot {
  const VerifiedExitSnapshot({
    required this.regionCode,
    required this.displayIp,
    required this.city,
    required this.isp,
    required this.nodeName,
    required this.groupName,
    required this.outboundMode,
    required this.txId,
    required this.verifiedAt,
    this.isSimulated = true,
  });

  final String regionCode;
  final String displayIp;
  final String city;
  final String isp;
  final String nodeName;
  final String groupName;
  final GlobeOutboundMode outboundMode;
  final int txId;
  final DateTime verifiedAt;
  final bool isSimulated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VerifiedExitSnapshot &&
          other.regionCode == regionCode &&
          other.displayIp == displayIp &&
          other.nodeName == nodeName &&
          other.groupName == groupName &&
          other.outboundMode == outboundMode &&
          other.txId == txId;

  @override
  int get hashCode =>
      Object.hash(regionCode, displayIp, nodeName, groupName, outboundMode, txId);
}

/// Command emitted by the state machine telling the renderer what transition to perform.
@immutable
class GlobeTextureTransition {
  const GlobeTextureTransition({
    required this.seq,
    required this.txId,
    required this.fromCode,
    required this.toCode,
    required this.isSameRegion,
    required this.triggerSpin,
    this.isInstant = false,
  });

  final int seq;
  final int txId;
  final String fromCode;
  final String toCode;
  final bool isSameRegion;
  final bool triggerSpin;
  final bool isInstant;
}

/// Diagnostic trace entry for the independent development debug panel.
@immutable
class GlobeEventTrace {
  const GlobeEventTrace({
    required this.at,
    required this.summary,
    this.accepted = true,
  });

  final DateTime at;
  final String summary;
  final bool accepted;
}

/// Pure deterministic math sample for any point `rawT` in `[0.0, 1.0]`.
@immutable
class GlobeMotionSample {
  const GlobeMotionSample({
    required this.rawT,
    required this.easedT,
    required this.yawRadians,
    required this.tiltRadians,
    required this.swapMix,
  });

  final double rawT;
  final double easedT;
  final double yawRadians;
  final double tiltRadians;
  final double swapMix;

  double get yawDegrees => yawRadians * 180.0 / math.pi;
}

enum InterruptAction {
  /// Safe to replace incoming `toCode` in-place while still on the front/leaving side.
  retargetInPlace,

  /// Already at or past the hidden swap window; finish current spin then spin to next.
  queueAfterCurrent,
}

@immutable
class GlobeInterruptPlan {
  const GlobeInterruptPlan({
    required this.action,
    required this.fromCode,
    required this.toCode,
  });

  final InterruptAction action;
  final String fromCode;
  final String toCode;
}

/// Pure math functions for deterministic unit testing and shader driving.
class GlobeMotionMath {
  GlobeMotionMath._();

  /// Smooth deceleration curve matching tactile physical mass.
  static double easeSpin(double rawT) {
    final t = rawT.clamp(0.0, 1.0);
    // Smooth cubic ease-in-out / slightly crisp launch for physical weight.
    // Approximates cubic-bezier(0.26, 0.08, 0.22, 1.0) analytically with zero pops.
    return t < 0.5
        ? 4.0 * t * t * t
        : 1.0 - math.pow(-2.0 * t + 2.0, 3).toDouble() / 2.0;
  }

  /// Swap strictly inside the back hemisphere occluded window:
  /// With a 384×288 flag inside a 1024×512 equirectangular texture,
  /// the flag spans ±67.5° horizontally. Visible hemisphere is ±90°.
  /// Therefore for yaw ∈ [157.5°, 202.5°] (norm ∈ [0.4375, 0.5625]),
  /// BOTH the outgoing and incoming flags are 100% hidden behind the sphere!
  static const double swapStartAngleNorm = 0.45; // 162°
  static const double swapEndAngleNorm = 0.55; // 198°

  static double _smoothstep(double edge0, double edge1, double x) {
    final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  static GlobeMotionSample sampleSpin(
    double rawT, {
    bool reducedMotion = false,
  }) {
    final t = rawT.clamp(0.0, 1.0);
    if (reducedMotion) {
      return GlobeMotionSample(
        rawT: t,
        easedT: t,
        yawRadians: 0.0,
        tiltRadians: 0.0,
        swapMix: t,
      );
    }

    final eased = easeSpin(t);
    final yaw = eased * math.pi * 2.0;
    final tilt = math.sin(eased * math.pi) * 0.075;
    final swap = _smoothstep(swapStartAngleNorm, swapEndAngleNorm, eased);
    return GlobeMotionSample(
      rawT: t,
      easedT: eased,
      yawRadians: yaw,
      tiltRadians: tilt,
      swapMix: swap,
    );
  }

  /// Short damped sine wobble for click feedback (returns strictly to 0.0 at t=1.0).
  static double sampleClickWobbleRadians(
    double rawT, {
    double maxDegrees = GlobeMotionConfig.defaultClickWobbleDegrees,
    bool reducedMotion = false,
  }) {
    if (reducedMotion || maxDegrees <= 0.0) return 0.0;
    final t = rawT.clamp(0.0, 1.0);
    if (t >= 1.0) return 0.0;
    final maxRad = maxDegrees.clamp(0.0, 12.0) * math.pi / 180.0;
    final envelope = math.pow(1.0 - t, 2.0).toDouble();
    return math.sin(t * math.pi * 3.0) * envelope * maxRad;
  }

  /// Computes a jump-free interruption strategy when a new verified switch arrives
  /// during an active rotation.
  static GlobeInterruptPlan resolveInterruptPlan({
    required double currentAngleNorm,
    required String currentFromCode,
    required String currentToCode,
    required String nextToCode,
  }) {
    if (currentAngleNorm < swapStartAngleNorm - 0.01) {
      return GlobeInterruptPlan(
        action: InterruptAction.retargetInPlace,
        fromCode: currentFromCode,
        toCode: nextToCode,
      );
    }
    return GlobeInterruptPlan(
      action: InterruptAction.queueAfterCurrent,
      fromCode: currentToCode,
      toCode: nextToCode,
    );
  }
}

/// Sealed event contract designed for Task 07 real kernel event binding.
sealed class GlobeEvent {
  const GlobeEvent();
}

final class CoreStatusChangedEvent extends GlobeEvent {
  const CoreStatusChangedEvent(this.status, {this.reason = ''});
  final GlobeCoreStatus status;
  final String reason;
}

final class OutboundModeChangedEvent extends GlobeEvent {
  const OutboundModeChangedEvent(this.mode);
  final GlobeOutboundMode mode;
}

final class ExitProbeStartedEvent extends GlobeEvent {
  const ExitProbeStartedEvent({
    required this.txId,
    required this.groupName,
    required this.nodeName,
    required this.outboundMode,
    this.reason = '出口检测中',
  });
  final int txId;
  final String groupName;
  final String nodeName;
  final GlobeOutboundMode outboundMode;
  final String reason;
}

final class ExitVerifiedEvent extends GlobeEvent {
  const ExitVerifiedEvent({
    required this.snapshot,
    this.forceSpin = true,
    this.setCoreRunning = true,
  });
  final VerifiedExitSnapshot snapshot;
  final bool forceSpin;
  /// When `false`, commits a verified direct exit while leaving `coreStatus`
  /// untouched (e.g. normal network exit detected before the proxy core starts).
  final bool setCoreRunning;
}

final class ExitProbeFailedEvent extends GlobeEvent {
  const ExitProbeFailedEvent({
    required this.txId,
    required this.reason,
  });
  final int txId;
  final String reason;
}

final class ExitProbeTimedOutEvent extends GlobeEvent {
  const ExitProbeTimedOutEvent({
    required this.txId,
    this.reason = '出口检测超时',
  });
  final int txId;
  final String reason;
}

final class ExitProbeCancelledEvent extends GlobeEvent {
  const ExitProbeCancelledEvent({
    required this.txId,
    this.reason = '已取消切换',
  });
  final int txId;
  final String reason;
}

final class NetworkOfflineEvent extends GlobeEvent {
  const NetworkOfflineEvent({this.txId, this.reason = '网络不可用'});
  final int? txId;
  final String reason;
}

final class UnknownExitDetectedEvent extends GlobeEvent {
  const UnknownExitDetectedEvent({
    required this.txId,
    this.displayIp = '—',
    this.reason = '出口地区未知',
  });
  final int txId;
  final String displayIp;
  final String reason;
}

final class AppVisibilityChangedEvent extends GlobeEvent {
  const AppVisibilityChangedEvent(this.isForeground);
  final bool isForeground;
}

/// Deterministic state machine controlling the 3D flag globe.
///
/// Key invariants:
/// 1. Only events matching the latest `activeTxId` can commit state changes.
/// 2. Stale/delayed responses are ignored and counted without corrupting UI.
/// 3. Until a new exit is verified, `displayedRegionCode` retains the last
///    verified flag (no speculative or forged flag swaps).
/// 4. Same-region switches still emit a full 360° spin transition when verified.
/// 5. Background / idle states never request continuous animation frames.
class FlagGlobeStateMachine extends ChangeNotifier {
  FlagGlobeStateMachine({
    GlobeCoreStatus initialCoreStatus = GlobeCoreStatus.running,
    GlobeExitVerificationState initialExitState = GlobeExitVerificationState.verified,
    GlobeOutboundMode initialMode = GlobeOutboundMode.rule,
    VerifiedExitSnapshot? initialVerifiedExit,
    GlobeMotionConfig motionConfig = const GlobeMotionConfig(),
    DateTime Function()? clock,
  })  : _coreStatus = initialCoreStatus,
        _exitState = initialExitState,
        _outboundMode = initialMode,
        _verifiedExit = initialVerifiedExit,
        // ignore: prefer_initializing_formals
        _motionConfig = motionConfig,
        _clock = clock ?? DateTime.now {
    _displayedRegionCode = initialVerifiedExit?.regionCode ?? 'UNKNOWN';
    _selectedGroup = initialVerifiedExit?.groupName ?? '';
    _selectedNode = initialVerifiedExit?.nodeName ?? '';
    _displayIp = initialVerifiedExit?.displayIp ?? '—';
    _transition = GlobeTextureTransition(
      seq: 0,
      txId: initialVerifiedExit?.txId ?? 0,
      fromCode: _displayedRegionCode,
      toCode: _displayedRegionCode,
      isSameRegion: false,
      triggerSpin: false,
      isInstant: true,
    );
  }

  static const int _maxTraceEntries = 16;

  final DateTime Function() _clock;

  GlobeCoreStatus _coreStatus;
  GlobeCoreStatus get coreStatus => _coreStatus;

  GlobeExitVerificationState _exitState;
  GlobeExitVerificationState get exitState => _exitState;

  GlobeOutboundMode _outboundMode;
  GlobeOutboundMode get outboundMode => _outboundMode;

  VerifiedExitSnapshot? _verifiedExit;
  VerifiedExitSnapshot? get verifiedExit => _verifiedExit;

  late String _displayedRegionCode;
  String get displayedRegionCode => _displayedRegionCode;

  late String _selectedGroup;
  String get selectedGroup => _selectedGroup;

  late String _selectedNode;
  String get selectedNode => _selectedNode;

  late String _displayIp;
  String get displayIp => _displayIp;

  String _statusDetail = '';
  String get statusDetail => _statusDetail;

  bool _isForeground = true;
  bool get isForeground => _isForeground;

  bool _inAppReducedMotion = false;
  bool get inAppReducedMotion => _inAppReducedMotion;

  GlobeMotionConfig _motionConfig;
  GlobeMotionConfig get motionConfig => _motionConfig;

  int _txCounter = 0;
  int get latestIssuedTxId => _txCounter;

  int? _activeTxId;
  int? get activeTxId => _activeTxId;

  int _lastCommittedTxId = 0;
  int get lastCommittedTxId => _lastCommittedTxId;

  int _ignoredStaleCount = 0;
  int get ignoredStaleCount => _ignoredStaleCount;

  int? _lastIgnoredTxId;
  int? get lastIgnoredTxId => _lastIgnoredTxId;

  int _cancelledCount = 0;
  int get cancelledCount => _cancelledCount;

  int _transitionSeq = 0;
  late GlobeTextureTransition _transition;
  GlobeTextureTransition get transition => _transition;

  final ListQueue<GlobeEventTrace> _trace = ListQueue<GlobeEventTrace>();
  List<GlobeEventTrace> get recentTrace => List.unmodifiable(_trace);

  /// Only true when the app is visible AND an active probe/startup is running.
  /// Idle, stopped, verified, failed, offline, and unknown states MUST NOT tick.
  bool get shouldRunSweepAnimation =>
      _isForeground &&
      (_coreStatus == GlobeCoreStatus.starting ||
          _exitState == GlobeExitVerificationState.probing);

  /// Human-readable status label suitable for the home screen chip.
  String get statusLabel {
    if (_coreStatus == GlobeCoreStatus.stopped) return '核心未启动';
    if (_coreStatus == GlobeCoreStatus.starting) return '核心启动中';
    if (_coreStatus == GlobeCoreStatus.error) return '核心异常';
    return _exitState.label;
  }

  /// Generates a strictly monotonic unique transaction ID.
  int issueTxId() {
    _txCounter += 1;
    return _txCounter;
  }

  void setMotionConfig(GlobeMotionConfig config) {
    _motionConfig = config;
    notifyListeners();
  }

  void setInAppReducedMotion(bool enabled) {
    if (_inAppReducedMotion == enabled) return;
    _inAppReducedMotion = enabled;
    _record('减少动效: ${enabled ? "开启" : "关闭"}');
    notifyListeners();
  }

  void _record(String summary, {bool accepted = true}) {
    _trace.addFirst(
      GlobeEventTrace(
        at: _clock(),
        summary: summary,
        accepted: accepted,
      ),
    );
    while (_trace.length > _maxTraceEntries) {
      _trace.removeLast();
    }
  }

  bool _isStaleTx(int txId) {
    if (_activeTxId != null) {
      return txId != _activeTxId;
    }
    return txId < _lastCommittedTxId;
  }

  void _rejectStale(int txId, String label) {
    _ignoredStaleCount += 1;
    _lastIgnoredTxId = txId;
    _record('丢弃过期回包 tx#$txId ($label)', accepted: false);
    notifyListeners();
  }

  void _emitTransition(
    String toCode, {
    required int txId,
    required bool triggerSpin,
    bool isInstant = false,
  }) {
    final fromCode = _displayedRegionCode;
    final same = fromCode == toCode;
    _displayedRegionCode = toCode;
    _transitionSeq += 1;
    _transition = GlobeTextureTransition(
      seq: _transitionSeq,
      txId: txId,
      fromCode: fromCode,
      toCode: toCode,
      isSameRegion: same,
      triggerSpin: triggerSpin,
      isInstant: isInstant,
    );
  }

  /// Dispatches a strongly-typed event through the deterministic state machine.
  /// Returns `true` if accepted, `false` if dropped as stale/redundant.
  bool dispatch(GlobeEvent event) {
    switch (event) {
      case CoreStatusChangedEvent e:
        _coreStatus = e.status;
        _statusDetail = e.reason;
        if (e.status == GlobeCoreStatus.stopped) {
          if (_activeTxId != null) {
            _cancelledCount += 1;
            _activeTxId = null;
          }
          _exitState = GlobeExitVerificationState.idle;
          _displayIp = '—';
          _emitTransition(
            'OFFLINE',
            txId: _lastCommittedTxId,
            triggerSpin: false,
            isInstant: true,
          );
        } else if (e.status == GlobeCoreStatus.error) {
          if (_activeTxId != null) {
            _cancelledCount += 1;
            _activeTxId = null;
          }
          _exitState = GlobeExitVerificationState.failed;
        }
        _record('核心状态 → ${e.status.label}');
        notifyListeners();
        return true;

      case OutboundModeChangedEvent e:
        _outboundMode = e.mode;
        _record('代理模式 → ${e.mode.label}');
        notifyListeners();
        return true;

      case ExitProbeStartedEvent e:
        // Advance txCounter if caller passed an external higher ID.
        if (e.txId > _txCounter) _txCounter = e.txId;
        if (_activeTxId != null && e.txId < _activeTxId!) {
          _rejectStale(e.txId, 'probeStart');
          return false;
        }
        if (_activeTxId != null && _activeTxId != e.txId) {
          _cancelledCount += 1;
          _record('取消旧事务 tx#$_activeTxId (被 tx#${e.txId} 覆盖)');
        }
        _activeTxId = e.txId;
        _selectedGroup = e.groupName;
        _selectedNode = e.nodeName;
        _outboundMode = e.outboundMode;
        _exitState = GlobeExitVerificationState.probing;
        _statusDetail = e.reason;
        // INVARIANT: Do NOT change _displayedRegionCode before verification!
        _record('开始检测 tx#${e.txId} · ${e.nodeName}');
        notifyListeners();
        return true;

      case ExitVerifiedEvent e:
        final snap = e.snapshot;
        if (snap.txId > _txCounter) _txCounter = snap.txId;
        if (_isStaleTx(snap.txId)) {
          _rejectStale(snap.txId, 'verified:${snap.regionCode}');
          return false;
        }
        _activeTxId = null;
        _lastCommittedTxId = snap.txId;
        _verifiedExit = snap;
        if (e.setCoreRunning) {
          _coreStatus = GlobeCoreStatus.running;
        }
        _exitState = GlobeExitVerificationState.verified;
        _selectedGroup = snap.groupName;
        _selectedNode = snap.nodeName;
        _outboundMode = snap.outboundMode;
        _displayIp = snap.displayIp;
        _statusDetail = '';

        final normalized = snap.regionCode.trim().toUpperCase();
        _emitTransition(
          normalized.isEmpty ? 'UNKNOWN' : normalized,
          txId: snap.txId,
          triggerSpin: e.forceSpin,
        );
        _record(
          '提交验证 tx#${snap.txId} → $normalized (${snap.nodeName})'
          '${_transition.isSameRegion ? " [同地区旋球]" : ""}',
        );
        notifyListeners();
        return true;

      case ExitProbeFailedEvent e:
        if (_isStaleTx(e.txId)) {
          _rejectStale(e.txId, 'failed');
          return false;
        }
        _activeTxId = null;
        _exitState = GlobeExitVerificationState.failed;
        _statusDetail = e.reason;
        // Keep previously verified flag intact! Never fake success.
        _record('验证失败 tx#${e.txId}: ${e.reason}');
        notifyListeners();
        return true;

      case ExitProbeTimedOutEvent e:
        if (_isStaleTx(e.txId)) {
          _rejectStale(e.txId, 'timeout');
          return false;
        }
        _activeTxId = null;
        _exitState = GlobeExitVerificationState.timedOut;
        _statusDetail = e.reason;
        _record('验证超时 tx#${e.txId}: ${e.reason}');
        notifyListeners();
        return true;

      case ExitProbeCancelledEvent e:
        if (_isStaleTx(e.txId)) {
          _rejectStale(e.txId, 'cancel');
          return false;
        }
        _activeTxId = null;
        _cancelledCount += 1;
        _exitState = _verifiedExit != null
            ? GlobeExitVerificationState.verified
            : GlobeExitVerificationState.idle;
        _statusDetail = e.reason;
        _record('取消事务 tx#${e.txId}: ${e.reason}');
        notifyListeners();
        return true;

      case NetworkOfflineEvent e:
        if (e.txId != null && _isStaleTx(e.txId!)) {
          _rejectStale(e.txId!, 'offline');
          return false;
        }
        if (_activeTxId != null) {
          _cancelledCount += 1;
          _activeTxId = null;
        }
        _exitState = GlobeExitVerificationState.offline;
        _displayIp = '—.—.—.—';
        _statusDetail = e.reason;
        _emitTransition(
          'OFFLINE',
          txId: e.txId ?? _lastCommittedTxId,
          triggerSpin: false,
          isInstant: true,
        );
        _record('网络离线: ${e.reason}');
        notifyListeners();
        return true;

      case UnknownExitDetectedEvent e:
        if (_isStaleTx(e.txId)) {
          _rejectStale(e.txId, 'unknown');
          return false;
        }
        _activeTxId = null;
        _lastCommittedTxId = e.txId;
        _exitState = GlobeExitVerificationState.unknownRegion;
        _displayIp = e.displayIp;
        _statusDetail = e.reason;
        _emitTransition(
          'UNKNOWN',
          txId: e.txId,
          triggerSpin: false,
          isInstant: true,
        );
        _record('未知地区 tx#${e.txId}: ${e.reason}');
        notifyListeners();
        return true;

      case AppVisibilityChangedEvent e:
        if (_isForeground == e.isForeground) return false;
        _isForeground = e.isForeground;
        _record(e.isForeground ? '应用回到前台' : '应用进入后台/最小化（暂停连续渲染）');
        notifyListeners();
        return true;
    }
  }
}
