import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui'; // Required for ImageFilter
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeepDiveApp());
}

// ================= 1. DESIGN SYSTEM =================
class AppTheme {
  static const Color bgDark = Color(0xFF0B1120); // Darker slate
  static const Color bgLight = Color(0xFF1E293B);
  static const Color primary = Color(0xFF0EA5E9); // Sky 500
  static const Color success = Color(0xFF10B981); // Emerald 500
  static const Color danger = Color(0xFFF43F5E); // Rose 500
  static const Color textMain = Color(0xFFF8FAFC);
  static const Color textDim = Color(0xFF94A3B8);

  static ThemeData get darkTheme {
    return ThemeData.dark().copyWith(
      scaffoldBackgroundColor: bgDark,
      primaryColor: primary,
      textTheme: ThemeData.dark().textTheme.apply(
        fontFamily: 'Roboto',
        bodyColor: textMain,
        displayColor: textMain,
      ),
      colorScheme: const ColorScheme.dark(
        primary: primary,
        secondary: success,
        surface: bgLight,
      ),
    );
  }
}

// ================= 2. DATA MODELS =================
enum VoyageState { idle, work, shortBreak, paused }

class LogEntry {
  final String id; // Added ID for reliable deletion
  final String date;
  final String timeRange;
  final String taskName;
  final int focusMinutes;

  LogEntry({
    String? id,
    required this.date,
    required this.timeRange,
    required this.taskName,
    required this.focusMinutes,
  }) : id = id ?? DateTime.now().millisecondsSinceEpoch.toString();

  Map<String, dynamic> toJson() => {
    'id': id,
    'd': date,
    't': timeRange,
    'nm': taskName,
    'f': focusMinutes,
  };

  factory LogEntry.fromJson(Map<String, dynamic> json) {
    return LogEntry(
      id: json['id'],
      date: json['d'] ?? '',
      timeRange: json['t'] ?? '',
      taskName: json['nm'] ?? 'Unknown',
      focusMinutes: json['f'] ?? 0,
    );
  }
}

// ================= 3. CONTROLLER (LOGIC LAYER) =================
class VoyageController extends ChangeNotifier {
  // -- State --
  VoyageState _state = VoyageState.idle;
  VoyageState get state => _state;

  // -- Timer Data --
  int _phaseDuration = 1500;
  int _phaseElapsed = 0;
  int get remainingSeconds => max(0, _phaseDuration - _phaseElapsed);
  double get phaseProgress =>
      (_phaseElapsed / max(1, _phaseDuration)).clamp(0.0, 1.0);

  // -- Voyage Data --
  bool _isActive = false;
  bool get isActive => _isActive;

  int _voyageElapsed = 0;
  int _focusAccumulator = 0;
  double get voyageProgress =>
      (_voyageElapsed / max(1, prefTotal)).clamp(0.0, 1.0);

  DateTime? _startTime;
  Timer? _ticker;

  // -- Preferences --
  String taskName = "Deep Work";
  int prefWork = 1500; // 25m
  int prefBreak = 300; // 5m
  int prefTotal = 3600; // 60m

  // -- History --
  List<LogEntry> _history = [];
  List<LogEntry> get history => List.unmodifiable(_history);

  VoyageController() {
    _loadData();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    prefWork = prefs.getInt('pref_work') ?? 1500;
    prefBreak = prefs.getInt('pref_break') ?? 300;
    prefTotal = prefs.getInt('pref_total') ?? 3600;
    taskName = prefs.getString('pref_task') ?? "Deep Work";

    final logsJson = prefs.getString('history');
    if (logsJson != null) {
      try {
        final List<dynamic> decoded = jsonDecode(logsJson);
        _history = decoded.map((e) => LogEntry.fromJson(e)).toList();
      } catch (e) {
        debugPrint("Error loading logs: $e");
      }
    }

    if (!_isActive) _phaseDuration = prefWork;
    notifyListeners();
  }

