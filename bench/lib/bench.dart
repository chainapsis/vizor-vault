import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'native.dart';

const buildId = String.fromEnvironment('BENCH_BUILD');
const sdk = 'b93b4dedd50fc65db308a1488873be84d52bdb04';
const role = 'Vault';
const shapes = [
  'small',
  'pq3',
  'pq8',
  'pq12',
  'pq16',
  'pq16-max',
  'members',
  'signatures',
  'bytes',
];

class BenchApp extends StatelessWidget {
  const BenchApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: const Color(0xff00685e)),
    home: const _Run(),
  );
}

class _Run extends StatefulWidget {
  const _Run();
  @override
  State<_Run> createState() => _RunState();
}

enum Phase { idle, working, account, scanning, showing, review, done }

class _RunState extends State<_Run> with WidgetsBindingObserver {
  Phase phase = Phase.idle;
  String message = 'Public Testnet fixture only';
  String shape = shapes.first;
  String width = 'wide';
  String? resultPath;
  int generation = 0;
  bool busy = false;
  Timer? deadline;
  Timer? playback;
  List<String> frames = [];
  int cursor = 0;
  final random = Random.secure();
  final clock = Stopwatch();
  Reply? row;
  int attempts = 0,
      duplicates = 0,
      dropped = 0,
      shown = 0,
      textBytes = 0,
      repairs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    deadline?.cancel();
    playback?.cancel();
    generation++;
    unawaited(invoke('reset'));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused &&
        phase != Phase.idle &&
        phase != Phase.done) {
      unawaited(finish('refusal', 'background'));
    }
  }

  void arm() {
    deadline?.cancel();
    deadline = Timer(
      const Duration(minutes: 10),
      () => finish('timeout', 'transfer'),
    );
  }

  Future<void> start() async {
    if (buildId.isEmpty) {
      setState(() => message = 'Missing BENCH_BUILD');
      return;
    }
    attempts = duplicates = dropped = shown = textBytes = repairs = 0;
    clock
      ..reset()
      ..start();
    row = {
      'trial': DateTime.now().toUtc().toIso8601String(),
      'rss_start_bytes': ProcessInfo.currentRss,
      'role': role,
      'build': buildId,
      'sdk': sdk,
      'profile': 'unified-debug',
      'shape': shape,
      'request': width,
      'os': Platform.operatingSystem,
      'response': 'wide',
      'start_frame': null,
    };
    arm();
    setState(() => phase = Phase.scanning);
  }

  Future<void> send(String command) async {
    if (busy) return;
    busy = true;
    final token = generation;
    if (!command.startsWith('scan ')) setState(() => phase = Phase.working);
    try {
      final result = await invoke(command);
      if (!mounted || token != generation) return;
      if (result['error'] != null) {
        await finish('refusal', result['error'] as String);
        return;
      }
      if (result['duplicate'] == true) duplicates++;
      if (phase == Phase.scanning) setState(() {});
      if (result['frames'] != null) {
        frames = (result.remove('frames') as List).cast<String>();
        row?.addAll(result);
        cursor = random.nextInt(frames.length);
        row?['start_frame'] = cursor;
        row?['cycle_frames'] = frames.length;
        row?['frames_ready_ms'] = clock.elapsedMilliseconds;
        shown = 1;
        playback?.cancel();
        playback = Timer.periodic(const Duration(milliseconds: 167), (_) {
          setState(() {
            cursor = (cursor + 1) % frames.length;
            shown++;
          });
        });
        arm();
        setState(
          () => phase = command == 'account' ? Phase.account : Phase.showing,
        );
      }
      if (result['review'] != null) {
        row?['review_ready_ms'] = clock.elapsedMilliseconds;
        setState(() {
          message = result['review'] as String;
          phase = Phase.review;
        });
      }
    } catch (_) {
      if (mounted && token == generation) {
        await finish('refusal', 'native failure');
      }
    } finally {
      if (token == generation) busy = false;
    }
  }

  void scan(BarcodeCapture capture) {
    if (phase != Phase.scanning) return;
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    if (busy) {
      dropped++;
      return;
    }
    final text = raw.toLowerCase();
    attempts++;
    textBytes += text.length;
    final seq = RegExp(r'^ur:[a-z-]+/(\d+)-(\d+)/').firstMatch(text);
    if (seq != null &&
        (int.tryParse(seq[1]!) ?? 0) > (int.tryParse(seq[2]!) ?? 0)) {
      repairs++;
    }
    unawaited(send('scan $text'));
  }

  Future<void> finish(String outcome, String reason) async {
    final token = ++generation;
    deadline?.cancel();
    playback?.cancel();
    frames = [];
    final record = row;
    row = null;
    clock.stop();
    setState(() {
      phase = Phase.working;
      busy = true;
    });
    var status = reason;
    try {
      await invoke('reset');
      if (record != null) {
        record.addAll({
          'outcome': outcome,
          'reason': reason,
          'attempts': attempts,
          'displayed': shown,
          'duplicates': duplicates,
          'dropped': dropped,
          'repair_seen': repairs,
          'text_bytes': textBytes,
          'elapsed_ms': clock.elapsedMilliseconds,
          'rss_end_bytes': ProcessInfo.currentRss,
          'process_peak_rss_bytes': ProcessInfo.maxRss,
        });
        final folder = await getApplicationDocumentsDirectory();
        final file = File('${folder.path}/signing-results.jsonl');
        await file.writeAsString(
          '${jsonEncode(record)}\n',
          mode: FileMode.append,
          flush: true,
        );
        resultPath = file.path;
      }
    } catch (_) {
      status = 'Reset or results write failed. Exclude this run.';
    }
    if (mounted && token == generation) {
      setState(() {
        phase = Phase.done;
        message = status;
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final showing = phase == Phase.showing || phase == Phase.account;
    return Scaffold(
      appBar: AppBar(title: const Text('$role QR Bench')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'DEBUG  ·  SYNTHETIC TESTNET  ·  OFFLINE',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              if (phase == Phase.idle || phase == Phase.done)
                Expanded(
                  child: ListView(
                    children: [
                      Text(
                        message,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: shape,
                        decoration: const InputDecoration(labelText: 'Shape'),
                        items: [
                          for (final s in shapes)
                            DropdownMenuItem(value: s, child: Text(s)),
                        ],
                        onChanged: (s) => setState(() => shape = s!),
                      ),
                      const SizedBox(height: 16),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'wide', label: Text('Wide')),
                          ButtonSegment(value: 'narrow', label: Text('Narrow')),
                        ],
                        selected: {width},
                        onSelectionChanged: (s) =>
                            setState(() => width = s.single),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: start,
                        child: const Text('Scan request'),
                      ),
                      OutlinedButton(
                        onPressed: () => send('account'),
                        child: const Text('Show public account QR'),
                      ),
                      if (resultPath != null) Text('Results in $resultPath'),
                    ],
                  ),
                )
              else if (showing) ...[
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: Frame(
                        text: frames[cursor],
                        wide: phase != Phase.account,
                      ),
                    ),
                  ),
                ),
                Text(
                  '${cursor + 1} / ${frames.length}',
                  textAlign: TextAlign.center,
                ),
                if (phase == Phase.showing)
                  FilledButton(
                    onPressed: () => finish(
                      'completion',
                      'Operator confirmed Wallet verification',
                    ),
                    child: const Text('Wallet verified'),
                  ),
              ] else if (phase == Phase.scanning) ...[
                Expanded(
                  child: _Scanner(
                    scan,
                    () => finish('refusal', 'camera unavailable'),
                  ),
                ),
                Text(
                  'Camera attempts $attempts · duplicates $duplicates',
                  textAlign: TextAlign.center,
                ),
              ] else if (phase == Phase.review) ...[
                Expanded(
                  child: Center(
                    child: Text(
                      message,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: () => send('approve'),
                  child: const Text('Sign with public fixture'),
                ),
              ] else
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                ),
              if (phase != Phase.idle &&
                  phase != Phase.done &&
                  phase != Phase.working)
                TextButton(
                  onPressed: () => finish('refusal', 'cancelled'),
                  child: const Text('Reset'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class Frame extends StatelessWidget {
  const Frame({super.key, required this.text, required this.wide});
  final String text;
  final bool wide;
  @override
  Widget build(BuildContext context) {
    final code = QrCode(wide ? 25 : 17, QrErrorCorrectLevel.M)
      ..addAlphaNumeric(text.toUpperCase());
    return LayoutBuilder(
      builder: (context, size) => QrImageView.withQr(
        qr: code,
        backgroundColor: Colors.white,
        padding: EdgeInsets.all(size.maxWidth * 4 / (code.moduleCount + 8)),
      ),
    );
  }
}

class _Scanner extends StatefulWidget {
  const _Scanner(this.detect, this.failure);
  final void Function(BarcodeCapture) detect;
  final VoidCallback failure;
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  final controller = MobileScannerController(
    formats: [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.unrestricted,
  );
  bool failed = false;
  @override
  void dispose() {
    unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MobileScanner(
    controller: controller,
    onDetect: widget.detect,
    errorBuilder: (context, error) {
      if (!failed) {
        failed = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.failure();
        });
      }
      return const Text('Camera unavailable');
    },
  );
}
