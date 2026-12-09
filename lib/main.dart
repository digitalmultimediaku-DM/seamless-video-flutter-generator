import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  runApp(const SeamlessVideoApp());
}

class SeamlessVideoApp extends StatelessWidget {
  const SeamlessVideoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Seamless AI Video Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF7C3AED),
          secondary: Color(0xFFA78BFA),
          surface: Color(0xFF1E293B),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;

  // Tab 1: Gemini Prompt Generator
  final _apiKeyCtrl = TextEditingController();
  final _storyCtrl = TextEditingController();
  double _sceneCount = 3;
  String _ratio = '9:16';
  bool _isGenerating = false;
  String _initialImagePrompt = '';
  List<String> _motionPrompts = [];

  // Tab 2: Local FFmpeg Stitcher & Last Frame Extractor
  List<File> _selectedClips = [];
  bool _isProcessingVideo = false;
  String _ffmpegStatus = 'Belum ada proses.';
  String? _outputFilePath;

  @override
  void initState() {
    super.initState();
    _loadApiKey();
  }

  Future<void> _loadApiKey() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _apiKeyCtrl.text = prefs.getString('gemini_api_key') ?? '';
    });
  }

  Future<void> _generatePrompts() async {
    final apiKey = _apiKeyCtrl.text.trim();
    final story = _storyCtrl.text.trim();
    if (apiKey.isEmpty || story.isEmpty) {
      _showSnack('Isi API Key dan Ide Cerita terlebih dahulu!');
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gemini_api_key', apiKey);

    setState(() => _isGenerating = true);

    final systemPrompt = '''
Kamu adalah sutradara film animasi. Pecah ide cerita berikut menjadi ${_sceneCount.toInt()} adegan berurutan yang menyambung mulus (continuous shot) dengan rasio aspek $_ratio.
Aturan:
1. 'initial_image_prompt': Deskripsi visual detail dalam bahasa Inggris HANYA untuk awal adegan 1 (gaya visual, pencahayaan, subjek, rasio $_ratio).
2. 'motion_prompts': Daftar berisi ${_sceneCount.toInt()} instruksi gerakan kamera dan aksi subjek dalam bahasa Inggris yang menyambung mulus dari akhir adegan sebelumnya, serta mempertahankan gaya visual yang sama.
Format output wajib JSON:
{"initial_image_prompt": "string", "motion_prompts": ["adegan 1...", "adegan 2..."]}

Ide Cerita: $story''';

    try {
      final url = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=$apiKey');
      final res = await http.post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'contents': [
            {
              'parts': [
                {'text': systemPrompt}
              ]
            }
          ],
          'generationConfig': {'responseMimeType': 'application/json'}
        }),
      );

      final data = jsonDecode(res.body);
      if (res.statusCode != 200) {
        throw Exception(data['error']?['message'] ?? 'Gagal memanggil API');
      }

      final text = data['candidates'][0]['content']['parts'][0]['text'];
      final parsed = jsonDecode(text);

      setState(() {
        _initialImagePrompt = parsed['initial_image_prompt'] ?? '';
        _motionPrompts = List<String>.from(parsed['motion_prompts'] ?? []);
      });
    } catch (e) {
      _showSnack('Error: $e');
    } finally {
      setState(() => _isGenerating = false);
    }
  }

  Future<void> _pickVideos() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: true,
    );
    if (result != null) {
      final files = result.paths.whereType<String>().map((p) => File(p)).toList();
      files.sort((a, b) => a.path.split('/').last.compareTo(b.path.split('/').last));
      setState(() {
        _selectedClips = files;
        _ffmpegStatus = '${files.length} klip dipilih & diurutkan.';
        _outputFilePath = null;
      });
    }
  }

  Future<void> _stitchVideos() async {
    if (_selectedClips.length < 2) {
      _showSnack('Pilih minimal 2 file video MP4!');
      return;
    }

    setState(() {
      _isProcessingVideo = true;
      _ffmpegStatus = 'Menggabungkan ${_selectedClips.length} klip secara lokal...';
    });

    try {
      final dir = await getApplicationDocumentsDirectory();
      final listFile = File('${dir.path}/playlist.txt');
      final lines = _selectedClips.map((f) => "file '${f.path}'").join('\n');
      await listFile.writeAsString(lines);

      final outPath = '${dir.path}/seamless_output_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final cmd = '-y -f concat -safe 0 -i "${listFile.path}" -c copy "$outPath"';

      final session = await FFmpegKit.execute(cmd);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode)) {
        setState(() {
          _outputFilePath = outPath;
          _ffmpegStatus = 'Selesai! Video digabung tanpa putus.';
        });
      } else {
        final logs = await session.getAllLogsAsString();
        setState(() => _ffmpegStatus = 'Gagal FFmpeg: $logs');
      }
    } catch (e) {
      setState(() => _ffmpegStatus = 'Error: $e');
    } finally {
      setState(() => _isProcessingVideo = false);
    }
  }

  Future<void> _extractLastFrame() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result == null || result.files.single.path == null) return;

    final videoPath = result.files.single.path!;
    setState(() {
      _isProcessingVideo = true;
      _ffmpegStatus = 'Mengekstrak frame terakhir (Last Frame)...';
    });

    try {
      final dir = await getApplicationDocumentsDirectory();
      final outImg = '${dir.path}/last_frame_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final cmd = '-y -sseof -0.1 -i "$videoPath" -update 1 -q:v 2 "$outImg"';

      final session = await FFmpegKit.execute(cmd);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode)) {
        setState(() {
          _outputFilePath = outImg;
          _ffmpegStatus = 'Berhasil ekstrak Last Frame! Siap dibagikan/simpan.';
        });
      } else {
        setState(() => _ffmpegStatus = 'Gagal mengekstrak frame.');
      }
    } finally {
      setState(() => _isProcessingVideo = false);
    }
  }

  void _copyText(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _showSnack('Prompt berhasil disalin!');
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Seamless AI Video Studio'),
        backgroundColor: const Color(0xFF1E293B),
      ),
      body: _tabIndex == 0 ? _buildPromptTab() : _buildFfmpegTab(),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        backgroundColor: const Color(0xFF1E293B),
        selectedItemColor: const Color(0xFFA78BFA),
        onTap: (i) => setState(() => _tabIndex = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.auto_awesome), label: '1. Prompt Berantai'),
          BottomNavigationBarItem(icon: Icon(Icons.movie_filter), label: '2. FFmpeg Lokal'),
        ],
      ),
    );
  }

  Widget _buildPromptTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _apiKeyCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Gemini API Key (AIzaSy...)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _storyCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Ide Cerita Video',
                    hintText: 'Contoh: Seekor kucing astronot menjelajahi hutan kristal...',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Jumlah Klip: ${_sceneCount.toInt()}'),
                          Slider(
                            value: _sceneCount,
                            min: 2,
                            max: 10,
                            divisions: 8,
                            onChanged: (v) => setState(() => _sceneCount = v),
                          ),
                        ],
                      ),
                    ),
                    DropdownButton<String>(
                      value: _ratio,
                      items: const [
                        DropdownMenuItem(value: '9:16', child: Text('9:16 (Shorts)')),
                        DropdownMenuItem(value: '16:9', child: Text('16:9 (YouTube)')),
                      ],
                      onChanged: (v) => setState(() => _ratio = v ?? '9:16'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF7C3AED),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: _isGenerating ? null : _generatePrompts,
                  child: Text(_isGenerating ? 'Menyusun Skenario...' : 'Buat Skenario & Prompt'),
                ),
              ],
            ),
          ),
        ),
        if (_initialImagePrompt.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildPromptCard('Prompt Gambar Pembuka (Frame 0)', _initialImagePrompt),
        ],
        ..._motionPrompts.asMap().entries.map((entry) {
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _buildPromptCard('Klip ${entry.key + 1} (Picture to Video)', entry.value),
          );
        }),
      ],
    );
  }

  Widget _buildPromptCard(String title, String content) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFA78BFA))),
            const SizedBox(height: 8),
            Text(content),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _copyText(content),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Salin'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFfmpegTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('A. Gabungkan Klip MP4 Berantai (Offline)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                const Text('Pilih file clip_1.mp4, clip_2.mp4, dst. dari penyimpanan HP.'),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _isProcessingVideo ? null : _pickVideos,
                  icon: const Icon(Icons.video_library),
                  label: Text('Pilih Klip MP4 (${_selectedClips.length} dipilih)'),
                ),
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
                  onPressed: _isProcessingVideo ? null : _stitchVideos,
                  icon: const Icon(Icons.merge_type),
                  label: const Text('Gabungkan Semua Klip'),
                ),
                const Divider(height: 28),
                const Text('B. Ekstrak Last Frame (Untuk Sambung Klip)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _isProcessingVideo ? null : _extractLastFrame,
                  icon: const Icon(Icons.image),
                  label: const Text('Ambil Frame Terakhir dari Video'),
                ),
                const SizedBox(height: 16),
                Text('Status: $_ffmpegStatus', style: const TextStyle(color: Colors.amberAccent)),
                if (_outputFilePath != null) ...[
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.teal),
                    onPressed: () => Share.shareXFiles([XFile(_outputFilePath!)]),
                    icon: const Icon(Icons.share),
                    label: const Text('Simpan / Bagikan Hasil File'),
                  ),
                ]
              ],
            ),
          ),
        ),
      ],
    );
  }
}
