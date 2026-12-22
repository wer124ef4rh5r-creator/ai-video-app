import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ffmpeg_kit_flutter_min_gpl/ffmpeg_kit.dart';
import 'package:video_player/video_player.dart';
import 'main.dart';

class FreeStudioPage extends StatefulWidget {
  const FreeStudioPage({super.key});

  @override
  State<FreeStudioPage> createState() => _FreeStudioPageState();
}

class _FreeStudioPageState extends State<FreeStudioPage> {
  final _tts = FlutterTts();
  final _textController = TextEditingController();
  final List<XFile> _images = [];
  String _language = 'ar';
  bool _busy = false;
  String _status = '';
  VideoPlayerController? _player;

  Future<void> _pickImages() async {
    final files = await ImagePicker().pickMultiImage();
    if (files.isNotEmpty) setState(() => _images.addAll(files));
  }

  // تقسيم السكريبت: اسم الشخصية ثم نقطتان ثم الكلام
  List<MapEntry<String, String>> _parseScript(String text) {
    final result = <MapEntry<String, String>>[];
    for (final line in text.split('\n')) {
      final l = line.trim();
      if (l.isEmpty) continue;
      final i = l.indexOf(':');
      if (i > 0 && i < 25) {
        result.add(MapEntry(l.substring(0, i).trim(), l.substring(i + 1).trim()));
      } else {
        result.add(MapEntry('الراوي', l));
      }
    }
    return result;
  }

  // توليد مقطع صوتي لكل سطر بصوت مختلف لكل شخصية
  Future<List<String>> _buildVoiceClips(String dirPath) async {
    final lines = _parseScript(_textController.text);
    final voices = await _tts.getVoices as List;
    final prefix = _language == 'ar' ? 'ar' : 'en';
    final available = voices
        .where((v) => (v['locale'] ?? '').toString().toLowerCase().startsWith(prefix))
        .toList();

    final assigned = <String, int>{};
    final clips = <String>[];
    final pitches = [1.0, 0.8, 1.2, 0.9, 1.1];

    for (var i = 0; i < lines.length; i++) {
      final idx = assigned.putIfAbsent(lines[i].key, () => assigned.length);
      if (available.isNotEmpty) {
        final v = available[idx % available.length];
        await _tts.setVoice({'name': v['name'], 'locale': v['locale']});
      }
      await _tts.setPitch(pitches[idx % pitches.length]);
      await _tts.setSpeechRate(0.45);
      final fileName = 'clip_$i.wav';
      await _tts.synthesizeToFile(lines[i].value, fileName, true);
      await Future.delayed(const Duration(seconds: 2));
      clips.add('$dirPath/$fileName');
    }
    return clips;
  }

  double _estimateSeconds(String text) {
    final words = text.trim().split(RegExp(r'\s+')).length;
    return words / 2.2;
  }

  Future<void> _createVideo() async {
    if (_images.isEmpty || _textController.text.trim().isEmpty) {
      setState(() => _status = 'أضف صوراً واكتب النص أولاً');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'جاري تحويل النص إلى صوت...';
    });

    final dir = await getTemporaryDirectory();
    final audioPath = '${dir.path}/voice.wav';
    final outPath = '${dir.path}/final_video.mp4';

    await _tts.setLanguage(_language == 'ar' ? 'ar-SA' : 'en-US');
    final clips = await _buildVoiceClips(dir.path);

    final audioList = File('${dir.path}/audio.txt');
    await audioList.writeAsString(clips.map((c) => "file '$c'").join('\n'));
    await FFmpegKit.execute(
      '-y -f concat -safe 0 -i ${audioList.path} -c copy $audioPath',
    );

    if (!await File(audioPath).exists()) {
      setState(() {
        _busy = false;
        _status = 'تعذّر إنشاء الصوت على هذا الجهاز';
      });
      return;
    }

    final totalSeconds = _estimateSeconds(_textController.text);
    final perImage = (totalSeconds / _images.length).clamp(2.0, 30.0);

    setState(() => _status = 'جاري تركيب الفيديو...');

    const fade = 0.8;
    final n = _images.length;
    final each = perImage + fade;

    final inputs = StringBuffer();
    for (final img in _images) {
      inputs.write('-loop 1 -t $each -i "${img.path}" ');
    }

    final filters = StringBuffer();
    final frames = (each * 25).round();
    for (var i = 0; i < n; i++) {
      filters.write(
        '[$i:v]scale=1600:900:force_original_aspect_ratio=increase,'
        'crop=1600:900,'
        "zoompan=z='min(zoom+0.0006,1.15)':d=$frames:"
        "x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':s=1280x720:fps=25,"
        'setsar=1,format=yuv420p[v$i];',
      );
    }

    String last = '[v0]';
    for (var i = 1; i < n; i++) {
      final offset = (perImage * i).toStringAsFixed(2);
      final out = i == n - 1 ? '[vout]' : '[x$i]';
      filters.write(
        '$last[v$i]xfade=transition=fade:duration=$fade:offset=$offset$out;',
      );
      last = out;
    }
    var graph = filters.toString();
    if (graph.endsWith(';')) graph = graph.substring(0, graph.length - 1);
    if (n == 1) graph = graph.replaceAll(';', '') + ';[v0]null[vout]';

    final cmd = '-y $inputs-i $audioPath '
        '-filter_complex "$graph" '
        '-map "[vout]" -map $n:a '
        '-c:v libx264 -r 25 -c:a aac -shortest $outPath';

    await FFmpegKit.execute(cmd);

    _player?.dispose();
    _player = VideoPlayerController.file(File(outPath));
    await _player!.initialize();
    await _player!.play();

    setState(() {
      _busy = false;
      _status = 'تم إنشاء الفيديو';
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionCard(
          title: '١. الصور',
          child: OutlinedButton.icon(
            onPressed: _pickImages,
            icon: const Icon(Icons.add_photo_alternate_outlined),
            label: Text('إضافة صور (${_images.length})'),
          ),
        ),
        SectionCard(
          title: '٢. السكريبت والصوت',
          child: Column(
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'ar', label: Text('عربي')),
                  ButtonSegment(value: 'en', label: Text('English')),
                ],
                selected: {_language},
                onSelectionChanged: (s) => setState(() => _language = s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _textController,
                maxLines: 8,
                decoration: InputDecoration(
                  hintText: 'الراوي: ...\nأحمد: ...',
                  filled: true,
                  fillColor: AppColors.surfaceLight,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ],
          ),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _createVideo,
          icon: const Icon(Icons.movie),
          label: const Text('أنشئ الفيديو'),
        ),
        const SizedBox(height: 12),
        if (_busy) const LinearProgressIndicator(),
        Text(_status, style: const TextStyle(color: AppColors.textSecondary)),
        if (_player != null && _player!.value.isInitialized)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: AspectRatio(
              aspectRatio: _player!.value.aspectRatio,
              child: VideoPlayer(_player!),
            ),
          ),
      ],
    );
  }
}
