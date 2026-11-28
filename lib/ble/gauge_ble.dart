// All Bluetooth code lives in this file, so the BLE package can be swapped
// later without touching the screens.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:universal_ble/universal_ble.dart';

import '../models/gauge_models.dart';

/// Must match the UUIDs in the firmware.
class GaugeUuids {
  static const service = '6a1f0001-3c2d-4b8e-9f10-7e5a2c9d4b01';
  static const config = '6a1f0002-3c2d-4b8e-9f10-7e5a2c9d4b01';
  static const command = '6a1f0003-3c2d-4b8e-9f10-7e5a2c9d4b01';
  static const status = '6a1f0004-3c2d-4b8e-9f10-7e5a2c9d4b01';
  static const otaCtl = '6a1f0005-3c2d-4b8e-9f10-7e5a2c9d4b01';
  static const otaData = '6a1f0006-3c2d-4b8e-9f10-7e5a2c9d4b01';
}

/// Bluetooth library: universal_ble (BSD-3 licence, free for commercial use).

/// A gauge seen while scanning.
class FoundGauge {
  final String id; // the phone's ID for the gauge (its Bluetooth address on Android)
  final String name;
  final int rssi;
  FoundGauge(this.id, this.name, this.rssi);
}

class GaugeScanner {
  // universal_ble reports each advertisement on its own, so the list of
  // gauges seen during this scan is kept here.
  static final Map<String, FoundGauge> _found = {};
  static final _resultsCtl = StreamController<List<FoundGauge>>.broadcast();
  static final _scanningCtl = StreamController<bool>.broadcast();
  static StreamSubscription<BleDevice>? _scanSub;
  static Timer? _scanTimer;
  static bool _scanning = false;

  static Stream<List<FoundGauge>> get results async* {
    yield _found.values.toList();
    yield* _resultsCtl.stream;
  }

  static Stream<bool> get isScanning async* {
    yield _scanning;
    yield* _scanningCtl.stream;
  }

  /// true = Bluetooth on and permitted.
  static Stream<bool> get adapterReady async* {
    await _ensurePermissions(); // availability reads "unauthorized" until allowed
    try {
      yield (await UniversalBle.getBluetoothAvailabilityState()) ==
          AvailabilityState.poweredOn;
    } catch (_) {
      yield false;
    }
    yield* UniversalBle.availabilityStream
        .map((s) => s == AvailabilityState.poweredOn);
  }

  static void _setScanning(bool v) {
    _scanning = v;
    _scanningCtl.add(v);
  }

  // Asks for the Bluetooth permissions the first time. No location needed:
  // the manifest says the scan is never used for location. Shared, so two
  // callers at start-up don't open two permission dialogs.
  static Future<void>? _perm;
  static Future<void> _ensurePermissions() {
    final p = _perm ??=
        UniversalBle.requestPermissions(withAndroidFineLocation: false);
    // If refused, ask again next time.
    p.catchError((_) {
      _perm = null;
    });
    return p.catchError((_) {});
  }

  static Future<void> start() async {
    await stop();
    await _ensurePermissions();

    _found.clear();
    _resultsCtl.add(const []);
    _scanSub = UniversalBle.scanStream.listen((d) {
      final n = d.name ?? '';
      _found[d.deviceId] = FoundGauge(d.deviceId, n.isNotEmpty ? n : d.deviceId, d.rssi ?? 0);
      _resultsCtl.add(_found.values.toList());
    });
    await UniversalBle.startScan(
      scanFilter: ScanFilter(withServices: [GaugeUuids.service]),
    );
    _setScanning(true);
    _scanTimer = Timer(const Duration(seconds: 8), stop);
  }

  static Future<void> stop() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    await _scanSub?.cancel();
    _scanSub = null;
    if (_scanning) {
      try {
        await UniversalBle.stopScan();
      } catch (_) {}
      _setScanning(false);
    }
  }

  static Future<void> turnOn() async {
    try {
      await UniversalBle.enableBluetooth();
    } catch (_) {}
  }
}

/// The connected gauge: settings, live status, and commands.
class GaugeConnection extends ChangeNotifier {
  String? _id; // connected gauge
  bool _hasOta = false;
  int _mtu = 23;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<Uint8List>? _statusSub;

  String name = '';
  bool connected = false;
  String? error;
  GaugeConfig? config;
  GaugeStatus? status;

  int _lastRev = -1;
  bool _readingCfg = false;

