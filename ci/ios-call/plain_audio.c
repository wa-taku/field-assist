// GitHubのMacでは、声の処理（エコー除去など）をするAppleの音声装置が、シミュレーターの中で固まり、
// アプリが強制終了される。試験のときだけ、声の処理をしない音声装置に差し替える。
#include <AudioToolbox/AudioToolbox.h>
#include <dispatch/dispatch.h>
#include <execinfo.h>
#include <os/log.h>
#include <stdlib.h>

static AudioComponent find(AudioComponent after, const AudioComponentDescription *wanted) {
  AudioComponentDescription description = *wanted;
  if (description.componentSubType == kAudioUnitSubType_VoiceProcessingIO) {
    description.componentSubType = kAudioUnitSubType_RemoteIO;
    os_log(OS_LOG_DEFAULT, "webrtc: plain audio unit is used for this test");
  }
  return AudioComponentFindNext(after, &description);
}

// 画面の効果音は鳴らさず、呼んだ場所だけを記録する
static void quiet(SystemSoundID sound) {
  void *frames[8];
  int count = backtrace(frames, 8);
  char **names = backtrace_symbols(frames, count);
  for (int i = 1; names && i < count; i++) {
    os_log(OS_LOG_DEFAULT, "webrtc: ui audio %u from %{public}s", (unsigned)sound, names[i]);
  }
  free(names);
}
static void quiet_then(SystemSoundID sound, void (^done)(void)) {
  quiet(sound);
  if (done) dispatch_async(dispatch_get_main_queue(), done);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement, *original;
} table[] = {
    {(const void *)find, (const void *)AudioComponentFindNext},
    {(const void *)quiet, (const void *)AudioServicesPlaySystemSound},
    {(const void *)quiet, (const void *)AudioServicesPlayAlertSound},
    {(const void *)quiet_then, (const void *)AudioServicesPlaySystemSoundWithCompletion},
};
