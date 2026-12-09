import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SeamlessVideoStudioApp());
}

class SeamlessVideoStudioApp extends StatelessWidget {
  const SeamlessVideoStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Seamless AI Video Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00E5FF),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF0D1117),
        cardTheme: CardThemeData(
          color: const Color(0xFF161B22),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF30363D)),
          ),
        ),
      ),
      home: const StudioHomePage(),
    );
  }
}

class SceneItem {
  final String id;
  String prompt;
  String? videoPath;
  String? lastFramePath;
  String status;

  SceneItem({
    required this.id,
    required this.prompt,
    this.videoPath,
    this.lastFramePath,
    this.status = 'Menunggu',
  });
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({super.key});

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> {
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _endpointController = TextEditingController();
  final TextEditingController _promptController = TextEditingController();

  final List<SceneItem> _scenes = [];
  bool _isProcessing = false;
  String _statusLog = 'Siap merender & menggabungkan klip video secara lokal.';
  String? _finalMergedVideoPath;

  static const String _defaultEndpoint =
      'https://generativelanguage.googleapis.com/v1beta/models/veo-2.0-generate-001:predictLongRunning';
  static const int _pollIntervalSeconds = 10;
  static const int _maxPollAttempts = 60; // maksimal sekitar 10 menit

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _apiKeyController.text = prefs.getString('ai_api_key') ?? '';
      _endpointController.text =
          prefs.getString('ai_endpoint') ?? _defaultEndpoint;
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ai_api_key', _apiKeyController.text.trim());
    await prefs.setString('ai_endpoint', _endpointController.text.trim());
    _appendLog('Konfigurasi API tersimpan.');
  }

  void _appendLog(String msg) {
    if (!mounted) return;
    setState(() {
      _statusLog = msg;
    });
  }

  void _setSceneStatus(int index, String status) {
    if (!mounted || index >= _scenes.length) return;
    setState(() {
      _scenes[index].status = status;
    });
  }

  void _addSceneFromPrompt() {
    final text = _promptController.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _scenes.add(
        SceneItem(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          prompt: text,
        ),
      );
      _promptController.clear();
    });
  }

  Future<void> _importLocalVideoClip() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      for (final file in result.files) {
        if (file.path == n