  Future<void> _write(String char, List<int> data, {Duration? timeout}) =>
      UniversalBle.write(_id!, GaugeUuids.service, char, Uint8List.fromList(data),
          timeout: timeout);

  Future<bool> connect(FoundGauge g) async {
    await disconnect();
    final id = g.id;
    _id = id;
    name = g.name;
    error = null;
    notifyListeners();

    try {
      await UniversalBle.connect(id, timeout: const Duration(seconds: 15));

      final services = await UniversalBle.discoverServices(id);
      final want = BleUuidParser.string(GaugeUuids.service);
      final svc = services.firstWhere(
        (s) => s.uuid == want,
        orElse: () => throw Exception('Gauge service not found'),
      );
      final have = svc.characteristics.map((c) => c.uuid).toSet();
      bool has(String u) => have.contains(BleUuidParser.string(u));
      if (!has(GaugeUuids.config) || !has(GaugeUuids.command) || !has(GaugeUuids.status)) {
        throw Exception('Gauge firmware is missing a characteristic (update the firmware)');
      }
      _hasOta = has(GaugeUuids.otaCtl) && has(GaugeUuids.otaData);

      // Big packets, so a firmware chunk or several commands fit in one write.
      try {
        _mtu = await UniversalBle.requestMtu(id, 517);
      } catch (_) {
        _mtu = 23;
      }

      // Ask Android for the fastest connection interval (~7.5-15 ms instead
      // of ~50 ms), so each command gets through quickly.
      try {
        await UniversalBle.requestConnectionPriority(
            id, BleConnectionPriority.highPerformance);
      } catch (_) {}

      _statusSub = UniversalBle.characteristicValueStream(id, GaugeUuids.status,
              serviceId: GaugeUuids.service)
          .listen(_onStatus);
      await UniversalBle.subscribeNotifications(id, GaugeUuids.service, GaugeUuids.status);
      await refreshConfig();

      _connSub = UniversalBle.connectionStream(id).listen((isConn) {
        if (!isConn && connected) {
          _cleanup();
          error = 'Gauge disconnected';
          notifyListeners();
        }
      });

      connected = true;
      notifyListeners();
      return true;
    } catch (e) {
      error = e.toString();
      try {
        await UniversalBle.disconnect(id);
      } catch (_) {}
      _cleanup();
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    final id = _id;
    _cleanup();
    if (id != null) {
      try {
        await UniversalBle.disconnect(id);
      } catch (_) {}
    }
    notifyListeners();
  }

  void _cleanup() {
    _statusSub?.cancel();
    _connSub?.cancel();
    _statusSub = null;
    _connSub = null;
    _id = null;
    _hasOta = false;
    _mtu = 23;
    connected = false;
    config = null;
    status = null;
    _lastRev = -1;
    _readingCfg = false;
    _queue.clear();
    _pendingJog = 0;
    _pendingRpm = null;
    _sending = false;
  }

  void _onStatus(List<int> value) {
    try {
      final m = jsonDecode(utf8.decode(value)) as Map<String, dynamic>;
      status = GaugeStatus.fromJson(m);
      if (status!.rev != _lastRev) refreshConfig();
      notifyListeners();
    } catch (_) {
      // partial / garbled packet: ignore, another comes in 100 ms
    }
  }

  Future<void> refreshConfig() async {
    final id = _id;
    if (id == null || _readingCfg) return;
    _readingCfg = true;
    try {
      final v = await UniversalBle.read(id, GaugeUuids.service, GaugeUuids.config);
      final m = jsonDecode(utf8.decode(v)) as Map<String, dynamic>;
      config = GaugeConfig.fromJson(m);
      _lastRev = config!.rev;
      notifyListeners();
    } catch (e) {
      debugPrint('config read failed: $e');
    } finally {
      _readingCfg = false;
    }
  }

  // ------------------------------------------------------------ sending
  //
  // Only one write is ever in flight. While it's going, new commands wait
  // here and are merged:
  //   - nudges add up into a single "jog" (10 taps of +0.2 = "jog 2.00")
  //   - simulated RPM keeps only the latest value
  //   - everything else is kept in order
  // When the write finishes, everything waiting goes out together in one
  // multi-line write. So the gauge can never fall behind, however fast you tap.

  final List<String> _queue = [];
  double _pendingJog = 0;
  String? _pendingRpm;
  bool _sending = false;

  /// Send one or more console commands, e.g. "set speed 300" or
  /// "cal clear\ncal add 0 0\ncal add 7000 345".
  Future<void> send(String cmd) {
    _queue.addAll(cmd.split('\n').where((l) => l.trim().isNotEmpty));
    _pendingRpm = null; // a button press replaces any half-sent slider value
    return _pump();
  }

  /// Resolves once every queued command and nudge has been written, plus a
  /// little time for a fresh status (sent 10x a second) to arrive.
  Future<void> settle() async {
    final t0 = DateTime.now();
    while ((_sending || _queue.isNotEmpty || _pendingJog.abs() >= 0.005) &&
        DateTime.now().difference(t0).inSeconds < 3) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
    await Future.delayed(const Duration(milliseconds: 250));
  }

  /// Nudge the needle. Rapid taps are added together.
  void jog(double deg) {
    _pendingJog += deg;
    _pump();
  }

  /// Simulated RPM from the slider. Only the newest value is sent.
  void simulate(int rpm) {
    _pendingRpm = 'rpm $rpm';
    _pump();
  }

  Future<void> _pump() async {
    if (_sending) return;
    _sending = true;
    try {
      while (true) {
        if (_id == null) break;

        final lines = <String>[];
        if (_pendingJog.abs() >= 0.005) {
          lines.add('jog ${_pendingJog.toStringAsFixed(2)}');
        }
        _pendingJog = 0;
        // The gauge's command queue holds 16 lines; stay under that.
        // A single write can be at most 512 bytes; stay well under.
        var bytes = lines.fold<int>(0, (n, l) => n + l.length + 1);
        while (_queue.isNotEmpty && lines.length < 12 &&
            (lines.isEmpty || bytes + _queue.first.length + 1 <= 480)) {
          bytes += _queue.first.length + 1;
          lines.add(_queue.removeAt(0));
        }
        if (_pendingRpm != null && lines.length < 12) {
          lines.add(_pendingRpm!);
          _pendingRpm = null;
        }
        if (lines.isEmpty) break;

        final data = utf8.encode(lines.join('\n'));
        try {
          // Android splits a write longer than one packet automatically.
          await _write(GaugeUuids.command, data);
        } catch (e) {
          error = 'Send failed: $e';
          notifyListeners();
          break;
        }
      }
    } finally {
      _sending = false;
    }
  }

  // ------------------------------------------------------------ OTA

  /// Firmware 0.5.0 and later can be updated over Bluetooth.
  bool get otaSupported => _id != null && _hasOta;

  void _checkOtaError() {
    final s = status;
    if (s != null && s.ota == 3) {
      throw Exception('Gauge rejected the update: ${s.otaErr}');
    }
  }

  /// Send a firmware .bin to the gauge. Each chunk is acknowledged by the
  /// gauge after it's written to flash, so it can't be overrun. When the
  /// gauge confirms, it reboots into the new firmware (and disconnects).
  Future<void> updateFirmware(Uint8List bin, void Function(double) onProgress) async {
    if (!otaSupported) {
      throw Exception('This gauge firmware has no Bluetooth update support. Flash it once over USB.');
    }
    try {
      await _write(GaugeUuids.otaCtl, utf8.encode('begin ${bin.length}'));
      await Future.delayed(const Duration(milliseconds: 250)); // let a fresh status arrive
      _checkOtaError();

      final chunk = (_mtu - 3).clamp(20, 509).toInt();
      var n = 0;
      for (var off = 0; off < bin.length; off += chunk) {
        if (!connected) throw Exception('Gauge disconnected');
        final end = math.min(off + chunk, bin.length);
        await _write(GaugeUuids.otaData, bin.sublist(off, end));
        if (++n % 16 == 0) {
          _checkOtaError();
          onProgress(end / bin.length);
        }
      }
      onProgress(1);

      await _write(GaugeUuids.otaCtl, utf8.encode('end'),
          timeout: const Duration(seconds: 30)); // gauge verifies the image here
      final t0 = DateTime.now();
      while (DateTime.now().difference(t0).inSeconds < 15) {
        if (status?.ota == 2) return;
        _checkOtaError();
        await Future.delayed(const Duration(milliseconds: 100));
      }
      throw Exception('Gauge did not confirm the update');
    } catch (_) {
      try {
        if (_id != null) await _write(GaugeUuids.otaCtl, utf8.encode('abort'));
      } catch (_) {}
      rethrow;
    }
  }

  /// "set <key> <value>" with sensible number formatting.
  Future<void> set(String key, num value) {
    final s = value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(2);
    return send('set $key $s');
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }
}
