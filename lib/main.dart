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

class _VeoAttempt {
  final String label;
  final bool withImage;
  final String aspectRatio;
  const _VeoAttempt(this.label, this.withImage, this.aspectRatio);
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
  static const int _maxPollAttempts = 60;

  // Urutan percobaan jika server menolak (HTTP 400).
  static const List<_VeoAttempt> _attempts = [
    _VeoAttempt('dengan gambar awal, 9:16', true, '9:16'),
    _VeoAttempt('tanpa gambar awal, 9:16', false, '9:16'),
    _VeoAttempt('tanpa gambar awal, 16:9', false, '16:9'),
  ];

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
        if (file.path == null) continue;
        final framePath = await _extractLastFrame(file.path!);
        if (!mounted) return;
        setState(() {
          _scenes.add(
            SceneItem(
              id: '${DateTime.now().microsecondsSinceEpoch}',
              prompt: 'Klip Lokal: ${file.name}',
              videoPath: file.path,
              lastFramePath: framePath,
              status: 'Siap',
            ),
          );
        });
      }
      _appendLog(
          '${result.files.length} klip lokal berhasil dimuat & diekstrak frame akhirnya.');
    } catch (e) {
      _appendLog('Gagal memuat klip: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<String?> _extractLastFrame(String videoPath) async {
    final tempDir = await getTemporaryDirectory();
    final outFrame =
        '${tempDir.path}/frame_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final cmd = '-sseof -0.1 -i "$videoPath" -update 1 -q:v 2 "$outFrame" -y';
    final session = await FFmpegKit.execute(cmd);
    final returnCode = await session.getReturnCode();
    if (ReturnCode.isSuccess(returnCode) && File(outFrame).existsSync()) {
      return outFrame;
    }
    return null;
  }

  Future<http.Response> _submitVeoRequest(
    Uri uri,
    String prompt,
    String? imageB64,
    String aspectRatio,
  ) {
    final instance = <String, dynamic>{'prompt': prompt};
    if (imageB64 != null) {
      instance['image'] = {
        'bytesBase64Encoded': imageB64,
        'mimeType': 'image/jpeg',
      };
    }
    return http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'instances': [instance],
        'parameters': {'aspectRatio': aspectRatio},
      }),
    );
  }

  String? _extractVideoUri(Map<String, dynamic> op) {
    try {
      final response = op['response'];
      if (response is Map) {
        final gen = response['generateVideoResponse'];
        if (gen is Map) {
          final samples = gen['generatedSamples'];
          if (samples is List && samples.isNotEmpty) {
            final video = samples[0]['video'];
            if (video is Map && video['uri'] != null) {
              return video['uri'].toString();
            }
          }
        }
        final videos = response['videos'];
        if (videos is List && videos.isNotEmpty && videos[0] is Map) {
          final v = videos[0] as Map;
          if (v['uri'] != null) return v['uri'].toString();
        }
      }
    } catch (_) {}
    return null;
  }

  String? _extractFilterReason(Map<String, dynamic> op) {
    try {
      final gen = op['response']?['generateVideoResponse'];
      if (gen is Map && gen['raiMediaFilteredReasons'] is List) {
        final reasons = gen['raiMediaFilteredReasons'] as List;
        if (reasons.isNotEmpty) return reasons.join('; ');
      }
    } catch (_) {}
    return null;
  }

  String _shortBody(String body) =>
      body.length > 600 ? '${body.substring(0, 600)}...' : body;

  Future<void> _generateSceneWithAI(int index) async {
    final apiKey = _apiKeyController.text.trim();
    final endpoint = _endpointController.text.trim();
    if (apiKey.isEmpty || endpoint.isEmpty) {
      _appendLog(
          'Isi API Key & Endpoint terlebih dahulu pada panel konfigurasi.');
      return;
    }

    setState(() {
      _isProcessing = true;
      _scenes[index].status = 'Mengirim...';
    });

    try {
      String? prevFrameB64;
      if (index > 0 && _scenes[index - 1].lastFramePath != null) {
        final prevFile = File(_scenes[index - 1].lastFramePath!);
        if (prevFile.existsSync()) {
          prevFrameB64 = base64Encode(await prevFile.readAsBytes());
        }
      }

      final endpointUri = Uri.parse(endpoint);
      final submitUri = endpointUri.replace(queryParameters: {
        ...endpointUri.queryParameters,
        'key': apiKey,
      });
      final prompt = _scenes[index].prompt;

      http.Response? response;
      String log = '';

      for (final attempt in _attempts) {
        if (attempt.withImage && prevFrameB64 == null) continue;
        _setSceneStatus(index, 'Mengirim (${attempt.label})...');
        response = await _submitVeoRequest(
          submitUri,
          prompt,
          attempt.withImage ? prevFrameB64 : null,
          attempt.aspectRatio,
        );
        if (response.statusCode == 200 || response.statusCode == 201) break;

        log += 'Percobaan ${attempt.label} -> ${response.statusCode}: '
            '${_shortBody(response.body)}\n\n';
        if (response.statusCode != 400) break;
      }

      if (response == null ||
          (response.statusCode != 200 && response.statusCode != 201)) {
        final code = response?.statusCode ?? 0;
        _setSceneStatus(index, 'Gagal ($code)');
        _appendLog('API Error $code\n\n$log');
        return;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      String? videoUrl = (data['videoUri'] ?? data['uri'])?.toString();

      if (videoUrl == null) {
        final opName = data['name']?.toString();
        if (opName == null) {
          _setSceneStatus(index, 'Error');
          _appendLog('Respons server tidak berisi nama operasi:\n${response.body}');
          return;
        }

        final pollUri = Uri.parse(
            '${endpointUri.scheme}://${endpointUri.host}/v1beta/$opName');

        for (int attempt = 1; attempt <= _maxPollAttempts; attempt++) {
          if (!mounted) return;
          final elapsed = attempt * _pollIntervalSeconds;
          _setSceneStatus(index, 'Merender AI... (${elapsed}s)');
          _appendLog(
              'Scene #${index + 1}: menunggu hasil dari server (${elapsed}s)...');

          await Future.delayed(const Duration(seconds: _pollIntervalSeconds));

          final pollResponse = await http.get(
            pollUri.replace(queryParameters: {
              ...pollUri.queryParameters,
              'key': apiKey,
            }),
          );

          if (pollResponse.statusCode != 200) {
            _setSceneStatus(index, 'Gagal (${pollResponse.statusCode})');
            _appendLog(
                'Polling error ${pollResponse.statusCode}:\n${pollResponse.body}');
            return;
          }

          final op = jsonDecode(pollResponse.body) as Map<String, dynamic>;
          if (op['done'] == true) {
            if (op['error'] != null) {
              _setSceneStatus(index, 'Gagal');
              _appendLog('Server menolak permintaan:\n${jsonEncode(op['error'])}');
              return;
            }
            videoUrl = _extractVideoUri(op);
            if (videoUrl == null) {
              final reason = _extractFilterReason(op);
              _setSceneStatus(index, 'Ditolak');
              _appendLog(reason != null
                  ? 'Video diblokir filter keamanan: $reason'
                  : 'Operasi selesai tetapi video tidak ditemukan:\n${pollResponse.body}');
              return;
            }
            break;
          }
        }

        if (videoUrl == null) {
          _setSceneStatus(index, 'Waktu habis');
          _appendLog(
              'Render melebihi batas waktu ${(_maxPollAttempts * _pollIntervalSeconds) ~/ 60} menit. Coba lagi.');
          return;
        }
      }

      _setSceneStatus(index, 'Mengunduh...');
      _appendLog('Scene #${index + 1}: mengunduh video...');

      final downloadResponse = await http.get(
        Uri.parse(videoUrl),
        headers: {'x-goog-api-key': apiKey},
      );

      if (downloadResponse.statusCode != 200) {
        _setSceneStatus(index, 'Gagal unduh (${downloadResponse.statusCode})');
        _appendLog(
            'Gagal mengunduh video: ${downloadResponse.statusCode}\n${downloadResponse.body}');
        return;
      }

      final dir = await getApplicationDocumentsDirectory();
      final localPath =
          '${dir.path}/scene_${index}_${DateTime.now().millisecondsSinceEpoch}.mp4';
      await File(localPath).writeAsBytes(downloadResponse.bodyBytes);
      final framePath = await _extractLastFrame(localPath);

      if (!mounted) return;
      setState(() {
        _scenes[index].videoPath = localPath;
        _scenes[index].lastFramePath = framePath;
        _scenes[index].status = 'Selesai';
      });
      _appendLog('Scene #${index + 1} berhasil dirender & frame akhir dikunci.');
    } catch (e) {
      _setSceneStatus(index, 'Error');
      _appendLog('Kesalahan: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _stitchAllScenesLocally() async {
    final readyClips = _scenes
        .where((s) => s.videoPath != null && File(s.videoPath!).existsSync())
        .toList();

    if (readyClips.length < 2) {
      _appendLog('Minimal dibutuhkan 2 klip video yang siap untuk digabungkan.');
      return;
    }

    setState(() => _isProcessing = true);
    _appendLog('Menggabungkan ${readyClips.length} klip dengan FFmpeg lokal...');

    try {
      final tempDir = await getTemporaryDirectory();
      final docDir = await getApplicationDocumentsDirectory();
      final listFile = File('${tempDir.path}/concat_list.txt');

      final buffer = StringBuffer();
      for (final clip in readyClips) {
        final escapedPath = clip.videoPath!.replaceAll("'", "'\\''");
        buffer.writeln("file '$escapedPath'");
      }
      await listFile.writeAsString(buffer.toString());

      final outputPath =
          '${docDir.path}/Seamless_Master_${DateTime.now().millisecondsSinceEpoch}.mp4';

      final cmd =
          '-f concat -safe 0 -i "${listFile.path}" -c:v libx264 -preset ultrafast -crf 22 -c:a aac -b:a 128k -pix_fmt yuv420p "$outputPath" -y';

      final session = await FFmpegKit.execute(cmd);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode) && File(outputPath).existsSync()) {
        if (!mounted) return;
        setState(() {
          _finalMergedVideoPath = outputPath;
        });
        _appendLog('SUKSES! Video master tersimpan di:\n$outputPath');
      } else {
        final logs = await session.getOutput();
        _appendLog('FFmpeg gagal menggabungkan video:\n$logs');
      }
    } catch (e) {
      _appendLog('Error saat stitching FFmpeg: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _shareFinalVideo() async {
    if (_finalMergedVideoPath == null ||
        !File(_finalMergedVideoPath!).existsSync()) {
      return;
    }
    await Share.shareXFiles(
      [XFile(_finalMergedVideoPath!)],
      text: 'Seamless AI Video Studio - Master Export',
    );
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _endpointController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Seamless AI Video Studio',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        backgroundColor: const Color(0xFF161B22),
        actions: [
          IconButton(
            icon: const Icon(Icons.video_library_outlined),
            tooltip: 'Impor Klip Lokal',
            onPressed: _isProcessing ? null : _importLocalVideoClip,
          ),
        ],
      ),
      body: Column(
        children: [
          ExpansionTile(
            title: const Text(
              'Konfigurasi AI Video API',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            leading:
                const Icon(Icons.vpn_key_outlined, color: Color(0xFF00E5FF)),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            children: [
              TextField(
                controller: _apiKeyController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'API Key',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _endpointController,
                decoration: const InputDecoration(
                  labelText: 'Endpoint URL',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _saveSettings,
                  icon: const Icon(Icons.save, size: 16),
                  label: const Text('Simpan Konfigurasi'),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _promptController,
                    decoration: const InputDecoration(
                      hintText: 'Tulis prompt scene berikutnya...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _addSceneFromPrompt(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _addSceneFromPrompt,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          Expanded(
            child: _scenes.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.movie_creation_outlined,
                              size: 48, color: Colors.grey),
                          const SizedBox(height: 12),
                          const Text(
                            'Belum ada scene di timeline.\nTambahkan prompt AI atau impor klip MP4 dari galeri.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey),
                          ),
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            onPressed:
                                _isProcessing ? null : _importLocalVideoClip,
                            icon: const Icon(Icons.folder_open),
                            label: const Text('Pilih Video Lokal (MP4)'),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _scenes.length,
                    itemBuilder: (context, index) {
                      final item = _scenes[index];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: const Color(0xFF00E5FF)
                                .withValues(alpha: 0.15),
                            child: Text(
                              '${index + 1}',
                              style: const TextStyle(
                                  color: Color(0xFF00E5FF),
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                          title: Text(
                            item.prompt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14),
                          ),
                          subtitle: Text(
                            'Status: ${item.status}${item.lastFramePath != null ? ' • Last-Frame Locked' : ''}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (item.videoPath == null)
                                IconButton(
                                  icon: const Icon(Icons.play_arrow_rounded,
                                      color: Color(0xFF00E5FF)),
                                  tooltip: 'Render Scene AI',
                                  onPressed: _isProcessing
                                      ? null
                                      : () => _generateSceneWithAI(index),
                                ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.redAccent),
                                onPressed: _isProcessing
                                    ? null
                                    : () {
                                        setState(() {
                                          _scenes.removeAt(index);
                                        });
                                      },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: const BoxDecoration(
              color: Color(0xFF161B22),
              border: Border(top: BorderSide(color: Color(0xFF30363D))),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_isProcessing) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                ],
                // Pesan status bisa digulir dan dipilih (disalin) penuh.
                SizedBox(
                  height: 120,
                  child: SingleChildScrollView(
                    child: SelectableText(
                      _statusLog,
                      style: const TextStyle(
                          fontSize: 12, color: Colors.white70),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed:
                            _isProcessing ? null : _stitchAllScenesLocally,
                        icon: const Icon(Icons.merge_type),
                        label: const Text('Gabungkan Seamless (FFmpeg)'),
                      ),
                    ),
                    if (_finalMergedVideoPath != null) ...[
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        onPressed: _shareFinalVideo,
                        icon: const Icon(Icons.share),
                        tooltip: 'Bagikan / Simpan MP4',
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
