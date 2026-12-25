import 'dart:async';
import 'dart:math' as math;

import 'package:sensors_plus/sensors_plus.dart';

import '../../../core/utils/orientation_math.dart';

/// Instantaneous 3-axis smartphone orientation & angular motion speed:
/// - [yawDeg] in [0, 360): clockwise rotation around world gravity (0° = session start).
/// - [pitchDeg] in [-90, +90]: 0° = horizon, +90° = straight up (zenith), -90° = straight down (nadir).
/// - [rollDeg] in [-180, +180]: 0° = level portrait orientation.
/// - [angularVelocityDegPerSec]: smoothed 3D gyro rotation speed for stability gating.
class DeviceOrientationReading {
  const DeviceOrientationReading({
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
    required this.timestamp,
    this.angularVelocityDegPerSec = 0.0,
    this.isSensorLive = true,
  });

  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;
  final DateTime timestamp;
  final double angularVelocityDegPerSec;
  final bool isSensorLive;

  static DeviceOrientationReading zero() => DeviceOrientationReading(
        yawDeg: 0,
        pitchDeg: 0,
        rollDeg: 0,
        timestamp: DateTime.now(),
        angularVelocityDegPerSec: 0.0,
        isSensorLive: false,
      );
}

/// Abstract sensor interface preserved cleanly for deterministic unit tests.
abstract class OrientationSensorGateway {
  Stream<DeviceOrientationReading> get orientationStream;
  DeviceOrientationReading get latestReading;
  Future<void> start();
  void recenterYaw();
  Future<void> stop();
}

/// High-rate (~50 Hz) sensor-fusion orientation tracker combining accelerometer
/// gravity vector (drift-free pitch & roll) with gravity-projected gyroscope
/// angular integration (roll- & pitch-compensated relative yaw) + live stability speed.
class SensorsPlusOrientationService implements OrientationSensorGateway {
  final _controller = StreamController<DeviceOrientationReading>.broadcast();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  DeviceOrientationReading _latest = DeviceOrientationReading.zero();
  double _yawDeg = 0.0;
  double _pitchDeg = 0.0;
  double _rollDeg = 0.0;
  double _gxUp = 0.0;
  double _gyUp = 1.0;
  double _gzUp = 0.0;
  double _smoothedAngularVelocityDegPerSec = 0.0;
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
        samplingPeriod: SensorInterval.gameInterval,
      ).listen(
        _onAccelerometer,
        onError: (_) {},
      );

      _gyroSub = gyroscopeEventStream(
        samplingPeriod: SensorInterval.gameInterval,
      ).listen(
        _onGyroscope,
        onError: (_) {},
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

    // Normalized gravity ("world up") vector expressed in device coordinates.
    final gx = ax / norm;
    final gy = ay / norm;
    final gz = az / norm;

    const gAlpha = 0.20;
    _gxUp = _gxUp * (1.0 - gAlpha) + gx * gAlpha;
    _gyUp = _gyUp * (1.0 - gAlpha) + gy * gAlpha;
    _gzUp = _gzUp * (1.0 - gAlpha) + gz * gAlpha;
    final gNorm =
        math.sqrt(_gxUp * _gxUp + _gyUp * _gyUp + _gzUp * _gzUp);
    if (gNorm > 1e-3) {
      _gxUp /= gNorm;
      _gyUp /= gNorm;
      _gzUp /= gNorm;
    }

    final accelPitchDeg =
        math.atan2(-_gzUp, math.sqrt(_gxUp * _gxUp + _gyUp * _gyUp)) *
            OrientationMath.radToDeg;
    final accelRollDeg =
        math.atan2(_gxUp, _gyUp) * OrientationMath.radToDeg;

    // Gentle complementary correction prevents gyro pitch drift while staying smooth.
    const alpha = 0.14;
    _pitchDeg = OrientationMath.clampPitchDeg(
      _pitchDeg * (1.0 - alpha) + accelPitchDeg * alpha,
    );
    _rollDeg = _rollDeg * (1.0 - alpha) + accelRollDeg * alpha;

    _emit(isLive: true);
  }

  void _onGyroscope(GyroscopeEvent event) {
    final now = DateTime.now();
    if (_lastGyroTime != null) {
      final dtSec = now.difference(_lastGyroTime!).inMicroseconds / 1000000.0;
      if (dtSec > 0 && dtSec < 0.25) {
        // Project 3D gyroscope rate directly onto measured world-up gravity axis
        // so yaw integration remains accurate across arbitrary pitch AND roll angles.
        final yawRateRadPerSec =
            -(event.x * _gxUp + event.y * _gyUp + event.z * _gzUp);
        final deltaYawDeg = yawRateRadPerSec * dtSec * OrientationMath.radToDeg;
        _yawDeg = OrientationMath.normalizeYawDeg(_yawDeg + deltaYawDeg);

        final deltaPitchDeg = event.x * dtSec * OrientationMath.radToDeg;
        _pitchDeg = OrientationMath.clampPitchDeg(_pitchDeg + deltaPitchDeg);

        final instSpeedDegPerSec = math.sqrt(
              event.x * event.x + event.y * event.y + event.z * event.z,
            ) *
            OrientationMath.radToDeg;
        _smoothedAngularVelocityDegPerSec =
            _smoothedAngularVelocityDegPerSec * 0.65 +
                instSpeedDegPerSec * 0.35;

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
      angularVelocityDegPerSec: _smoothedAngularVelocityDegPerSec,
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
