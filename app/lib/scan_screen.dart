import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:ppg_camera/ppg_camera.dart';
import 'package:uuid/uuid.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'capture_validation.dart';
import 'config.dart';
import 'diary_screen.dart' show MealDetailsPicker, guessMealType;
import 'format.dart';
import 'pending_queue.dart';
import 'result_view.dart';
import 'signal_monitor.dart';
import 'theme.dart';
import 'waveform.dart';
import 'widgets.dart';

const scanSeconds = 35;

class ScanScreen extends StatefulWidget {
  final String initialTag;
  final String? compareTo; // e.g. the pre-Vajrasana scan id
  final String? mealId; // scan after an already logged meal
  final String? intervention; // e.g. 'Vajrasana' for Post-Intervention
  const ScanScreen(
      {super.key,
      this.initialTag = 'Baseline',
      this.compareTo,
      this.mealId,
      this.intervention});
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

enum Phase { init, blocked, ready, recording, uploading, done }

class _ScanScreenState extends State<ScanScreen> {
  SignalMonitor _mon = SignalMonitor();
  final _meal = TextEditingController();
  StreamSubscription<PpgBatch>? _sub;
  Phase _phase = Phase.init;
  late String _tag = widget.initialTag;
  final Set<String> _ctx = {};
  final _notes = TextEditingController();
  late String? _mealId = widget.mealId; // existing meal; null = type a new one
  String? _mealType = guessMealType();
  final Set<String> _mealDesc = {};
  List<Map<String, dynamic>> _recentMeals = const [];
  late String _intervention = widget.intervention ?? 'Vajrasana';
  String _status = 'Starting camera…';
  String? _capsText;
  String? _error;
  Map<String, dynamic>? _result;
  Map<String, dynamic>? _startInfo;
  int _iso = 0, _expNs = 0, _frameNs = 0;
  bool _locked = false;
  double _fpsLive = 0;
  int _fpsCount = 0;
  double _fpsT0 = 0;
  final _t = <double>[], _red = <double>[], _green = <double>[];
  double _recT0 = 0, _progress = 0, _lostSince = -1;
  double _now = 0;
  // capture validation / camera selection
  CaptureConfig _cfg = CaptureConfig.defaults;
  CaptureReport? _capReport;
  PpgCapabilities? _capsObj;
  String? _cameraKey; // user's choice; null = automatic
  int _gen =
      0; // invalidates stale async restarts when the camera is changed quickly

  @override
  void initState() {
    super.initState();
    _init();
    _loadMeals();
  }

  Future<void> _loadMeals() async {
    try {
      final all = await Api.meals();
      final cutoff = DateTime.now().subtract(const Duration(hours: 8));
      final recent = all.where((m) {
        final t = parseTs(m['eaten_at']);
        return (t != null && t.isAfter(cutoff)) ||
            m['meal_id'] == widget.mealId;
      }).toList();
      if (mounted) setState(() => _recentMeals = recent);
    } catch (_) {
      // offline: the user can still type a new meal
    }
  }

  // ------------------------------------------------------------------ camera lifecycle
  Future<void> _init() async {
    final gen = ++_gen;
    await _sub?.cancel();
    _sub = null;
    try {
      await PpgCamera.stop();
    } catch (_) {}
    if (mounted)
      setState(() {
        _phase = Phase.init;
        _error = null;
        _status = 'Starting camera…';
      });
    // iOS: asked natively (no permission_handler build flags needed). Android: permission_handler.
    final granted = defaultTargetPlatform == TargetPlatform.iOS
        ? await PpgCamera.requestCameraPermission()
        : (await Permission.camera.request()).isGranted;
    if (!granted) {
      _block(
          'Camera permission is required to read your pulse. Enable it in the phone settings and tap Retry.',
          null);
      return;
    }
    try {
      // thresholds come from the server (bundled defaults if unreachable); native code has none
      _cfg = await Api.captureConfig();
      _cameraKey = await AppConfig.cameraKey();
      var caps = await PpgCamera.capabilities(
          targetFps: _cfg.nativeTargetFps,
          minFps: _cfg.nativeMinFps,
          cameraKey: _cameraKey);
      if (caps.raw['requestedKeyUnknown'] == true) {
        // the remembered camera no longer exists (new phone / OS update): fall back to automatic
        _cameraKey = null;
        await AppConfig.setCameraKey(null);
        caps = await PpgCamera.capabilities(
            targetFps: _cfg.nativeTargetFps, minFps: _cfg.nativeMinFps);
      }
      if (gen != _gen || !mounted) return;
      _capsObj = caps;
      _capsText = caps.describe();
      if (!caps.meetsMinimum) {
        _block(_unusableMessage(caps), _capsText);
        return;
      }
      _sub = PpgCamera.batches.listen(_onBatch,
          onError: (Object e) => _block('Camera stream error: $e', _capsText));
      _mon = SignalMonitor();
      _fpsLive = 0;
      _fpsCount = 0;
      _fpsT0 = 0;
      _startInfo = await PpgCamera.start(
          targetFps: _cfg.nativeTargetFps,
          minFps: _cfg.nativeMinFps,
          cameraKey: _cameraKey);
      if (gen != _gen || !mounted) return;
      WakelockPlus.enable();
      setState(() {
        _phase = Phase.ready;
        _status =
            'Camera running (${_startInfo!['width']}x${_startInfo!['height']}, '
            '${_startInfo!['mode'] == 'highspeed' ? 'high-speed ${(_startInfo!['hsRange'] as List?)?.join('-')} fps, ' : ''}'
            '${_startInfo!['manualExposure'] == true ? 'manual' : 'auto'} exposure).';
      });
    } on PlatformException catch (e) {
      _block(_friendly(e), _capsText);
    } catch (e) {
      _block('Camera could not start: $e', _capsText);
    }
  }

