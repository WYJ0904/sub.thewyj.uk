import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import 'flag_globe_state_machine.dart';
import 'flag_textures.dart';

/// Formal Task 05 3D Flag Globe Renderer bound to [FlagGlobeStateMachine].
///
/// - Primary path: Flutter GLSL fragment shader (`shaders/flag_globe.frag`) with
///   analytic ray-sphere projection, studio lighting, Fresnel rim, subtle graticule.
/// - Fallback path: Canvas spherical projection if FragmentProgram is unavailable.
/// - Motion: Deterministic full 360° spin (`550–850ms`, default `650ms`) with texture
///   swap strictly inside the back-hemisphere occluded window (`yaw ∈ [162°, 198°]`).
/// - Interruption: Forward-only retarget or queued spin (zero backward jumps or pops).
/// - Click feedback: Subtle rate-limited damped wobble ONLY — never navigates,
///   switches nodes, triggers IP queries, or runs latency tests.
/// - Lifecycle: Stops all continuous animation ticks when idle or backgrounded.
class FlagGlobe extends StatefulWidget {
  const FlagGlobe({
    super.key,
    required this.stateMachine,
    required this.size,
    required this.reducedMotion,
    this.motionOff=false,
    this.onClickFeedback,
  });

  final FlagGlobeStateMachine stateMachine;
  final double size;
  final bool reducedMotion;
  final bool motionOff;

  /// Optional telemetry callback invoked ONLY when a click wobble actually fires.
  /// Must NOT navigate, switch nodes, or trigger network queries.
  final VoidCallback? onClickFeedback;

  @override
  State<FlagGlobe> createState() => _FlagGlobeState();
}

