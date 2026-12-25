import 'dart:async';
import 'dart:math' as math;

import 'package:sensors_plus/sensors_plus.dart';

import '../../../core/utils/orientation_math.dart';

/// Instantaneous 3-axis smartphone orientation in panorama capture coordinates:
/// - [yawDeg] in [0, 360): clockwise rotation around gravity (0° = session start).
/// - [pitchDeg] in [-90, +90]: 0° = horizon, +90° = straight up (zenith), -90° = straight down (nadir).
/// - [rollDeg] in [-180, +180]: 0° = level portrait orientation.
class DeviceOrientationReading {
  const DeviceOrientationReading({
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
    required this.timestamp,
    this.isSensorLive = true,
  });

  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;
  final DateTime timestamp;
  final bool isSensorLive;

  static DeviceOrientationReading zero() => DeviceOrientationReading(
        yawDeg: 0,
        pitchDeg: 0,
        rollDeg: 0,
        timestamp: DateTime.now(),
        isSensorLive: false,
      );
}

/// Abstract sensor interface so guided capture can be tested deterministically.
abstract class OrientationSensorGateway {
  Stream<DeviceOrientationReading> get orientationStream;
  DeviceOrientationReading get latestReading;
  Future<void> start();
  void recenterYaw();
  Future<void> stop();
}

/// Sensor-fusion orientation tracker combining accelerometer gravity vector
/// (drift-free pitch & roll) with gyroscope angular integration (smooth relative yaw).
///
/// Using gyro-integrated relative yaw anchored at session start avoids severe
/// indoor magnetic interference while maintaining responsive real-time guidance.
class SensorsPlusOrientationService implements OrientationSensorGateway {
  final _controller = StreamController<DeviceOrientationReading>.broadcast();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  DeviceOrientationReading _latest = DeviceOrientationReading.zero();
  double _yawDeg = 0.0;
  double _pitchDeg = 0.0;
  double _rollDeg = 0.0;
  DateTime? _lastGyroTime;
  bool _running = false;

  @override
  Stream<DeviceOrientationReading> get orientationStream => _controller.stream;

  @override
  DeviceOrientationReading get latestReading => _latest;

  @override
  Future<void> start() async {
    if (_running) return;
    _running = true;
    _lastGyroTime = null;

    try {
      _accelSub = accelerometerEventStream(
        samplingPeriod: SensorInterval.uiInterval,
      ).listen(
        _onAccelerometer,
        onError: (_) {
          // Device without accelerometer falls back cleanly to manual guidance.
        },
      );

      _gyroSub = gyroscopeEventStream(
        samplingPeriod: SensorInterval.uiInterval,
      ).listen(
        _onGyroscope,
        onError: (_) {
          // Device without gyroscope falls back cleanly to manual shutter mode.
        },
      );
    } catch (_) {
      // Sensor streams unavailable on host / unsupported platform.
    }
  }

  void _onAccelerometer(AccelerometerEvent event) {
    final ax = event.x;
    final ay = event.y;
    final az = event.z;
    final norm = math.sqrt(ax * ax + ay * ay + az * az);
    if (norm < 1e-3) return;

    // Portrait handheld camera frame:
    // Phone upright facing horizon => ay ≈ +9.81, az ≈ 0, ax ≈ 0.
    // Tilting camera UP toward sky => az becomes negative.
    // Tilting camera DOWN toward ground => az becomes positive.
    final gx = ax / norm;
    final gy = ay / norm;
    final gz = az / norm;

    final accelPitchDeg = math.atan2(-gz, math.sqrt(gx * gx + gy * gy)) *
        OrientationMath.radToDeg;
    final accelRollDeg = math.atan2(gx, gy) * OrientationMath.radToDeg;

    // Smooth low-pass complementary blend for stable HUD crosshair.
    const alpha = 0.22;
    _pitchDeg = OrientationMath.clampPitchDeg(
      _pitchDeg * (1.0 - alpha) + accelPitchDeg * alpha,
    );
    _rollDeg = _rollDeg * (1.0 - alpha) + accelRollDeg * alpha;

    _emit(isLive: true);
  }

  void _onGyroscope(GyroscopeEvent event) {
    final now = DateTime.now();
    if (_lastGyroTime != null) {
      final dtSec =
          now.difference(_lastGyroTime!).inMicroseconds / 1000000.0;
      if (dtSec > 0 && dtSec < 0.5) {
        // Rotate clockwise around world vertical axis projects onto device Y & Z
        // depending on phone pitch angle.
        final pitchRad = _pitchDeg * OrientationMath.degToRad;
        final yawRateRadPerSec =
            -event.y * math.cos(pitchRad) + event.z * math.sin(pitchRad);
        final deltaYawDeg = yawRateRadPerSec * dtSec * OrientationMath.radToDeg;
        _yawDeg = OrientationMath.normalizeYawDeg(_yawDeg + deltaYawDeg);

        final deltaPitchDeg = event.x * dtSec * OrientationMath.radToDeg;
        _pitchDeg = OrientationMath.clampPitchDeg(_pitchDeg + deltaPitchDeg);
        _emit(isLive: true);
      }
    }
    _lastGyroTime = now;
  }

  void _emit({required bool isLive}) {
    _latest = DeviceOrientationReading(
      yawDeg: _yawDeg,
      pitchDeg: _pitchDeg,
      rollDeg: _rollDeg,
      timestamp: DateTime.now(),
      isSensorLive: isLive,
    );
    if (!_controller.isClosed) {
      _controller.add(_latest);
    }
  }

  @override
  void recenterYaw() {
    _yawDeg = 0.0;
    _emit(isLive: _latest.isSensorLive);
  }

  @override
  Future<void> stop() async {
    _running = false;
    await _accelSub?.cancel();
    await _gyroSub?.cancel();
    _accelSub = null;
    _gyroSub = null;
    _lastGyroTime = null;
  }

  Future<void> dispose() async {
    await stop();
    await _controller.close();
  }
}
