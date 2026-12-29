// GitHubのMacでは、声の処理（エコー除去など）をするAppleの音声装置が、シミュレーターの中で固まり、
// アプリが強制終了される。試験のときだけ、声の処理をしない音声装置に差し替える。
#include <AudioToolbox/AudioToolbox.h>
#include <os/log.h>

static AudioComponent find(AudioComponent after, const AudioComponentDescription *wanted) {
  AudioComponentDescription description = *wanted;
  if (description.componentSubType == kAudioUnitSubType_VoiceProcessingIO) {
    description.componentSubType = kAudioUnitSubType_RemoteIO;
    os_log(OS_LOG_DEFAULT, "webrtc: plain audio unit is used for this test");
  }
  return AudioComponentFindNext(after, &description);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement, *original;
} table = {(const void *)find, (const void *)AudioComponentFindNext};
