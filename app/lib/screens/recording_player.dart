import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../l10n/strings.dart';

/// 録画1本の再生。
class RecordingPlayer extends StatefulWidget {
  const RecordingPlayer({super.key, required this.url});

  final Uri url;

  @override
  State<RecordingPlayer> createState() => _RecordingPlayerState();
}

class _RecordingPlayerState extends State<RecordingPlayer> {
  late final _player = VideoPlayerController.networkUrl(widget.url);

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _player.initialize();
    } on Object catch (error) {
      debugPrint('could not open the recording: ${error.runtimeType}'); // URLには署名が含まれる
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    unawaited(_player.dispose());
    super.dispose();
  }

  static String _time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _player,
    builder: (context, value, _) {
      final strings = Strings.of(context);
      if (value.hasError) {
        return Padding(padding: const EdgeInsets.all(16), child: Text(strings.playbackFailed));
      }
      final length = value.duration.inMilliseconds.toDouble();
      final position = value.position.inMilliseconds.toDouble().clamp(0.0, length);
      return Column(
        children: [
          ColoredBox(
            color: Colors.black,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.5),
              child: Center(
                heightFactor: 1,
                child: value.isInitialized
                    ? AspectRatio(aspectRatio: value.aspectRatio, child: VideoPlayer(_player))
                    : const Padding(
                        padding: EdgeInsets.all(48),
                        child: CircularProgressIndicator(),
                      ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 16, 0),
            child: Row(
              children: [
                IconButton(
                  iconSize: 36,
                  tooltip: value.isPlaying ? strings.pause : strings.play,
                  icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
                  onPressed: !value.isInitialized
                      ? null
                      : value.isPlaying
                      ? _player.pause
                      : _player.play,
                ),
                Expanded(
                  child: Slider(
                    max: length == 0 ? 1 : length,
                    value: position,
                    onChanged: value.isInitialized
                        ? (ms) => _player.seekTo(Duration(milliseconds: ms.round()))
                        : null,
                  ),
                ),
                Text('${_time(value.position)} / ${_time(value.duration)}'),
              ],
            ),
          ),
        ],
      );
    },
  );
}