  String _friendly(PlatformException e) {
    switch (e.code) {
      case 'NO_PERMISSION':
        return 'Camera permission was not granted.';
      case 'CAMERA_IN_USE':
        return 'Another app is using the camera. Close it and tap Retry.';
      case 'CAMERA_UNSUITABLE':
      case 'FPS_UNSUPPORTED':
        return e.message ?? 'This camera cannot stream fast enough.';
      case 'OPEN_FAILED':
        return 'The camera could not be opened (${e.message}). Try another camera or restart the phone.';
      case 'SESSION_FAILED':
        return 'The camera could not be configured (${e.message}). Try another camera.';
      default:
        return '${e.code}: ${e.message}';
    }
  }

  String _unusableMessage(PpgCapabilities caps) {
    final min = _cfg.hardMinFps.toStringAsFixed(0);
    if (_cameraKey != null) {
      final c = caps.cameraByKey(_cameraKey);
      return '${c?.label ?? 'The selected camera'} cannot stream at least $min fps to apps '
          '(${c == null ? 'not available' : c.reason}). Choose another camera or Automatic.';
    }
    final best = caps.cameras.isEmpty
        ? 0.0
        : caps.cameras.map((c) => c.maxFps).reduce((a, b) => a > b ? a : b);
    final video = caps.cameras.isEmpty
        ? 0.0
        : caps.cameras
            .map((c) => c.surfaceMaxFps)
            .reduce((a, b) => a > b ? a : b);
    final b = StringBuffer(caps.cameras.isEmpty
        ? 'No usable back camera was found on this phone.'
        : 'None of this phone\'s ${caps.cameras.length} back camera option(s) can give apps at least $min frames per second '
            '(best regular stream: ${best.toStringAsFixed(0)} fps; no high-speed mode starts at $min fps or more).');
    if (video >= _cfg.hardMinFps && best < _cfg.hardMinFps) {
      b.write(
          ' The phone reports ${video.toStringAsFixed(0)} fps for video recording, but only ${best.toStringAsFixed(0)} fps '
          'for frame-by-frame access by apps, so its own camera app can record faster than this app can read.');
    }
    if (caps.hiddenPhysicalIds.isNotEmpty) {
      b.write(
          ' Android lists ${caps.hiddenPhysicalIds.length} more lens(es) it does not let apps use.');
    }
    b.write(
        ' Scans are never run at a lower rate or relabelled as ${_cfg.targetFps.toStringAsFixed(0)} fps.');
    return b.toString();
  }

  void _block(String msg, String? caps) {
    if (!mounted) return;
    setState(() {
      _phase = Phase.blocked;
      _error = msg;
      _capsText = caps ?? _capsText;
    });
  }

  Future<void> _selectCamera(String? key) async {
    await AppConfig.setCameraKey(key);
    _cameraKey = key;
    await _init();
  }