class _FlagGlobeState extends State<FlagGlobe>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _cachedShader;
  final Paint _globePaint = Paint();
  bool _shaderFailed = false;

  String _fromCode = 'LOADING';
  String _toCode = 'LOADING';
  ui.Image? _fromImg;
  ui.Image? _toImg;
  ui.Image? _loadingImg;

  late int _lastSeenSeq;
  String? _queuedNextCode;
  bool _spinIsReduced = false;

  late final AnimationController _spinController;
  late final AnimationController _sweepController;
  late final AnimationController _clickWobbleController;

  DateTime _lastClickAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    final sm = widget.stateMachine;
    _lastSeenSeq = sm.transition.seq;
    _fromCode = sm.displayedRegionCode;
    _toCode = sm.displayedRegionCode;

    _spinController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: sm.motionConfig.clampedSpinDurationMs),
      value: 1.0,
    )..addStatusListener(_onSpinStatusChanged);

    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );

    _clickWobbleController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: sm.motionConfig.clickWobbleDurationMs),
      value: 1.0,
    );

    sm.addListener(_onStateMachineChanged);
    _loadShader();
    _initTextures();
    _syncSweepState();
  }

  @override
  void didUpdateWidget(covariant FlagGlobe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stateMachine != widget.stateMachine) {
      oldWidget.stateMachine.removeListener(_onStateMachineChanged);
      widget.stateMachine.addListener(_onStateMachineChanged);
      _lastSeenSeq = widget.stateMachine.transition.seq;
      _applyInstantTexture(widget.stateMachine.displayedRegionCode);
    }
    if (widget.motionOff && !oldWidget.motionOff) {
      _clickWobbleController.stop();
      _clickWobbleController.value = 1.0;
      _applyInstantTexture(widget.stateMachine.displayedRegionCode);
    }
    if (oldWidget.reducedMotion != widget.reducedMotion || oldWidget.motionOff!=widget.motionOff) {
      _syncSweepState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Windows sends inactive when another window receives focus, even
    // while the globe remains visible. Hidden/minimized still stops motion.
    final isForeground =
        state == AppLifecycleState.resumed ||
        (defaultTargetPlatform == TargetPlatform.windows &&
            state == AppLifecycleState.inactive);
    if (!isForeground) {
      _sweepController.stop();
      _clickWobbleController.value = 1.0;
      if (_spinController.isAnimating) {
        _spinController.value = 1.0;
        _queuedNextCode = null;
        _fromCode = _toCode;
        _fromImg = _toImg;
      }
    } else {
      _syncSweepState();
    }
  }

  Future<void> _loadShader() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/flag_globe.frag',
      );
      if (mounted) {
        setState(() {
          _program = program;
          _cachedShader?.dispose();
          _cachedShader = program.fragmentShader();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _shaderFailed = true);
      }
    }
  }

  Future<void> _initTextures() async {
    final startSeq = _lastSeenSeq;
    // Load neutral LOADING sphere and active texture first — never show a fake flag.
    final loading = await FlagTextureCache.load('LOADING');
    if (!mounted) return;
    _loadingImg = loading;

    // If a newer verified transition arrived while awaiting LOADING, never overwrite it!
    final activeCode = widget.stateMachine.displayedRegionCode;
    final activeImg = await FlagTextureCache.load(activeCode);
    if (!mounted) return;
    if (_lastSeenSeq == startSeq &&
        widget.stateMachine.displayedRegionCode == activeCode &&
        !_spinController.isAnimating) {
      setState(() {
        _fromCode = activeCode;
        _toCode = activeCode;
        _fromImg = activeImg;
        _toImg = activeImg;
      });
    } else if (_toCode == activeCode && _toImg == null) {
      setState(() => _toImg = activeImg);
    }

    // Background bounded priority preload of common regions + special states.
    unawaited(
      FlagTextureCache.preloadPriority(
        widget.stateMachine.displayedRegionCode,
        [...kMockRegions.map((r) => r.code), 'UNKNOWN', 'OFFLINE'],
      ),
    );
  }

  void _onStateMachineChanged() {
    if (!mounted) return;
    final sm = widget.stateMachine;
    _syncSweepState();

    final tr = sm.transition;
    if (tr.seq != _lastSeenSeq) {
      _lastSeenSeq = tr.seq;
      _handleTransition(tr);
    } else {
      setState(() {});
    }
  }

  void _applyInstantTexture(String code) {
    _queuedNextCode = null;
    _spinController.stop();
    _spinController.value = 1.0;
    _fromCode = code;
    _toCode = code;
    final cached = FlagTextureCache.peek(code);
    if (cached != null) {
      setState(() {
        _fromImg = cached;
        _toImg = cached;
      });
    } else {
      setState(() {
        _fromImg = _loadingImg;
        _toImg = _loadingImg;
      });
      FlagTextureCache.load(code).then((img) {
        if (!mounted || _toCode != code) return;
        setState(() {
          _fromImg = img;
          _toImg = img;
        });
      });
    }
  }

  void _handleTransition(GlobeTextureTransition tr) {
    final sm = widget.stateMachine;
    final effectiveReduced =
        widget.motionOff || widget.reducedMotion || sm.inAppReducedMotion;

    if (widget.motionOff || !sm.isForeground || tr.isInstant || !tr.triggerSpin) {
      _applyInstantTexture(tr.toCode);
      return;
    }

    // Ensure destination texture is ready (async preload if evicted/not yet loaded).
    final readyTo = FlagTextureCache.peek(tr.toCode);
    if (readyTo == null) {
      FlagTextureCache.load(tr.toCode).then((_) {
        if (mounted && _lastSeenSeq == tr.seq) _handleTransition(tr);
      });
      return;
    }

    if (_spinController.isAnimating && !effectiveReduced) {
      final currentAngleNorm = GlobeMotionMath.easeSpin(_spinController.value);
      final plan = GlobeMotionMath.resolveInterruptPlan(
        currentAngleNorm: currentAngleNorm,
        currentFromCode: _fromCode,
        currentToCode: _toCode,
        nextToCode: tr.toCode,
      );
      if (plan.action == InterruptAction.retargetInPlace) {
        setState(() {
          _toCode = plan.toCode;
          _toImg = readyTo;
        });
        return;
      } else {
        _queuedNextCode = plan.toCode;
        return;
      }
    }

    _startSpin(
      fromCode: tr.fromCode,
      toCode: tr.toCode,
      reduced: effectiveReduced,
      readyToImg: readyTo,
    );
  }

  void _startSpin({
    required String fromCode,
    required String toCode,
    required bool reduced,
    ui.Image? readyToImg,
  }) {
    final cfg = widget.stateMachine.motionConfig;
    _spinIsReduced = reduced;
    _fromCode = fromCode;
    _toCode = toCode;
    _fromImg = FlagTextureCache.peek(fromCode) ?? _toImg ?? _loadingImg;
    _toImg =
        readyToImg ?? FlagTextureCache.peek(toCode) ?? _loadingImg ?? _fromImg;

    _spinController.duration = Duration(
      milliseconds: reduced
          ? cfg.reducedMotionDurationMs
          : cfg.clampedSpinDurationMs,
    );
    _spinController.forward(from: 0.0);
    setState(() {});
  }

  void _onSpinStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    _fromCode = _toCode;
    _fromImg = _toImg;
    final queued = _queuedNextCode;
    if (queued != null) {
      _queuedNextCode = null;
      final sm = widget.stateMachine;
      final reduced = widget.reducedMotion || sm.inAppReducedMotion;
      if (sm.isForeground) {
        _startSpin(fromCode: _fromCode, toCode: queued, reduced: reduced);
        return;
      } else {
        _applyInstantTexture(queued);
      }
    }
    if (mounted) setState(() {});
  }

  void _syncSweepState() {
    final sm = widget.stateMachine;
    final effectiveReduced =
        widget.motionOff || widget.reducedMotion || sm.inAppReducedMotion;
    final needsSweep = sm.shouldRunSweepAnimation && !widget.motionOff && !effectiveReduced;
    if (needsSweep) {
      if (!_sweepController.isAnimating) {
        _sweepController.repeat();
      }
    } else if (_sweepController.isAnimating) {
      _sweepController.stop();
    }
  }

  void _handleClickWobble() {
    final sm = widget.stateMachine;
    final cfg = sm.motionConfig;
    final now = DateTime.now();
    final elapsedMs = now.difference(_lastClickAt).inMilliseconds;
    // Rate-limit rapid spam clicks without disrupting any active 360° spin.
    if (widget.motionOff || elapsedMs < cfg.clickCooldownMs) return;
    _lastClickAt = now;

    widget.onClickFeedback?.call();

    final effectiveReduced =
        widget.motionOff || widget.reducedMotion || sm.inAppReducedMotion;
    if (effectiveReduced ||
        !sm.isForeground ||
        cfg.clampedClickWobbleDegrees <= 0) {
      return;
    }

    _clickWobbleController.duration = Duration(
      milliseconds: cfg.clickWobbleDurationMs,
    );
    _clickWobbleController.forward(from: 0.0);
  }

  double _shaderStateMode() {
    final sm = widget.stateMachine;
    if (sm.coreStatus == GlobeCoreStatus.error) return 3.0;
    if (sm.coreStatus == GlobeCoreStatus.stopped) return 1.0;
    if (sm.coreStatus == GlobeCoreStatus.starting) return 2.0;
    return switch (sm.exitState) {
      GlobeExitVerificationState.verified => 0.0,
      GlobeExitVerificationState.idle => 1.0,
      GlobeExitVerificationState.probing => 2.0,
      GlobeExitVerificationState.failed => 3.0,
      GlobeExitVerificationState.timedOut => 3.0,
      GlobeExitVerificationState.offline => 4.0,
      GlobeExitVerificationState.unknownRegion => 4.0,
    };
  }

  double _desaturation() =>
      widget.stateMachine.coreStatus == GlobeCoreStatus.error ? .08 : 0;

  double _graticule() =>
      const {'UNKNOWN', 'OFFLINE', 'LOADING'}.contains(_toCode) ? .16 : 0;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.stateMachine.removeListener(_onStateMachineChanged);
    _cachedShader?.dispose();
    _cachedShader = null;
    _spinController.dispose();
    _sweepController.dispose();
    _clickWobbleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = MeridianColors.of(context);
    final isDark = colors.isDark;
    final sm = widget.stateMachine;
    final effectiveReduced =
        widget.motionOff || widget.reducedMotion || sm.inAppReducedMotion;
    final wobbleEnabled =
        !effectiveReduced && sm.motionConfig.clampedClickWobbleDegrees > 0;

    return Semantics(
      label: wobbleEnabled
          ? '三维旗帜球，当前地区 ${sm.displayedRegionCode}，状态 ${sm.statusLabel}，点击轻微摆动'
          : '三维旗帜球，当前地区 ${sm.displayedRegionCode}，状态 ${sm.statusLabel}',
      button: wobbleEnabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: wobbleEnabled ? _handleClickWobble : null,
        child: SizedBox(
          width: widget.size,
          height: widget.size + 22,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              Positioned(
                bottom: 2,
                child: Container(
                  width: widget.size * 0.46,
                  height: 10,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: colors.globeShadow,
                        blurRadius: isDark ? 28 : 19,
                        spreadRadius: isDark ? 2 : 0,
                      ),
                    ],
                  ),
                ),
              ),
              RepaintBoundary(
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _spinController,
                    _sweepController,
                    _clickWobbleController,
                  ]),
                  builder: (context, _) {
                    final effectiveReduced =
                        widget.motionOff ||
                        widget.reducedMotion ||
                        sm.inAppReducedMotion;
                    final sample = GlobeMotionMath.sampleSpin(
                      _spinController.value,
                      reducedMotion: _spinIsReduced || effectiveReduced,
                    );
                    final wobbleYaw = GlobeMotionMath.sampleClickWobbleRadians(
                      _clickWobbleController.value,
                      maxDegrees: sm.motionConfig.clampedClickWobbleDegrees,
                      reducedMotion: effectiveReduced,
                    );

                    final yaw = sample.yawRadians + wobbleYaw;
                    final tilt = 0.18 + sample.tiltRadians;

                    final canUseShader =
                        !_shaderFailed &&
                        _program != null &&
                        _cachedShader != null &&
                        _fromImg != null &&
                        _toImg != null;

                    return SizedBox(
                      width: widget.size,
                      height: widget.size,
                      child: canUseShader
                          ? CustomPaint(
                              painter: _ShaderGlobePainter(
                                shader: _cachedShader!,
                                paintObj: _globePaint,
                                fromImage: _fromImg!,
                                toImage: _toImg!,
                                yaw: yaw,
                                tilt: tilt,
                                swapMix: sample.swapMix,
                                isDark: isDark,
                                stateMode: _shaderStateMode(),
                                phase: _sweepController.value,
                                graticule: _graticule(),
                                desaturation: _desaturation(),
                              ),
                            )
                          : CustomPaint(
                              painter: _FallbackGlobePainter(
                                fromImage: _fromImg,
                                toImage: _toImg,
                                yaw: yaw,
                                swapMix: sample.swapMix,
                                isDark: isDark,
                                stateMode: _shaderStateMode(),
                                desaturation: _desaturation(),
                                hairline: colors.hairlineStrong,
                              ),
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShaderGlobePainter extends CustomPainter {
  const _ShaderGlobePainter({
    required this.shader,
    required this.paintObj,
    required this.fromImage,
    required this.toImage,
    required this.yaw,
    required this.tilt,
    required this.swapMix,
    required this.isDark,
    required this.stateMode,
    required this.phase,
    required this.graticule,
    required this.desaturation,
  });

  final ui.FragmentShader shader;
  final Paint paintObj;
  final ui.Image fromImage;
  final ui.Image toImage;
  final double yaw;
  final double tilt;
  final double swapMix;
  final bool isDark;
  final double stateMode;
  final double phase;
  final double graticule;
  final double desaturation;

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, yaw)
      ..setFloat(3, tilt)
      ..setFloat(4, swapMix)
      ..setFloat(5, isDark ? 1.0 : 0.0)
      ..setFloat(6, stateMode)
      ..setFloat(7, phase)
      ..setFloat(8, graticule)
      ..setFloat(9, desaturation)
      ..setImageSampler(0, fromImage)
      ..setImageSampler(1, toImage);

    paintObj.shader = shader;
    canvas.drawRect(Offset.zero & size, paintObj);
  }

  @override
  bool shouldRepaint(covariant _ShaderGlobePainter old) {
    return old.yaw != yaw ||
        old.tilt != tilt ||
        old.swapMix != swapMix ||
        old.isDark != isDark ||
        old.stateMode != stateMode ||
        old.phase != phase ||
        old.graticule != graticule ||
        old.desaturation != desaturation ||
        old.fromImage != fromImage ||
        old.toImage != toImage;
  }
}

class _FallbackGlobePainter extends CustomPainter {
  const _FallbackGlobePainter({
    required this.fromImage,
    required this.toImage,
    required this.yaw,
    required this.swapMix,
    required this.isDark,
    required this.stateMode,
    required this.desaturation,
    required this.hairline,
  });

  final ui.Image? fromImage;
  final ui.Image? toImage;
  final double yaw;
  final double swapMix;
  final bool isDark;
  final double stateMode;
  final double desaturation;
  final Color hairline;

  static const int _n = 48;
  static final Uint16List _indices = _buildIndices();
  static final Float32List _posBuf = Float32List((_n + 1) * (_n + 1) * 2);
  static final Float32List _uvBuf = Float32List((_n + 1) * (_n + 1) * 2);
  static double _cachedCx = -1, _cachedCy = -1, _cachedR = -1;

  static Uint16List _buildIndices() {
    final idx = Uint16List(_n * _n * 6);
    var k = 0;
    for (var row = 0; row < _n; row++) {
      for (var col = 0; col < _n; col++) {
        final i = row * (_n + 1) + col;
        idx[k++] = i;
        idx[k++] = i + 1;
        idx[k++] = i + _n + 1;
        idx[k++] = i + 1;
        idx[k++] = i + _n + 2;
        idx[k++] = i + _n + 1;
      }
    }
    return idx;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) * 0.445;
    final img = swapMix >= 0.5 ? toImage : fromImage;

    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
    );

    if (img != null) {
      final shader = ui.ImageShader(
        img,
        TileMode.repeated,
        TileMode.clamp,
        Matrix4.identity().storage,
        filterQuality: FilterQuality.low,
      );
      final paint = Paint()..shader = shader;
      final updatePos =
          _cachedCx != center.dx || _cachedCy != center.dy || _cachedR != radius;
      if (updatePos) {
        _cachedCx = center.dx;
        _cachedCy = center.dy;
        _cachedR = radius;
      }
      var p = 0;
      for (var row = 0; row <= _n; row++) {
        final lat = (row / _n - 0.5) * math.pi;
        final cosLat = math.cos(lat);
        final sinLat = math.sin(lat);
        final v = row / _n * img.height;
        for (var col = 0; col <= _n; col++) {
          final a = (col / _n - 0.5) * math.pi;
          if (updatePos) {
            _posBuf[p] = center.dx + radius * cosLat * math.sin(a);
            _posBuf[p + 1] = center.dy + radius * sinLat;
          }
          _uvBuf[p] = (0.5 + (a - yaw) / (2 * math.pi)) * img.width;
          _uvBuf[p + 1] = v;
          p += 2;
        }
      }
      final mesh = ui.Vertices.raw(
        ui.VertexMode.triangles,
        _posBuf,
        textureCoordinates: _uvBuf,
        indices: _indices,
      );
      canvas.drawVertices(mesh, BlendMode.srcOver, paint);
      mesh.dispose();
      shader.dispose();
    } else {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..color = isDark ? const Color(0xFF2B313C) : const Color(0xFFDDE2EA),
      );
    }

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.38, -0.44),
          radius: 1.05,
          colors: [
            Colors.white.withValues(alpha: 0.24),
            Colors.transparent,
            Colors.black.withValues(alpha: isDark ? 0.52 : 0.34),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    canvas.restore();

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = hairline.withValues(alpha: 0.65),
    );
  }

  @override
  bool shouldRepaint(covariant _FallbackGlobePainter old) {
    return old.yaw != yaw ||
        old.swapMix != swapMix ||
        old.fromImage != fromImage ||
        old.toImage != toImage ||
        old.isDark != isDark ||
        old.stateMode != stateMode;
  }
}
