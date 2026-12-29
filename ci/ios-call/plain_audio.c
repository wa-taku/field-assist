// シミュレーターの音声装置は、マイクを使い始めるときに作り直される。その瞬間に画面の効果音が古い装置を
// 使い始めると固まり、アプリが強制終了される。試験のときだけ、マイクの装置を作った後に少し待って、重なりを避ける。
// 声の処理（エコー除去など）をする装置はGitHubのMacで確かめていないので、しない装置に替える。
#include <AudioToolbox/AudioToolbox.h>
#include <os/log.h>
#include <unistd.h>

static AudioComponent plain;

static AudioComponent find(AudioComponent after, const AudioComponentDescription *wanted) {
  AudioComponentDescription description = *wanted;
  if (description.componentSubType != kAudioUnitSubType_VoiceProcessingIO) return AudioComponentFindNext(after, wanted);
  description.componentSubType = kAudioUnitSubType_RemoteIO;
  return plain = AudioComponentFindNext(after, &description);
}

static OSStatus create(AudioComponent component, AudioComponentInstance *instance) {
  static int waited;
  OSStatus result = AudioComponentInstanceNew(component, instance);
  if (component == plain && !waited++) {
    os_log(OS_LOG_DEFAULT, "webrtc: waiting for ui audio");
    sleep(4);
  }
  return result;
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement, *original;
} table[] = {
    {(const void *)find, (const void *)AudioComponentFindNext},
    {(const void *)create, (const void *)AudioComponentInstanceNew},
};
