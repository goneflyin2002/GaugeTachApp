import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ble/gauge_ble.dart';
import '../models/gauge_models.dart';
import '../ota/firmware_release.dart';
import '../widgets/dial.dart';
import '../widgets/settings.dart';
import 'ota_screen.dart';

class GaugeScreen extends StatefulWidget {
  const GaugeScreen({super.key});

  @override
  State<GaugeScreen> createState() => _GaugeScreenState();
}

class _GaugeScreenState extends State<GaugeScreen> {
  bool _leaving = false;
  FirmwareRelease? _latest;
  bool _offered = false;

  @override
  void initState() {
    super.initState();
    _checkForUpdate();
  }

  // Like STOMP: quietly check for newer firmware each time a gauge connects.
  Future<void> _checkForUpdate() async {
    final rel = await FirmwareRelease.fetchLatest();
    if (!mounted || rel == null) return;
    setState(() => _latest = rel);
  }

  void _openOta() {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => OtaScreen(latest: _latest)));
  }

  @override
  Widget build(BuildContext context) {
    final conn = context.watch<GaugeConnection>();

    // Gauge dropped off: go back to the scan list (unless we're already leaving).
    if (!conn.connected && !_leaving) {
      _leaving = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !(ModalRoute.of(context)?.isActive ?? false)) return;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(conn.error ?? 'Disconnected')));
        Navigator.of(context).popUntil((r) => r.isFirst);
      });
    }

    final fw = conn.config?.fw;
    final updateAvailable =
        conn.otaSupported && _latest != null && fw != null && _latest!.isNewerThan(fw);

    // Offer the update once per connection.
    if (updateAvailable && !_offered) {
      _offered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Firmware ${_latest!.version} is available'),
          action: SnackBarAction(label: 'View', onPressed: _openOta),
          duration: const Duration(seconds: 8),
        ));
      });
    }

    final cfg = conn.config;
    final st = conn.status;

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(conn.name),
          actions: [
            IconButton(
              tooltip: 'Firmware update',
              onPressed: _openOta,
              icon: Badge(
                isLabelVisible: updateAvailable,
                child: const Icon(Icons.system_update),
              ),
            ),
          ],
          bottom: const TabBar(tabs: [
            Tab(text: 'Live'),
            Tab(text: 'Setup'),
            Tab(text: 'Needle'),
            Tab(text: 'Calibrate'),
          ]),
        ),
        body: cfg == null
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [
                _LiveTab(cfg: cfg, st: st),
                _SetupTab(cfg: cfg, st: st),
                _NeedleTab(cfg: cfg),
                _CalTab(cfg: cfg, st: st),
              ]),
        bottomNavigationBar: _SaveBar(unsaved: st?.unsaved ?? false),
      ),
    );
  }
}

// ---------------------------------------------------------------- Save bar

class _SaveBar extends StatelessWidget {
  final bool unsaved;
  const _SaveBar({required this.unsaved});

