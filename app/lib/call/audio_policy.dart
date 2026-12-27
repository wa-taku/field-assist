/// 何を聞き、いつ話せるかの判断。通信や画面に依存しないので、単体で確かめられる。
library;

enum TrackRole { camera, microphone, translation }

/// 相手が公開している映像または音声。
class PeerTrack {
  const PeerTrack({
    required this.sid,
    required this.role,
    required this.speaker,
    this.language = '',
  });

  /// 翻訳エージェントのトラック名 `tr|話した人|言語` を読み取る。
  static PeerTrack? translation(String sid, String name) => switch (name.split('|')) {
    ['tr', final speaker, final language] => PeerTrack(
      sid: sid,
      role: TrackRole.translation,
      speaker: speaker,
      language: language,
    ),
    _ => null,
  };

  final String sid;
  final TrackRole role;

  /// 声の主。翻訳音声では、元の発言をした人。
  final String speaker;
  final String language;
}

/// 再生するトラック。訳があるときは訳だけ、ないときは原音を聞く。
Set<String> tracksToPlay({
  required String me,
  required String language,
  required bool translate,
  required Iterable<PeerTrack> tracks,
}) {
  final translations = {
    if (translate)
      for (final t in tracks)
        if (t.role == TrackRole.translation && t.language == language && t.speaker != me)
          t.speaker: t.sid,
  };
  return {
    ...translations.values,
    for (final t in tracks)
      if (t.role == TrackRole.camera ||
          (t.role == TrackRole.microphone && !translations.containsKey(t.speaker)))
        t.sid,
  };
}

enum MicState {
  open,

  /// 自分で止めている。
  muted,

  /// 「押して話す」のボタンを押していない。
  waitingForPress,

  /// 翻訳音声をマイクが拾わないように、自動で止めている。
  held,
}

MicState micState({
  required bool muted,
  required bool pushToTalk,
  required bool pressed,
  required bool translationPlaying,
  required bool speakerReachesMic,
  required bool holdWhilePlaying,
  required bool talkingOver,
}) {
  if (muted) return MicState.muted;
  // 押している間は、本人が話すと決めたので止めない（再生のほうを消す）
  if (pushToTalk) return pressed ? MicState.open : MicState.waitingForPress;
  // 話している途中で相手の訳が流れ始めたときは、止めない。止めると、発言が途中で消えてしまう
  if (holdWhilePlaying && speakerReachesMic && translationPlaying && !talkingOver) {
    return MicState.held;
  }
  return MicState.open;
}
