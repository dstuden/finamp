class ClockSync {
  ClockSync({int Function()? monotonicMicros, int Function()? wallMicros})
    : _monotonic = monotonicMicros ?? _stopwatchMicros(),
      _wall = wallMicros ?? _systemMicros {
    _wallMinusMonotonic = _wall() - _monotonic();
    _offsetMicros = _wallMinusMonotonic;
  }

  static const _window = 6;
  static const _suspendThresholdMicros = 250000;

  final int Function() _monotonic;
  final int Function() _wall;
  final _offsets = <int>[];
  final _delays = <int>[];
  late int _offsetMicros;
  late int _wallMinusMonotonic;

  static int Function() _stopwatchMicros() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsedMicroseconds;
  }

  static int _systemMicros() => DateTime.now().microsecondsSinceEpoch;

  int get monotonicMicros => _monotonic();

  int get sampleCount => _offsets.length;

  int serverMicrosAt(int monotonicMicros) => monotonicMicros + _offsetMicros;

  bool detectSuspend() {
    final jump = _wall() - _monotonic() - _wallMinusMonotonic;
    if (jump.abs() < _suspendThresholdMicros) return false;
    _offsetMicros += jump;
    _wallMinusMonotonic += jump;
    clearSamples();
    return true;
  }

  void addSample({
    required int sentMicros,
    required int receivedMicros,
    required int serverReceivedMicros,
    required int serverSentMicros,
  }) {
    detectSuspend();
    _wallMinusMonotonic = _wall() - _monotonic();
    _offsets.add(((serverReceivedMicros - sentMicros) + (serverSentMicros - receivedMicros)) ~/ 2);
    _delays.add((receivedMicros - sentMicros) - (serverSentMicros - serverReceivedMicros));
    if (_offsets.length > _window) {
      _offsets.removeAt(0);
      _delays.removeAt(0);
    }
    var best = 0;
    for (var index = 1; index < _delays.length; index++) {
      if (_delays[index] < _delays[best]) best = index;
    }
    _offsetMicros = _offsets[best];
  }

  void clearSamples() {
    _offsets.clear();
    _delays.clear();
  }
}

class DriftCorrector {
  static const maxSpeedChange = 0.03;
  static const _deadbandMicros = 15000;
  static const _settledMicros = 5000;
  static const _seekThresholdMicros = 1000000;
  static const _correctionSeconds = 4.0;
  static const _minSpeedStep = 0.005;
  static const _maxSeekLeadMicros = 500000;

  double _speed = 1.0;
  int seekLeadMicros = 0;
  bool _correcting = false;

  double get speed => _speed;

  bool needsSeek(int errorMicros) => errorMicros.abs() > _seekThresholdMicros;

  double? speedFor(int errorMicros) {
    final magnitude = errorMicros.abs();
    _correcting = _correcting ? magnitude > _settledMicros : magnitude > _deadbandMicros;
    final target = _correcting
        ? 1.0 -
              (errorMicros / Duration.microsecondsPerSecond / _correctionSeconds).clamp(-maxSpeedChange, maxSpeedChange)
        : 1.0;
    if (target == _speed || (target != 1.0 && (target - _speed).abs() < _minSpeedStep)) return null;
    _speed = target;
    return target;
  }

  void learnSeek(int errorAfterSeekMicros) {
    seekLeadMicros = (seekLeadMicros - errorAfterSeekMicros ~/ 2).clamp(0, _maxSeekLeadMicros);
  }

  void reset() {
    _speed = 1.0;
    _correcting = false;
  }
}

typedef ServerSentEvent = ({String event, String data});

Stream<ServerSentEvent> parseServerSentEvents(Stream<String> lines) async* {
  var event = "message";
  final data = StringBuffer();
  await for (final line in lines) {
    if (line.isEmpty) {
      if (data.isNotEmpty) yield (event: event, data: data.toString());
      event = "message";
      data.clear();
    } else if (line.startsWith("event:")) {
      event = line.substring(6).trim();
    } else if (line.startsWith("data:")) {
      if (data.isNotEmpty) data.write("\n");
      data.write(line.substring(5).trimLeft());
    }
  }
}