  // -- Actions --
  void toggleTimer() {
    if (!_isActive) {
      _startVoyage();
    } else {
      if (_state == VoyageState.paused) {
        _resumeVoyage();
      } else {
        _pauseVoyage();
      }
    }
  }

  void skipPhase() {
    if (!_isActive) return;
    _nextPhase();
  }

  void abortVoyage() {
    if (!_isActive) return;
    _finalizeLog();
    _resetSystem();
  }

  void updateSettings({
    required String task,
    required int work,
    required int brk,
    required int total,
  }) {
    taskName = task;
    prefWork = work * 60;
    prefBreak = brk * 60;
    prefTotal = total * 60;

    if (!_isActive) _phaseDuration = prefWork;

    _saveSettings();
    notifyListeners();
  }

  // -- History Management --
  void deleteLogs(List<String> idsToDelete) {
    _history.removeWhere((log) => idsToDelete.contains(log.id));
    _saveHistory();
    notifyListeners();
  }

  void clearAllLogs() {
    _history.clear();
    _saveHistory();
    notifyListeners();
  }

  // -- Internal Logic --
  void _startVoyage() {
    _isActive = true;
    _startTime = DateTime.now();
    _state = VoyageState.work;
    _phaseDuration = prefWork;
    _phaseElapsed = 0;
    _voyageElapsed = 0;
    _focusAccumulator = 0;
    _startTicker();
    notifyListeners();
  }

  void _pauseVoyage() {
    _state = VoyageState.paused;
    notifyListeners();
  }

  void _resumeVoyage() {
    _state = VoyageState.work;
    notifyListeners();
  }

  void _resetSystem() {
    _isActive = false;
    _state = VoyageState.idle;
    _phaseElapsed = 0;
    _ticker?.cancel();
    notifyListeners();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (_state == VoyageState.paused || _state == VoyageState.idle) return;

    _phaseElapsed++;
    _voyageElapsed++;

    if (_state == VoyageState.work) {
      _focusAccumulator++;
    }

    if (_phaseElapsed >= _phaseDuration) {
      HapticFeedback.mediumImpact();
      _nextPhase();
    }

    if (_voyageElapsed >= prefTotal) {
      HapticFeedback.heavyImpact();
      abortVoyage();
    }

    notifyListeners();
  }

  void _nextPhase() {
    _phaseElapsed = 0;
    if (_state == VoyageState.work) {
      _state = VoyageState.shortBreak;
      _phaseDuration = prefBreak;
    } else {
      _state = VoyageState.work;
      _phaseDuration = prefWork;
    }
    notifyListeners();
  }

  Future<void> _finalizeLog() async {
    if (_focusAccumulator > 60) {
      final now = DateTime.now();
      final start = _startTime ?? now;

      final entry = LogEntry(
        date: DateFormat('MM/dd').format(start),
        timeRange:
            "${DateFormat('HH:mm').format(start)}-${DateFormat('HH:mm').format(now)}",
        taskName: taskName,
        focusMinutes: (_focusAccumulator / 60).floor(),
      );

      _history.insert(0, entry);
      if (_history.length > 50) _history = _history.sublist(0, 50);

      _saveHistory();
    }
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('pref_work', prefWork);
    await prefs.setInt('pref_break', prefBreak);
    await prefs.setInt('pref_total', prefTotal);
    await prefs.setString('pref_task', taskName);
  }

  Future<void> _saveHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(_history.map((e) => e.toJson()).toList());
    await prefs.setString('history', encoded);
  }
}

// ================= 4. UI LAYER (VIEWS) =================

class DeepDiveApp extends StatelessWidget {
  const DeepDiveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Deep Dive',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: const VoyageScreen(),
    );
  }
}

class VoyageScreen extends StatefulWidget {
  const VoyageScreen({super.key});

  @override
  State<VoyageScreen> createState() => _VoyageScreenState();
}