  void _openCameraSheet() {
    final caps = _capsObj;
    if (caps == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              shrinkWrap: true,
              children: [
                Text('Choose camera',
                    style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                    'Only back cameras are listed. Automatic picks the fastest usable one.',
                    style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 8),
                _cameraList(caps, (key) {
                  Navigator.pop(ctx);
                  _selectCamera(key);
                }),
              ]),
        ),
      ),
    );
  }

  /// Automatic + every back camera with its real fps and why it can/can't be used.
  Widget _cameraList(PpgCapabilities caps, void Function(String? key) onPick) {
    final auto = caps.cameraByKey(caps.autoKey);
    return Column(children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(_cameraKey == null
            ? Icons.check_circle
            : Icons.radio_button_unchecked),
        title: const Text('Automatic (recommended)'),
        subtitle: Text(auto == null
            ? 'No camera reaches the minimum fps'
            : 'Currently: ${auto.label}'),
        enabled: auto != null,
        onTap: auto == null ? null : () => onPick(null),
      ),
      for (final c in caps.cameras)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(_cameraKey == c.key
              ? Icons.check_circle
              : Icons.radio_button_unchecked),
          title: Text(c.label),
          subtitle: Text(
              '${c.usable ? c.speedLabel : 'Up to ${c.maxFps.toStringAsFixed(0)} fps to apps'}'
              ' · flash ${c.hasFlash ? 'yes' : 'no'}'
              '${c.usable ? '' : '\nNot usable: ${c.reason}'}'),
          isThreeLine: !c.usable,
          trailing: c.usable ? null : const Icon(Icons.block),
          enabled: c.usable,
          onTap: c.usable ? () => onPick(c.key) : null,
        ),
    ]);
  }

  // ------------------------------------------------------------------ frames
  void _onBatch(PpgBatch b) {
    final f = b.frames;
    for (var i = 0; i < b.count; i++) {
      final o = i * 6;
      final ts = f[o];
      _now = ts;
      _mon.add(ts, f[o + 1], f[o + 2], f[o + 3], f[o + 4], f[o + 5]);
      if (_fpsT0 == 0) _fpsT0 = ts;
      _fpsCount++;
      if (ts - _fpsT0 >= 1.0) {
        _fpsLive = _fpsCount / (ts - _fpsT0);
        _fpsCount = 0;
        _fpsT0 = ts;
      }
      if (_phase == Phase.recording) {
        if (!_mon.finger) {
          if (_lostSince < 0) _lostSince = ts;
          if (ts - _lostSince > 0.6) {
            _abort('Finger lifted during the scan. Please try again.');
            return;
          }
        } else {
          _lostSince = -1;
        }
        _t.add(ts - _recT0);
        _red.add(f[o + 1]);
        _green.add(f[o + 2]);
        if (ts - _recT0 >= scanSeconds) {
          _finish();
          return;
        }
      }
    }
    _iso = b.iso;
    _expNs = b.exposureNs;
    _frameNs = b.frameDurationNs;
    _locked = b.locked;
    // lock exposure once the finger is stable and R is in the usable band
    if (_phase == Phase.ready &&
        !_locked &&
        _mon.stableSeconds(_now) > 2.0 &&
        _mon.exposureOk) {
      PpgCamera.setExposureLock(true);
    }
    if (_phase == Phase.recording)
      _progress = ((_now - _recT0) / scanSeconds).clamp(0.0, 1.0);
    // The finger covers the camera on the BACK of the phone, so a buzz tells the user the signal is
    // good without them having to look at the screen.
    final ready = _canStart;
    if (ready && !_wasReady) HapticFeedback.selectionClick();
    _wasReady = ready;
    if (mounted) setState(() {});
  }

  bool _wasReady = false;

  bool get _canStart =>
      _phase == Phase.ready &&
      _mon.finger &&
      _mon.stableSeconds(_now) > 2.0 &&
      _mon.exposureOk;

  void _start() {
    _t.clear();
    _red.clear();
    _green.clear();
    _recT0 = _now;
    _lostSince = -1;
    _progress = 0;
    _capReport = null;
    HapticFeedback.mediumImpact();
    setState(() {
      _phase = Phase.recording;
      _result = null;
      _status = 'Recording… stay still and breathe normally.';
    });
  }

  void _abort(String msg) {
    HapticFeedback.heavyImpact();
    _t.clear();
    _red.clear();
    _green.clear();
    if (mounted)
      setState(() {
        _phase = Phase.ready;
        _progress = 0;
        _status = msg;
      });
  }

  Future<void> _finish() async {
    // Judge the REAL sensor timestamps first. A capture that is certain to be rejected is not uploaded.
    final rep = evaluateTimestamps(_t, _cfg);
    _capReport = rep;
    HapticFeedback
        .mediumImpact(); // recording finished: the finger can be lifted
    if (rep.status == CaptureStatus.fail) {
      await PpgCamera.stop();
      WakelockPlus.disable();
      _t.clear();
      _red.clear();
      _green.clear();
      _fail('${rep.headline}.\n${rep.messages.join('\n')}\n\n'
          'Tips: close other apps, let the phone cool down, keep your finger still, and scan again. '
          'If it keeps happening, try a different camera.');
      return;
    }
    setState(() {
      _phase = Phase.uploading;
      _status = 'Uploading and analysing…';
    });
    final payload = <String, dynamic>{
      'client_scan_id': const Uuid().v4(),
      'tag': _tag,
      'context': _ctx.toList(),
      if (widget.compareTo != null) 'compare_to': widget.compareTo,
      if (_tag == 'Post-Intervention') 'intervention': _intervention,
      if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      if (_tag == 'Post-Meal' && _mealId != null) 'meal_id': _mealId,
      'timestamps': _t.map((x) => double.parse(x.toStringAsFixed(5))).toList(),
      'red': _red.map((x) => double.parse(x.toStringAsFixed(3))).toList(),
      'green': _green.map((x) => double.parse(x.toStringAsFixed(3))).toList(),
    };
    await PpgCamera
        .stop(); // torch off + camera released as soon as sampling is done
    WakelockPlus.disable();
    try {
      if (_tag == 'Post-Meal' &&
          _mealId == null &&
          _meal.text.trim().isNotEmpty) {
        try {
          payload['meal_id'] = (await Api.createMeal(_meal.text.trim(),
              mealType: _mealType, descriptors: _mealDesc.toList()))['meal_id'];
        } on ApiError catch (e) {
          if (!e.retryable)
            rethrow; // offline: the scan itself is still saved below, meal label skipped
        }
      }
      final res = await Api.processScan(payload);
      if (!mounted) return;
      setState(() {
        _result = res;
        _phase = Phase.done;
        _status = 'Done';
      });
    } on ApiError catch (e) {
      if (e.retryable || e.kind == ApiErrorKind.unauthorized) {
        await PendingQueue.add(payload);
        _fail(
            '${e.message}\n\nYour recording was SAVED on this phone and will upload automatically '
            'when the server is reachable (Home shows pending uploads).');
      } else {
        _fail(e.message);
      }
    }
  }

  void _fail(String msg) {
    if (mounted)
      setState(() {
        _phase = Phase.done;
        _result = null;
        _error = msg;
        _status = 'Failed';
      });
  }

  @override
  void dispose() {
    _gen++;
    _sub?.cancel();
    PpgCamera.stop();
    WakelockPlus.disable();
    _meal.dispose();
    _notes.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ build
  /// Leaving now would throw away a recording in progress (or its pending upload): ask first.
  bool get _busy => _phase == Phase.recording || _phase == Phase.uploading;

  Future<void> _confirmLeave() async {
    final recording = _phase == Phase.recording;
    final leave = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: Text(recording ? 'Stop this scan?' : 'Leave while analysing?'),
        content: Text(recording
            ? 'The recording so far will be discarded.'
            : 'The result is still being analysed. If you leave, it will not be shown here.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Keep going')),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Leave')),
        ],
      ),
    );
    if (leave == true && mounted) {
      if (_phase == Phase.recording) _abort('Scan cancelled.');
      Navigator.pop(context, _result);
    }
  }

  int get _step => switch (_phase) {
        Phase.init || Phase.blocked => 0,
        Phase.ready => 1,
        Phase.recording => 2,
        Phase.uploading || Phase.done => 3,
      };

  @override
  Widget build(BuildContext context) {
    final live = _phase == Phase.ready || _phase == Phase.recording;
    // One key per stage so the content cross-fades between stages, but not on every frame.
    final stage = switch (_phase) {
      Phase.init || Phase.blocked => 'setup',
      Phase.ready || Phase.recording => 'live',
      Phase.uploading => 'upload',
      Phase.done => 'done',
    };
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('New scan'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(36),
            child: _ScanSteps(current: _step, blocked: _phase == Phase.blocked),
          ),
        ),
        body: AnimatedSwitcher(
          duration: Motion.of(context, Motion.normal),
          child: ListView(key: ValueKey(stage), padding: Space.page, children: [
            if (_phase == Phase.blocked) ..._blocked(),
            if (_phase == Phase.init)
              const _StageMessage(
                  icon: Icons.photo_camera_outlined,
                  title: 'Preparing the camera…',
                  text:
                      'Checking which back camera can read your pulse fastest.'),
            if (live) ..._liveView(),
            if (_phase == Phase.uploading)
              const _StageMessage(
                  icon: Icons.insights_outlined,
                  title: 'Analysing your pulse…',
                  text:
                      'You can lift your finger. If the server was asleep this can take up to a minute.'),
            if (_phase == Phase.done) ..._doneView(),
          ]),
        ),
        bottomNavigationBar: _actionBar(),
      ),
    );
  }

  /// Primary actions stay pinned at the bottom, so Start is reachable without scrolling past the
  /// form while a finger is on the camera.
  Widget? _actionBar() {
    final cs = Theme.of(context).colorScheme;
    final List<Widget> children;
    switch (_phase) {
      case Phase.ready:
        children = [
          FilledButton.icon(
            onPressed: _canStart ? _start : null,
            icon: const Icon(Icons.favorite),
            label: Text(_canStart
                ? 'Start $scanSeconds s scan'
                : 'Waiting for a steady signal…'),
          ),
        ];
      case Phase.recording:
        children = [
          OutlinedButton.icon(
            icon: const Icon(Icons.stop_circle_outlined),
            onPressed: () => _abort('Scan cancelled.'),
            label: const Text('Cancel scan'),
          ),
        ];
      case Phase.done:
        children = [
          FilledButton(
              onPressed: () => Navigator.pop(context, _result),
              child: const Text('Done')),
          const SizedBox(height: Space.sm),
          OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Scan again'),
              onPressed: _init),
        ];
      case Phase.blocked:
        children = [
          FilledButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
              onPressed: _init),
        ];
      case Phase.init:
      case Phase.uploading:
        return null;
    }
    return Material(
      color: cs.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding:
              const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.md),
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }

  String get _platformName => switch (defaultTargetPlatform) {
        TargetPlatform.iOS => 'iOS (AVFoundation)',
        TargetPlatform.android => 'Android (Camera2)',
        _ => defaultTargetPlatform.name,
      };

  List<Widget> _blocked() => [
        InfoBanner(
            tone: CaptureStatus.fail,
            icon: Icons.videocam_off,
            text: _error ?? 'Camera unavailable'),
        if (_capsObj != null && _capsObj!.cameras.isNotEmpty)
          SectionCard(
            title: 'Back cameras on this phone',
            icon: Icons.photo_camera_back,
            child: _cameraList(_capsObj!, (key) => _selectCamera(key)),
          ),
        if (_cameraKey != null)
          OutlinedButton(
              onPressed: () => _selectCamera(null),
              child: const Text('Use automatic camera selection')),
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: const Text('Copy diagnostics'),
          onPressed: () async {
            final log = (await PpgCamera.diagnostics()).join('\n');
            await Clipboard.setData(ClipboardData(
                text: 'platform: $_platformName\n${_capsText ?? ''}'
                    '${_startInfo?['diag'] != null ? '\n--- session log ---\n${(_startInfo!['diag'] as List).join('\n')}' : ''}'
                    '${log.isEmpty ? '' : '\n--- live log ---\n$log'}'));
            if (mounted)
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Diagnostics copied')));
          },
        ),
        ExpansionTile(
          title: const Text('Technical details'),
          childrenPadding: const EdgeInsets.all(8),
          children: [
            SelectableText(_capsText ?? '',
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
          ],
        ),
      ];

  List<Widget> _liveView() {
    final cs = Theme.of(context).colorScheme;
    final recording = _phase == Phase.recording;
    final cam = _capsObj?.cameraByKey(_startInfo?['cameraKey']?.toString()) ??
        _capsObj?.chosenCamera;
    final secondsLeft = (scanSeconds * (1 - _progress)).ceil();
    final hint = _mon.hint();
    return [
      if (!recording)
        SectionCard(
          title: 'Camera',
          icon: Icons.photo_camera,
          trailing: TextButton(
              onPressed: recording ? null : _openCameraSheet,
              child: const Text('Change')),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(cam?.label ?? 'Camera ${_startInfo?['cameraKey'] ?? ''}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 6, children: [
              Chip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.speed, size: 16),
                label: Text(_fpsLive > 0
                    ? '${_fpsLive.toStringAsFixed(1)} fps live'
                    : cam?.speedLabel ?? '? fps'),
              ),
              Chip(
                visualDensity: VisualDensity.compact,
                avatar: Icon(
                    cam?.hasFlash == false ? Icons.flash_off : Icons.flash_on,
                    size: 16),
                label: Text(cam?.hasFlash == false ? 'No flash' : 'Flash on'),
              ),
              Chip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.exposure, size: 16),
                label: Text(_startInfo?['manualExposure'] == true
                    ? 'Manual exposure'
                    : 'Auto exposure'),
              ),
            ]),
            if (_cameraKey == null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Automatic selection',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ),
          ]),
        ),
      if (!recording)
        const SectionCard(
          title: 'How to scan',
          icon: Icons.touch_app,
          child: Column(children: [
            StepRow(
                n: 1,
                text:
                    'Sit down, rest your hand on a table, and breathe normally.'),
            StepRow(
                n: 2,
                text:
                    'Cover the rear camera AND the flash fully with your fingertip, pressing lightly.'),
            StepRow(
                n: 3,
                text:
                    'Wait for "Good signal", then start. Stay still for 35 seconds.'),
          ]),
        ),
      if (!recording)
        SectionCard(
          title: 'What is this scan?',
          icon: Icons.tune,
          child: _detailsForm(),
        ),
      if (recording) _countdown(secondsLeft),
      InfoBanner(
        tone: _mon.finger
            ? (_canStart || recording
                ? CaptureStatus.pass
                : CaptureStatus.warning)
            : CaptureStatus.warning,
        icon: _mon.finger ? Icons.check_circle : Icons.fingerprint,
        text: hint ??
            (recording
                ? 'Recording: keep still.'
                : (_canStart ? 'Good signal. Ready to scan.' : 'Hold still…')),
      ),
      if (!recording)
        _SignalChecks(checks: [
          ('Finger covers camera and flash', _mon.finger),
          ('Held steady for 2 seconds', _mon.stableSeconds(_now) > 2.0),
          ('Brightness in range', _mon.finger && _mon.exposureOk),
        ]),
      SectionCard(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          Semantics(
            label: 'Live pulse waveform',
            image: true,
            child: SizedBox(
              height: 170,
              child: CustomPaint(
                  painter: WaveformPainter(_mon.displayPpg(), _mon.displayApg(),
                      cs.primary, cs.tertiary),
                  size: Size.infinite),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text(
                'Top: pulse wave (PPG). Bottom: APG. Display only; metrics are computed on the server.',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ),
        ]),
      ),
      if (!recording)
        Padding(
          padding: const EdgeInsets.only(bottom: Space.sm),
          child: Text(_status,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall),
        ),
      ExpansionTile(
        title: const Text('Capture diagnostics'),
        childrenPadding: const EdgeInsets.all(8),
        children: [
          _diagnostics(),
          SelectableText(
              'R/G/B: ${_mon.lastR.toStringAsFixed(0)}/${_mon.lastG.toStringAsFixed(0)}/${_mon.lastB.toStringAsFixed(0)}  '
              'saturated: ${(_mon.lastSat * 100).toStringAsFixed(0)}%\n'
              'exposure: ${(_expNs / 1e6).toStringAsFixed(2)} ms  ISO $_iso  frame ${(_frameNs / 1e6).toStringAsFixed(2)} ms  '
              'locked: $_locked\n'
              'perfusion: ${(_mon.perfusion() * 100).toStringAsFixed(3)} %\n${_capsText ?? ''}',
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
        ],
      ),
    ];
  }

  Widget _countdown(int secondsLeft) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.lg),
      child: Semantics(
        label: '$secondsLeft seconds left. Keep still.',
        liveRegion: secondsLeft % 10 == 0,
        excludeSemantics: true,
        child: Column(children: [
          SizedBox(
            width: 168,
            height: 168,
            child: Stack(alignment: Alignment.center, children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                    value: _progress,
                    strokeWidth: 12,
                    strokeCap: StrokeCap.round),
              ),
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text('$secondsLeft',
                    style: Theme.of(context).textTheme.displayMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: cs.primary,
                        fontFeatures: AppText.tabular)),
                Text('seconds left',
                    style: TextStyle(color: cs.onSurfaceVariant)),
              ]),
            ]),
          ),
          const SizedBox(height: Space.md),
          Text('Stay still and breathe normally',
              style: Theme.of(context).textTheme.titleMedium),
        ]),
      ),
    );
  }

  static const _mainTags = [
    'Baseline',
    'Post-Meal',
    'Post-Intervention',
    'Post-Exercise'
  ];

  Widget _detailsForm() {
    final cs = Theme.of(context).colorScheme;
    final other = !_mainTags.contains(_tag);
    final help = switch (_tag) {
      'Baseline' =>
        'Rested and seated for 2 minutes, ideally in the morning before food or coffee.',
      'Post-Meal' =>
        'About 30-60 minutes after eating. Compared with your baseline to score the meal.',
      'Post-Intervention' =>
        'Right after a practice. Compared with a scan taken shortly before it, if there is one.',
      'Post-Exercise' => 'After exercise, once your breathing has settled.',
      _ => 'A situation you want to track.',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final t in _mainTags)
          ChoiceChip(
            avatar: Icon(tagIcon(t), size: 18),
            label: Text(tagLabel(t)),
            selected: _tag == t,
            onSelected: (_) => setState(() => _tag = t),
          ),
        ChoiceChip(
          label: Text(other ? tagLabel(_tag) : 'Other…'),
          selected: other,
          onSelected: (_) async {
            final v = await showModalBottomSheet<String>(
              context: context,
              showDragHandle: true,
              builder: (c) => SafeArea(
                child: ListView(shrinkWrap: true, children: [
                  for (final t in scanTags.where((t) => !_mainTags.contains(t)))
                    ListTile(
                        leading: Icon(tagIcon(t)),
                        title: Text(tagLabel(t)),
                        onTap: () => Navigator.pop(c, t)),
                ]),
              ),
            );
            if (v != null && mounted) setState(() => _tag = v);
          },
        ),
      ]),
      const SizedBox(height: 8),
      Text(help, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      if (_tag == 'Post-Meal') ...[
        const SizedBox(height: 14),
        if (_recentMeals.isNotEmpty) ...[
          Text('Which meal?', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in _recentMeals)
              ChoiceChip(
                label: Text(
                    '${m['name']}${parseTs(m['eaten_at']) == null ? '' : ' · ${ago(parseTs(m['eaten_at'])!)}'}'),
                selected: _mealId == m['meal_id'],
                onSelected: (s) =>
                    setState(() => _mealId = s ? m['meal_id'] as String : null),
              ),
            ChoiceChip(
                label: const Text('New meal'),
                selected: _mealId == null,
                onSelected: (_) => setState(() => _mealId = null)),
          ]),
          const SizedBox(height: 10),
        ],
        if (_mealId == null) ...[
          TextField(
            controller: _meal,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
                labelText: 'What did you eat?',
                hintText: 'Saved to your food diary'),
          ),
          const SizedBox(height: 10),
          MealDetailsPicker(
              type: _mealType,
              descriptors: _mealDesc,
              onType: (v) => setState(() => _mealType = v),
              onChanged: () => setState(() {})),
        ],
      ],
      if (_tag == 'Post-Intervention') ...[
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
          initialValue: _intervention,
          isExpanded: true,
          decoration: const InputDecoration(
              labelText: 'Practice', prefixIcon: Icon(Icons.self_improvement)),
          items: [
            for (final t in interventionTypes)
              DropdownMenuItem(value: t, child: Text(t))
          ],
          onChanged: (v) => setState(() => _intervention = v ?? 'Other'),
        ),
      ],
      const SizedBox(height: 14),
      Text('Anything else today?',
          style: Theme.of(context).textTheme.labelLarge),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in contextTags)
          FilterChip(
            label: Text(c),
            selected: _ctx.contains(c),
            onSelected: (s) => setState(() {
              if (s) {
                _ctx.add(c);
              } else {
                _ctx.remove(c);
              }
            }),
          ),
      ]),
      const SizedBox(height: 10),
      TextField(
        controller: _notes,
        maxLength: 500,
        decoration: const InputDecoration(
            labelText: 'Note (optional)', counterText: ''),
      ),
    ]);
  }

  List<Widget> _doneView() {
    final res = _result;
    return [
      if (res != null) ResultView(result: res, onVajrasana: _openVajrasana),
      if (res == null && _error != null)
        InfoBanner(
            tone: CaptureStatus.fail, icon: Icons.error_outline, text: _error!),
      if (_capReport != null)
        ExpansionTile(
          title: const Text('Capture diagnostics'),
          shape: const Border(),
          collapsedShape: const Border(),
          initiallyExpanded: _result == null,
          children: [_diagnostics()],
        ),
    ];
  }

  /// Capture diagnostics: what the camera actually did versus what was asked, and the timing verdict.
  Widget _diagnostics() {
    final rep = _capReport;
    final res = _result;
    final sqiOk = res == null ? null : (res['sqi'] as Map?)?['passed'] == true;
    final srv = statusFromString(res?['capture_status'] as String?);
    final timing = rep?.status ?? srv;
    String line(String k, String v) => '$k: $v';
    final flash = _startInfo?['flash'];
    final rows = <String>[
      line('Platform', _platformName),
      line(
          'Camera',
          _startInfo == null
              ? '-'
              : '${_startInfo!['cameraLabel'] ?? 'id ${_startInfo!['cameraKey'] ?? _startInfo!['cameraId']}'} '
                  '(${_startInfo!['width']}x${_startInfo!['height']})'),
      line(
          'Capture mode',
          _startInfo?['mode'] == 'highspeed'
              ? 'high-speed ${(_startInfo!['hsRange'] as List?)?.join('-')} fps (GPU reader, ${_startInfo!['precision']})'
              : 'regular YUV stream'),
      line(
          'Flash',
          flash == null
              ? 'unknown'
              : (flash == true ? 'available' : 'not available')),
      line('Target FPS', _cfg.targetFps.toStringAsFixed(0)),
      line('Minimum FPS',
          '${_cfg.hardMinFps.toStringAsFixed(0)} (preferred ${_cfg.preferredMinFps.toStringAsFixed(0)}+)'),
      line(
          'Actual FPS',
          rep != null
              ? rep.fsMean.toStringAsFixed(1)
              : '${_fpsLive.toStringAsFixed(1)} (live)'),
      if (rep != null && rep.timestampsValid) ...[
        line('Frame drops',
            '${(rep.dropRatio * 100).toStringAsFixed(1)}% (${rep.missingFrames} frames)'),
        line('Longest gap', '${(rep.maxGapS * 1000).toStringAsFixed(0)} ms'),
        line('Interval variability',
            '${(rep.jitterCv * 100).toStringAsFixed(1)}%'),
        line('Capture duration', '${rep.durationS.toStringAsFixed(1)} s'),
      ],
      line(
          'Capture status',
          timing == null
              ? (_phase == Phase.recording ? 'recording' : 'ready')
              : '${statusLabel(timing)}${rep != null ? ' - ${rep.headline}' : ''}'),
      if (sqiOk != null) line('Signal quality', sqiOk ? 'Pass' : 'Fail'),
      if (res?['final_status'] != null)
        line('Final result', '${res!['final_status']}'),
      if (rep != null) ...[for (final m in rep.messages) '  • $m'],
    ];
    final s = StatusStyle.of(context, timing);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration:
          BoxDecoration(color: s.bg, borderRadius: BorderRadius.circular(14)),
      child: SelectableText(rows.join('\n'),
          style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: s.fg)),
    );
  }

  void _openVajrasana() {
    final id = _result?['scan_id'] as String?;
    Navigator.pop(context, {'vajrasana_for': id});
  }
}