  @override
  Widget build(BuildContext context) {
    if (!unsaved) return const SizedBox.shrink();
    final conn = context.read<GaugeConnection>();
    return SafeArea(
      child: Material(
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            const Expanded(child: Text('Changes are active but not saved')),
            FilledButton.icon(
              onPressed: () => conn.send('save'),
              icon: const Icon(Icons.save),
              label: const Text('Save to gauge'),
            ),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Live

class _LiveTab extends StatefulWidget {
  final GaugeConfig cfg;
  final GaugeStatus? st;
  const _LiveTab({required this.cfg, required this.st});

  @override
  State<_LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<_LiveTab> {
  double? _sim; // slider position while dragging

  // The connection only ever sends the newest value, so no throttling needed.
  void _sendSim(GaugeConnection conn, double v, {bool force = false}) =>
      conn.simulate(v.round());

  @override
  Widget build(BuildContext context) {
    final conn = context.read<GaugeConnection>();
    final cfg = widget.cfg;
    final st = widget.st;
    final full = cfg.maxRpm;
    final lo = cfg.minRpm < full ? cfg.minRpm : 0.0;

    String state;
    if (st == null) {
      state = 'Waiting for gauge…';
    } else if (st.parked) {
      state = 'Ignition off – needle parked';
    } else if (st.busy) {
      state = st.homed ? 'Sweeping…' : 'Homing…';
    } else if (!st.homed) {
      state = 'Not homed';
    } else if (st.hold) {
      state = 'Needle held (manual)';
    } else if (st.simulating) {
      state = 'Simulating ${st.sim} rpm';
    } else {
      state = 'Live input';
    }

    final simValue = (_sim ?? (st?.simulating == true ? st!.sim.toDouble() : lo))
        .clamp(lo, full)
        .toDouble();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: GaugeDial(
              config: cfg,
              needleDeg: st?.needle ?? 0,
              readout: st?.rpm ?? 0,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(child: Chip(label: Text(state))),
        const SectionHeader('Test the needle'),
        Row(children: [
          const SizedBox(width: 16),
          Text('Simulate', style: Theme.of(context).textTheme.bodyMedium),
          Expanded(
            child: Slider(
              value: simValue,
              min: lo,
              max: full,
              divisions: ((full - lo) / 50).round().clamp(1, 1000).toInt(),
              label: '${simValue.round()}',
              onChanged: (v) {
                setState(() => _sim = v);
                _sendSim(conn, v);
              },
              onChangeEnd: (v) {
                _sendSim(conn, v, force: true);
                setState(() => _sim = null);
              },
            ),
          ),
        ]),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            OutlinedButton.icon(
                onPressed: () => conn.send('live'),
                icon: const Icon(Icons.sensors),
                label: const Text('Real input')),
            OutlinedButton.icon(
                onPressed: () => conn.send('sweep'),
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Sweep')),
            OutlinedButton.icon(
                onPressed: () => conn.send('home'),
                icon: const Icon(Icons.home),
                label: const Text('Home')),
          ],
        ),
        if (st != null) ...[
          const SectionHeader('Tach input'),
          _SignalTile(st: st),
        ],
        const SizedBox(height: 24),
        if (st != null)
          Text(
            'Needle ${st.needle.toStringAsFixed(1)}°   target ${st.target.toStringAsFixed(1)}°   '
            'input ${st.raw.toStringAsFixed(0)} rpm\n'
            'Firmware ${cfg.fw} · ${cfg.driver}',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- Setup

class _SetupTab extends StatelessWidget {
  final GaugeConfig cfg;
  final GaugeStatus? st;
  const _SetupTab({required this.cfg, required this.st});

  static const _cylinders = [1, 2, 3, 4, 5, 6, 8, 10, 12];

  @override
  Widget build(BuildContext context) {
    final conn = context.read<GaugeConnection>();
    final cyl = (cfg.ppr * 2).round();
    final isStd = _cylinders.contains(cyl) && (cfg.ppr * 2 - cyl).abs() < 0.01;

    return ListView(children: [
      const SectionHeader('Engine'),
      ListTile(
        title: const Text('Cylinders (4-stroke)'),
        subtitle: Text('${cfg.ppr.toStringAsFixed(2)} pulses per revolution'),
        trailing: DropdownButton<int>(
          value: isStd ? cyl : null,
          hint: const Text('Custom'),
          items: [
            for (final c in _cylinders) DropdownMenuItem(value: c, child: Text('$c')),
          ],
          onChanged: (c) {
            if (c != null) conn.set('ppr', c / 2);
          },
        ),
      ),
      NumberSetting(
        label: 'Pulses per revolution',
        help: 'For MSD / tach adapters, 2-strokes, or an alternator W terminal (diesels)',
        value: cfg.ppr,
        decimals: 2,
        min: 0.25,
        max: 64,
        onChanged: (v) => conn.set('ppr', v),
      ),
      NumberSetting(
        label: 'Ignore pulses above',
        help: 'Rejects points bounce and coil ringing',
        value: cfg.maxInputRpm,
        unit: 'rpm',
        min: 1000,
        max: 20000,
        onChanged: (v) => conn.set('maxrpm', v),
      ),
      NumberSetting(
        label: 'Smoothing',
        help: 'Higher = steadier, slower needle',
        value: cfg.filterMs,
        unit: 'ms',
        min: 0,
        max: 2000,
        onChanged: (v) => conn.set('filter', v),
      ),
      const SectionHeader('Dial'),
      NumberSetting(
        label: 'Min RPM',
        help: 'The first mark on the dial (the zero mark). Usually 0',
        value: cfg.minRpm,
        unit: 'rpm',
        min: 0,
        max: cfg.maxRpm - 100,
        onChanged: (v) => _changeRange(context, conn, cfg, min: v),
      ),
      NumberSetting(
        label: 'Max RPM',
        help: 'The last mark on the dial',
        value: cfg.maxRpm,
        unit: 'rpm',
        min: cfg.minRpm + 100,
        max: 30000,
        onChanged: (v) => _changeRange(context, conn, cfg, max: v),
      ),
      NumberSetting(
        label: 'Needle sweep',
        help: 'Degrees from the Min to the Max mark',
        value: cfg.sweep,
        unit: '°',
        decimals: 1,
        min: 10,
        max: 359,
        onChanged: (v) => _changeSweep(context, conn, cfg, v),
      ),
      SwitchListTile(
        title: const Text('Sweep at power-up'),
        value: cfg.wakeSweep,
        onChanged: (v) => conn.set('wake', v ? 1 : 0),
      ),
      if (cfg.hasIgnSense) ...[
        const SectionHeader('Ignition'),
        SwitchListTile(
          title: const Text('Park needle when ignition turns off'),
          subtitle: Text(
            'Needs ignition sense wired to D9. '
            'Ignition now: ${st == null ? '–' : (st!.ignOn ? 'ON' : 'OFF')}'
            '${st?.parked == true ? ' (parked)' : ''}',
          ),
          value: cfg.ignSense,
          onChanged: (v) => conn.set('ign', v ? 1 : 0),
        ),
      ],
    ]);
  }
}

// ---------------------------------------------------------------- Needle

class _NeedleTab extends StatelessWidget {
  final GaugeConfig cfg;
  const _NeedleTab({required this.cfg});

  @override
  Widget build(BuildContext context) {
    final conn = context.read<GaugeConnection>();
    return ListView(children: [
      const SectionHeader('Motion'),
      NumberSetting(
        label: 'Top speed',
        value: cfg.speed,
        unit: '°/s',
        min: 10,
        max: 1000,
        onChanged: (v) => conn.set('speed', v),
      ),
      NumberSetting(
        label: 'Acceleration',
        value: cfg.accel,
        unit: '°/s²',
        min: 50,
        max: 20000,
        onChanged: (v) => conn.set('accel', v),
      ),
      NumberSetting(
        label: 'Deadband',
        help: 'Ignore changes smaller than this',
        value: cfg.deadband,
        unit: '°',
        decimals: 2,
        min: 0,
        max: 5,
        onChanged: (v) => conn.set('deadband', v),
      ),
      ListTile(
        title: const Text('Step-loss test'),
        subtitle: const Text('Sweeps 10 times. The needle should end exactly on 0.'),
        trailing: OutlinedButton(
            onPressed: () => conn.send('sweep 10'), child: const Text('Run')),
      ),
      const SectionHeader('Motor'),
      NumberSetting(
        label: 'Drive strength',
        value: cfg.drivePct.toDouble(),
        unit: '%',
        min: 10,
        max: 100,
        onChanged: (v) => conn.set('drive', v.round()),
      ),
      SwitchListTile(
        title: const Text('Reverse direction'),
        subtitle: const Text('Re-homes the needle'),
        value: cfg.invert,
        onChanged: (v) => conn.set('invert', v ? 1 : 0),
      ),
      const SectionHeader('Homing'),
      NumberSetting(
        label: 'Home speed',
        value: cfg.homeSpeed,
        unit: '°/s',
        min: 20,
        max: 600,
        onChanged: (v) => conn.set('homespeed', v),
      ),
      NumberSetting(
        label: 'Overtravel',
        help: 'Extra drive past full sweep to be sure it hits the stop',
        value: cfg.overtravel,
        unit: '°',
        min: 0,
        max: 60,
        onChanged: (v) => conn.set('overtravel', v),
      ),
      NumberSetting(
        label: 'Zero mark above stop',
        help: 'Easier to set with "Zero mark" on the Calibrate tab',
        value: cfg.zeroOffset,
        unit: '°',
        decimals: 2,
        min: -30,
        max: 60,
        onChanged: (v) => conn.set('zerooffset', v),
      ),
    ]);
  }
}

// ---------------------------------------------------------------- Calibrate

/// Replace the gauge's whole calibration table in one write. The first point
/// (Min RPM) is always the zero mark at 0°.
String calCommands(List<CalPoint> pts) {
  final sorted = [...pts]..sort((a, b) => a.value.compareTo(b.value));
  return [
    'cal clear',
    for (var i = 0; i < sorted.length; i++)
      'cal add ${sorted[i].value.round()} ${(i == 0 ? 0.0 : sorted[i].deg).toStringAsFixed(2)}',
  ].join('\n');
}

/// Min / Max RPM changed on the Setup tab: move the end points and drop any
/// points that no longer fit between them.
Future<void> _changeRange(BuildContext context, GaugeConnection conn, GaugeConfig cfg,
    {double? min, double? max}) async {
  final lo = min ?? cfg.minRpm, hi = max ?? cfg.maxRpm;
  if (hi - lo < 100) return;
  final inner = cfg.cal.length > 2 ? cfg.cal.sublist(1, cfg.cal.length - 1) : <CalPoint>[];
  final keep = inner.where((p) => p.value > lo && p.value < hi).toList();
  final dropped = inner.length - keep.length;
  if (dropped > 0) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove calibration points?'),
        content: Text('$dropped calibration point${dropped == 1 ? '' : 's'} '
            'would be outside ${lo.round()}–${hi.round()} rpm and will be removed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
  }
  // A new Max goes to the end of the sweep; an unchanged one keeps its fine-tuning.
  final hiDeg = (max == null && cfg.cal.length >= 2) ? cfg.cal.last.deg : cfg.sweep;
  await conn.send(calCommands([CalPoint(lo, 0), ...keep, CalPoint(hi, hiDeg)]));
}

/// Sweep changed: the old angles no longer fit, so offer a straight line.
Future<void> _changeSweep(
    BuildContext context, GaugeConnection conn, GaugeConfig cfg, double sweep) async {
  final straight = calCommands([CalPoint(cfg.minRpm, 0), CalPoint(cfg.maxRpm, sweep)]);
  if (cfg.cal.length <= 2) {
    await conn.send('set sweep ${sweep.toStringAsFixed(1)}\n$straight');
    return;
  }
  final reset = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Reset calibration?'),
      content: const Text('Your calibration points were set for the old sweep. '
          'Reset them to a straight line from Min to Max RPM?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep points')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reset')),
      ],
    ),
  );
  if (reset == null) return;
  await conn.send('set sweep ${sweep.toStringAsFixed(1)}${reset ? '\n$straight' : ''}');
}

class _CalTab extends StatefulWidget {
  final GaugeConfig cfg;
  final GaugeStatus? st;
  const _CalTab({required this.cfg, required this.st});

  @override
  State<_CalTab> createState() => _CalTabState();
}

class _CalTabState extends State<_CalTab> {
  static const _maxPoints = 8; // firmware limit, Min and Max included

  late final GaugeConnection _conn;
  bool _adjusting = false;
  bool _zero = false; // adjusting the zero mark (Min RPM) rather than a point
  double _rpm = 0; // point being adjusted
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _conn = context.read<GaugeConnection>();
  }

  @override
  void dispose() {
    // Left the tab mid-adjustment: give the needle back to the real input.
    if (_adjusting) _conn.send('live');
    super.dispose();
  }

  GaugeConfig get cfg => widget.cfg;

  void _msg(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  bool _canMove() {
    final st = widget.st;
    if (st == null) return false;
    if (st.parked) {
      _msg('Ignition is off – turn the key on first.');
      return false;
    }
    if (!st.homed || st.busy) {
      _msg('Wait for the needle to finish homing.');
      return false;
    }
    return true;
  }

  void _startZero() {
    if (!_canMove()) return;
    setState(() {
      _adjusting = true;
      _zero = true;
      _rpm = cfg.minRpm;
    });
    _conn.send('goto 0');
  }

  void _startPoint(double rpm) {
    if (!_canMove()) return;
    if ((rpm - cfg.minRpm).abs() < 0.5) {
      _startZero();
      return;
    }
    setState(() {
      _adjusting = true;
      _zero = false;
      _rpm = rpm;
    });
    // Where the gauge shows this reading now, like the simulate slider.
    _conn.send('rpm ${rpm.round()}');
  }

  Future<void> _addPoint() async {
    final lo = cfg.minRpm, hi = cfg.maxRpm;
    final v = await askNumber(context,
        title: 'Calibrate at (rpm)',
        initial: ((lo + hi) / 2 / 500).round() * 500.0,
        unit: 'rpm',
        min: lo,
        max: hi);
    if (v == null || !mounted) return;
    final exists = cfg.cal.any((p) => (p.value - v).abs() < 0.5);
    if (!exists && cfg.cal.length >= _maxPoints) {
      _msg('The gauge holds $_maxPoints points (Min and Max included). Remove one first.');
      return;
    }
    _startPoint(v.roundToDouble());
  }

  Future<void> _ok() async {
    setState(() => _busy = true);
    try {
      await _conn.settle(); // let the last nudges arrive and the status catch up
      if (_zero) {
        await _conn.send('setzero\nlive');
      } else {
        final deg = _conn.status?.target;
        if (deg == null) return;
        final pts = cfg.cal.where((p) => (p.value - _rpm).abs() > 0.5).toList()
          ..add(CalPoint(_rpm, deg));
        await _conn.send('${calCommands(pts)}\nlive');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _adjusting = false;
        });
      }
    }
  }

  void _cancel() {
    _conn.send('live');
    setState(() => _adjusting = false);
  }

  Widget _adjustPanel(BuildContext context) {
    final st = widget.st;
    final t = Theme.of(context).textTheme;
    final what = _zero ? 'the ${_rpm.round()} (zero) mark' : 'the ${_rpm.round()} rpm mark';
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Text(_zero ? 'Zero mark' : 'Calibrating ${_rpm.round()} rpm', style: t.titleLarge),
          const SizedBox(height: 8),
          Text('Nudge the needle until it points exactly at $what, then tap OK.',
              textAlign: TextAlign.center),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final j in const [-1.0, -0.2, 0.2, 1.0])
                OutlinedButton(
                  onPressed: _busy ? null : () => _conn.jog(j),
                  child: Text('${j > 0 ? '+' : ''}${j.toStringAsFixed(1)}°'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text('Needle at ${st?.target.toStringAsFixed(1) ?? '–'}°', style: t.bodyMedium),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: _busy ? null : _cancel, child: const Text('Cancel')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy ? null : _ok,
              child: _busy
                  ? const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('OK'),
            ),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pts = cfg.cal;
    if (_adjusting) {
      return ListView(children: [_adjustPanel(context)]);
    }
    return Scaffold(
      body: ListView(children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text(
            'Set the zero mark first, then add a point for each mark you want '
            'exact. The needle goes to where the gauge shows that reading now; '
            'nudge it onto the mark and tap OK. Points must be between Min and '
            'Max RPM (Setup tab). Tap a point to redo it.',
          ),
        ),
        const SectionHeader('Zero mark'),
        ListTile(
          title: Text('${cfg.minRpm.round()} rpm (Min RPM)'),
          subtitle: const Text('Where the needle sits at and below Min RPM'),
          trailing: FilledButton.tonal(onPressed: _startZero, child: const Text('Set')),
        ),
        const SectionHeader('Points'),
        for (var i = 1; i < pts.length; i++)
          ListTile(
            title: Text('${pts[i].value.round()} rpm${i == pts.length - 1 ? ' (Max RPM)' : ''}'),
            onTap: () => _startPoint(pts[i].value),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${pts[i].deg.toStringAsFixed(1)}°',
                  style: Theme.of(context).textTheme.titleMedium),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Remove',
                // Min and Max are the dial's ends: change them on the Setup tab.
                onPressed: i == pts.length - 1
                    ? null
                    : () => _conn.send(calCommands(pts.where((q) => q != pts[i]).toList())),
              ),
            ]),
          ),
        if (pts.length >= _maxPoints)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Maximum of 8 points, Min and Max included.'),
          ),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: () => _conn.send(calCommands(
                [CalPoint(cfg.minRpm, 0), CalPoint(cfg.maxRpm, cfg.sweep)])),
            child: const Text('Reset to a straight line'),
          ),
        ),
        const SizedBox(height: 80),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addPoint,
        icon: const Icon(Icons.add),
        label: const Text('Add point'),
      ),
    );
  }
}

// ---------------------------------------------------------------- Signal

class _SignalTile extends StatelessWidget {
  final GaugeStatus st;
  const _SignalTile({required this.st});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Older firmware (before 0.7.3) only sends the raw count.
    if (st.signal < 0) {
      return ListTile(
        title: const Text('Noise pulses rejected'),
        trailing: Text('${st.rejected}', style: Theme.of(context).textTheme.titleMedium),
      );
    }
    final (String label, String help, Color color) = switch (st.signal) {
      1 => ('Good', 'Clean tach signal.', const Color(0xFF43A047)),
      2 => ('Noisy', 'Some interference is getting in; the reading is still filtered. '
          'Check the tach wire routing and ground.', const Color(0xFFFFB300)),
      3 => ('Bad', 'Lots of interference on the tach wire. Check the routing (away from '
          'plug leads and the coil), the ground, and the capacitor at D10.', scheme.error),
      _ => ('No signal', 'No sparks arriving (engine stopped?).', scheme.onSurfaceVariant),
    };
    return ListTile(
      title: const Text('Signal'),
      subtitle: Text(help),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 12, color: color),
        const SizedBox(width: 8),
        Text(label, style: Theme.of(context).textTheme.titleMedium),
      ]),
    );
  }
}