class _VoyageScreenState extends State<VoyageScreen> {
  final VoyageController _controller = VoyageController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, child) {
        return Scaffold(
          appBar: // 1. Set this in your Scaffold:
// extendBodyBehindAppBar: true,

// 2. Use this AppBar:
AppBar(
  centerTitle: true,
  elevation: 0,
  flexibleSpace: Container(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        // A sophisticated Deep Blue to Black gradient
        colors: [Color(0xFF0F2027), Color(0xFF203A43), Color(0xFF2C5364)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
  ),
  title: Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      // Icon adds a "App Logo" feel
      Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.1),
          shape: BoxShape.circle,
        ),
        child: const Icon(Icons.bubble_chart, color: Colors.cyanAccent, size: 16),
      ),
      const SizedBox(width: 10),
      const Text(
        "DeepDive",
        style: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
          color: Colors.white,
        ),
      ),
      const SizedBox(width: 8),
      // "pill" style badge with a glow effect
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.cyanAccent.withOpacity(0.15),
          borderRadius: BorderRadius.circular(4),
          // Subtle glow shadow
          boxShadow: [
            BoxShadow(
              color: Colors.cyanAccent.withOpacity(0.1),
              blurRadius: 4,
              spreadRadius: 0,
            )
          ]
        ),
        child: Text(
          "FOCUS",
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            color: Colors.cyanAccent.shade100,
            letterSpacing: 1.0,
          ),
        ),
      ),
    ],
  ),
),        body: Stack(
            children: [
              // Background Gradient
              Positioned.fill(
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(-0.5, -0.5),
                      radius: 1.5,
                      colors: [
                        Color(0xFF1E293B), // Slate 800
                        AppTheme.bgDark,
                      ],
                    ),
                  ),
                ),
              ),

              // Main Content
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.all(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1000),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isDesktop = constraints.maxWidth > 800;
                          return Column(
                            children: [
                              // === MAIN TITLE ===
                              const Padding(
                                padding: EdgeInsets.only(bottom: 10),
                              ),

                              Flex(
                                direction: isDesktop
                                    ? Axis.horizontal
                                    : Axis.vertical,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Left Column: HUD
                                  Flexible(
                                    flex: isDesktop ? 4 : 0,
                                    child: Center(
                                      child: _HudSection(
                                        controller: _controller,
                                      ),
                                    ),
                                  ),

                                  if (isDesktop) const SizedBox(width: 60),
                                  if (!isDesktop) const SizedBox(height: 40),

                                  // Right Column: Controls
                                  Flexible(
                                    flex: isDesktop ? 5 : 0,
                                    child: Column(
                                      children: [
                                        _SettingsCard(controller: _controller),
                                        const SizedBox(height: 24),
                                        _HistoryCard(controller: _controller),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ================= 5. WIDGET COMPONENTS =================

/// The Heads-Up Display (Rings and Timer)
class _HudSection extends StatefulWidget {
  final VoyageController controller;
  const _HudSection({required this.controller});

  @override
  State<_HudSection> createState() => _HudSectionState();
}

class _HudSectionState extends State<_HudSection>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 0.0, end: 10.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final stateColor = _getStateColor(c.state);

    if (c.state == VoyageState.work && !_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    } else if (c.state != VoyageState.work && _pulseController.isAnimating) {
      _pulseController.stop();
      _pulseController.reset();
    }

    return GlassCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Animated Rings
          AnimatedBuilder(
            animation: _pulseAnimation,
            builder: (ctx, child) {
              return SizedBox(
                width: 280,
                height: 280,
                child: CustomPaint(
                  painter: ModernRingPainter(
                    phasePct: c.phaseProgress,
                    voyagePct: c.voyageProgress,
                    color: stateColor,
                    glowRadius: c.state == VoyageState.work
                        ? _pulseAnimation.value
                        : 0,
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _StatusBadge(state: c.state, color: stateColor),
                        const SizedBox(height: 16),

                        // === ENGAGING SLIDING TIMER ===
                        FluxTimer(
                          seconds: c.remainingSeconds,
                          fontSize: 64,
                          color: AppTheme.textMain,
                        ),

                        const SizedBox(height: 8),
                        Text(
                          c.taskName.toUpperCase(),
                          style: const TextStyle(
                            color: AppTheme.textDim,
                            fontSize: 12,
                            letterSpacing: 2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),

          const SizedBox(height: 40),

          // Main Action Button
          SizedBox(
            width: 260,
            child: ElevatedButton(
              onPressed: c.toggleTimer,
              style: ElevatedButton.styleFrom(
                backgroundColor: c.isActive && c.state != VoyageState.paused
                    ? Colors.white.withValues(alpha: 0.1)
                    : AppTheme.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 22),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: Text(
                _getMainButtonText(c),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ),

          // Secondary Actions (Skip/Abort)
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            child: c.isActive
                ? Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: SizedBox(
                      width: 260,
                      child: Row(
                        children: [
                          Expanded(
                            child: TextButton(
                              onPressed: c.skipPhase,
                              style: TextButton.styleFrom(
                                foregroundColor: AppTheme.textDim,
                              ),
                              child: const Text("SKIP"),
                            ),
                          ),
                          Expanded(
                            child: TextButton(
                              onPressed: c.abortVoyage,
                              style: TextButton.styleFrom(
                                foregroundColor: AppTheme.danger,
                              ),
                              child: const Text("ABORT"),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  String _getMainButtonText(VoyageController c) {
    if (!c.isActive) return "INITIALIZE MISSION";
    return c.state == VoyageState.paused ? "RESUME" : "PAUSE";
  }

  Color _getStateColor(VoyageState s) {
    switch (s) {
      case VoyageState.work:
        return AppTheme.primary;
      case VoyageState.shortBreak:
        return AppTheme.success;
      case VoyageState.paused:
        return AppTheme.danger;
      default:
        return AppTheme.textDim;
    }
  }
}

// === NEW WIDGET: Sliding Digit Timer ===
class FluxTimer extends StatelessWidget {
  final int seconds;
  final double fontSize;
  final Color color;

  const FluxTimer({
    super.key,
    required this.seconds,
    this.fontSize = 60,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final min = seconds ~/ 60;
    final sec = seconds % 60;

    final m1 = min ~/ 10;
    final m2 = min % 10;
    final s1 = sec ~/ 10;
    final s2 = sec % 10;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _SlidingDigit(value: m1, fontSize: fontSize, color: color),
        _SlidingDigit(value: m2, fontSize: fontSize, color: color),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: fontSize * 0.1),
          child: Text(
            ":",
            style: TextStyle(
              fontSize: fontSize * 0.9,
              height: 1,
              color: color.withOpacity(0.5),
            ),
          ),
        ),
        _SlidingDigit(value: s1, fontSize: fontSize, color: color),
        _SlidingDigit(value: s2, fontSize: fontSize, color: color),
      ],
    );
  }
}

class _SlidingDigit extends StatelessWidget {
  final int value;
  final double fontSize;
  final Color color;

  const _SlidingDigit({
    required this.value,
    required this.fontSize,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: fontSize * 1.1,
      width: fontSize * 0.65,
      child: Stack(
        children: [
          // The sliding stack
          AnimatedPositioned(
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutBack,
            top: -value * (fontSize * 1.1),
            left: 0,
            right: 0,
            child: Column(
              children: List.generate(10, (index) {
                return SizedBox(
                  height: fontSize * 1.1,
                  child: Center(
                    child: Text(
                      index.toString(),
                      style: TextStyle(
                        fontSize: fontSize,
                        height: 1.1,
                        fontWeight: FontWeight.w200,
                        color: color,
                        fontFamily: 'Roboto', // Monospaced feel better here
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
          // Gradients to hide edges
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.1, 0.9, 1.0],
                  colors: [
                    AppTheme.bgLight,
                    AppTheme.bgLight.withValues(alpha: 0.0),
                    AppTheme.bgLight.withValues(alpha: 0.0),
                    AppTheme.bgLight,
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final VoyageState state;
  final Color color;
  const _StatusBadge({required this.state, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Text(
        state.name.toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.5,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final VoyageController controller;
  const _SettingsCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    // Local controllers for the form
    final taskCtrl = TextEditingController(text: controller.taskName);
    final workCtrl = TextEditingController(
      text: (controller.prefWork ~/ 60).toString(),
    );
    final breakCtrl = TextEditingController(
      text: (controller.prefBreak ~/ 60).toString(),
    );
    final totalCtrl = TextEditingController(
      text: (controller.prefTotal ~/ 60).toString(),
    );

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.tune, size: 16, color: AppTheme.primary),
              const SizedBox(width: 8),
              const Text(
                "PARAMETERS",
                style: TextStyle(
                  color: AppTheme.primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _ModernInput(label: "Mission Name", controller: taskCtrl),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _ModernInput(
                  label: "Work (m)",
                  controller: workCtrl,
                  isNumber: true,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ModernInput(
                  label: "Break (m)",
                  controller: breakCtrl,
                  isNumber: true,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ModernInput(
                  label: "Total (m)",
                  controller: totalCtrl,
                  isNumber: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: () {
                controller.updateSettings(
                  task: taskCtrl.text,
                  work: int.tryParse(workCtrl.text) ?? 25,
                  brk: int.tryParse(breakCtrl.text) ?? 5,
                  total: int.tryParse(totalCtrl.text) ?? 60,
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("Parameters Updated"),
                    behavior: SnackBarBehavior.floating,
                    width: 200,
                  ),
                );
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textDim,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text("SAVE CONFIGURATION"),
            ),
          ),
        ],
      ),
    );
  }
}

// === MODIFIED HISTORY CARD ===
class _HistoryCard extends StatefulWidget {
  final VoyageController controller;
  const _HistoryCard({required this.controller});

  @override
  State<_HistoryCard> createState() => _HistoryCardState();
}

class _HistoryCardState extends State<_HistoryCard> {
  bool isSelectionMode = false;
  Set<String> selectedIds = {};

  void toggleSelection(String id) {
    setState(() {
      if (selectedIds.contains(id)) {
        selectedIds.remove(id);
      } else {
        selectedIds.add(id);
      }
      if (selectedIds.isEmpty) isSelectionMode = false;
    });
  }

  void startSelection(String id) {
    setState(() {
      isSelectionMode = true;
      selectedIds.add(id);
    });
  }

  void deleteSelected() {
    widget.controller.deleteLogs(selectedIds.toList());
    setState(() {
      selectedIds.clear();
      isSelectionMode = false;
    });
  }

  void confirmClearAll() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.bgLight,
        title: const Text("Wipe Records?"),
        content: const Text("This will permanently delete all flight logs."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel"),
          ),
          TextButton(
            onPressed: () {
              widget.controller.clearAllLogs();
              Navigator.pop(ctx);
            },
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: const Text("Wipe"),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.controller.history;

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.history, size: 16, color: AppTheme.textDim),
                  const SizedBox(width: 8),
                  Text(
                    isSelectionMode
                        ? "${selectedIds.length} SELECTED"
                        : "VOYAGE LOGS",
                    style: TextStyle(
                      color: isSelectionMode
                          ? AppTheme.textMain
                          : AppTheme.textDim,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
              if (isSelectionMode)
                IconButton(
                  icon: const Icon(
                    Icons.delete,
                    color: AppTheme.danger,
                    size: 20,
                  ),
                  onPressed: deleteSelected,
                  tooltip: "Delete Selected",
                )
              else if (history.isNotEmpty)
                IconButton(
                  icon: const Icon(
                    Icons.delete_sweep,
                    color: AppTheme.textDim,
                    size: 20,
                  ),
                  onPressed: confirmClearAll,
                  tooltip: "Clear All",
                ),
            ],
          ),

          const SizedBox(height: 16),

          if (history.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                child: Text(
                  "No records found",
                  style: TextStyle(color: Colors.white24),
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: min(history.length, 5),
              separatorBuilder: (_, __) =>
                  Divider(color: Colors.white.withValues(alpha: 0.05)),
              itemBuilder: (ctx, i) {
                final log = history[i];
                final isSelected = selectedIds.contains(log.id);

                return GestureDetector(
                  onLongPress: () => startSelection(log.id),
                  onTap: isSelectionMode ? () => toggleSelection(log.id) : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    color: isSelected
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.transparent,
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 4,
                    ),
                    child: Row(
                      children: [
                        if (isSelectionMode)
                          Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Icon(
                              isSelected
                                  ? Icons.check_circle
                                  : Icons.radio_button_unchecked,
                              size: 16,
                              color: isSelected
                                  ? AppTheme.primary
                                  : AppTheme.textDim,
                            ),
                          ),

                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            log.date,
                            style: const TextStyle(
                              fontSize: 10,
                              color: AppTheme.textDim,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                log.taskName,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                log.timeRange,
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: AppTheme.textDim,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          "${log.focusMinutes}m",
                          style: const TextStyle(
                            color: AppTheme.success,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

          if (history.length > 5 && !isSelectionMode)
            Center(
              child: TextButton(
                onPressed: () {
                  // In a real app, expand to full screen history
                  setState(() => isSelectionMode = !isSelectionMode);
                },
                child: const Text(
                  "MANAGE RECORDS",
                  style: TextStyle(fontSize: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ================= 6. UTILITY WIDGETS =================

class GlassCard extends StatelessWidget {
  final Widget child;
  const GlassCard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: AppTheme.bgLight.withValues(alpha: 0.6),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.2),
                blurRadius: 20,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

class _ModernInput extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final bool isNumber;

  const _ModernInput({
    required this.label,
    required this.controller,
    this.isNumber = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 10,
            color: AppTheme.textDim,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          keyboardType: isNumber ? TextInputType.number : TextInputType.text,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            filled: true,
            fillColor: Colors.black.withValues(alpha: 0.2),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: AppTheme.primary.withValues(alpha: 0.5),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class ModernRingPainter extends CustomPainter {
  final double phasePct;
  final double voyagePct;
  final Color color;
  final double glowRadius;

  ModernRingPainter({
    required this.phasePct,
    required this.voyagePct,
    required this.color,
    required this.glowRadius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final width = size.width;

    // 1. Voyage Ring (Outer - Thin)
    final outerRadius = (width / 2) - 4;
    final bgPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, outerRadius, bgPaint);

    final voyagePaint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.3)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: outerRadius),
      -pi / 2,
      2 * pi * voyagePct,
      false,
      voyagePaint,
    );

    // 2. Phase Ring (Inner - Thick)
    final innerRadius = outerRadius - 20;

    // Background Track
    final innerBgPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12;
    canvas.drawCircle(center, innerRadius, innerBgPaint);

    // Active Arc
    final innerActivePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 12;

    // Glow Effect
    if (glowRadius > 0) {
      final glowPaint = Paint()
        ..color = color.withValues(alpha: 0.4)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 12
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, glowRadius);

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: innerRadius),
        -pi / 2,
        2 * pi * phasePct,
        false,
        glowPaint,
      );
    }

    // Actual Line
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: innerRadius),
      -pi / 2,
      2 * pi * phasePct,
      false,
      innerActivePaint,
    );
  }

  @override
  bool shouldRepaint(covariant ModernRingPainter old) {
    return old.phasePct != phasePct ||
        old.voyagePct != voyagePct ||
        old.color != color ||
        old.glowRadius != glowRadius;
  }
}