/// Set up -> Finger -> Record -> Result, shown under the app bar so people know where they are.
class _ScanSteps extends StatelessWidget {
  final int current;
  final bool blocked;
  const _ScanSteps({required this.current, this.blocked = false});
  static const _labels = ['Set up', 'Finger', 'Record', 'Result'];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      label: 'Step ${current + 1} of 4: ${_labels[current]}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
        child: Row(children: [
          for (var i = 0; i < _labels.length; i++) ...[
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedContainer(
                      duration: Motion.of(context, Motion.normal),
                      height: 4,
                      decoration: BoxDecoration(
                        color: blocked && i == current
                            ? cs.error
                            : i <= current
                                ? cs.primary
                                : cs.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    Text(_labels[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: i == current
                                ? FontWeight.w700
                                : FontWeight.w400,
                            color: i == current
                                ? cs.onSurface
                                : cs.onSurfaceVariant)),
                  ]),
            ),
            if (i < _labels.length - 1) const SizedBox(width: Space.sm),
          ],
        ]),
      ),
    );
  }
}

/// The three things that must be true before a scan can start, ticked off live.
class _SignalChecks extends StatelessWidget {
  final List<(String, bool)> checks;
  const _SignalChecks({required this.checks});

  @override
  Widget build(BuildContext context) {
    final ok = StatusStyle.of(context, CaptureStatus.pass).fg;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md, left: Space.xs),
      child: Column(children: [
        for (final (label, done) in checks)
          Semantics(
            label: '$label: ${done ? 'yes' : 'not yet'}',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xxs),
              child: Row(children: [
                AnimatedSwitcher(
                  duration: Motion.of(context, Motion.fast),
                  child: Icon(
                      done ? Icons.check_circle : Icons.radio_button_unchecked,
                      key: ValueKey(done),
                      size: 20,
                      color: done ? ok : cs.outline),
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                    child: Text(label,
                        style: TextStyle(
                            color: done ? cs.onSurface : cs.onSurfaceVariant))),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Centred icon + message for the short waiting stages (camera start-up, analysis).
class _StageMessage extends StatelessWidget {
  final IconData icon;
  final String title, text;
  const _StageMessage(
      {required this.icon, required this.title, required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xxl * 1.5),
      child: Semantics(
        liveRegion: true,
        label: '$title $text',
        excludeSemantics: true,
        child: Column(children: [
          SizedBox(
            width: 88,
            height: 88,
            child: Stack(alignment: Alignment.center, children: [
              const SizedBox.expand(
                  child: CircularProgressIndicator(strokeWidth: 3)),
              Icon(icon, size: 36, color: cs.primary),
            ]),
          ),
          const SizedBox(height: Space.xl),
          Text(title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Space.sm),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
