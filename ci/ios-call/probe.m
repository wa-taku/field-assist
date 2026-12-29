// 試験のときだけアプリに差し込む部品（DYLD_INSERT_LIBRARIES）。配るアプリには関わらない。
//
// ・シミュレーターでは起こせない出来事（着信、イヤホンの付け外し）を、OSと同じ通知で起こす
// ・音声の設定と、受け取った通知を記録する
// ・音声装置が作り直される瞬間に、画面の効果音が古い装置を使い始めると固まるので、装置を作った後に少し待つ
// ・声の処理（エコー除去など）をする装置は、GitHubのMacで確かめていないので、しない装置に替える
#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <pthread.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static void note(NSString *text) {
  os_log(OS_LOG_DEFAULT, "probe: %{public}@", text);
  const char *path = getenv("PROBE_LOG");
  FILE *file = path ? fopen(path, "a") : NULL;
  if (!file) return;
  char stamp[16];
  time_t now = time(NULL);
  struct tm utc;
  strftime(stamp, sizeof stamp, "%H:%M:%S", gmtime_r(&now, &utc));
  fprintf(file, "%s %s\n", stamp, text.UTF8String);
  fclose(file);
}

// MARK: - 音声装置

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
  char thread[64] = "";
  pthread_getname_np(pthread_self(), thread, sizeof thread);
  AudioComponentDescription made = {0};
  AudioComponentGetDescription(component, &made);
  // AVAudioEngineは、通話の部品のスレッドで装置を作る。画面の効果音の装置とは、スレッドの名前で見分ける
  const int call = component == plain ||
                   (made.componentSubType == kAudioUnitSubType_RemoteIO && strstr(thread, "worker"));
  if (call && !waited++) {
    note([NSString stringWithFormat:@"音声装置を作った（%s）", thread]);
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

// MARK: - 音声の出力先

@interface FakePort : NSObject
@property(nonatomic, copy) NSString *UID, *portName, *portType;
@property(nonatomic, copy) NSArray *channels, *dataSources;
@property(nonatomic, strong) id selectedDataSource;
@end
@implementation FakePort
@end

@interface FakeRoute : NSObject
@property(nonatomic, copy) NSArray *inputs, *outputs;
@end
@implementation FakeRoute
@end

static FakeRoute *headset;  // nilなら、本当の出力先を答える

/// アプリ（画面のスレッド）が出力先を尋ねたときだけ、イヤホンがつながっていると答える。
static void replaceRoute(void) {
  Method method = class_getInstanceMethod(AVAudioSession.class, @selector(currentRoute));
  id (*original)(id, SEL) = (id(*)(id, SEL))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^id(id session) {
                             FakeRoute *fake = headset;
                             return fake && NSThread.isMainThread ? fake : original(session, @selector(currentRoute));
                           }));
}

static void plug(NSString *name, NSString *type) {
  FakeRoute *route = nil;
  if (name) {
    FakePort *port = [FakePort new];
    port.UID = @"00:11:22:33:44:55-tsco";
    port.portName = name;
    port.portType = type;
    route = [FakeRoute new];
    route.inputs = route.outputs = @[ port ];
  }
  headset = route;
  note(name ? [NSString stringWithFormat:@"出力先を %@（%@）と伝える", name, type] : @"出力先をスピーカーに戻す");
  [NSNotificationCenter.defaultCenter
      postNotificationName:AVAudioSessionRouteChangeNotification
                    object:AVAudioSession.sharedInstance
                  userInfo:@{
                    AVAudioSessionRouteChangeReasonKey :
                        @(name ? AVAudioSessionRouteChangeReasonNewDeviceAvailable
                               : AVAudioSessionRouteChangeReasonOldDeviceUnavailable)
                  }];
}

// MARK: - 着信

/// 電話がかかると、OSはアプリの音声を止めてから知らせる。終わると、再開してよいことだけを知らせる。
static void interrupt(BOOL begin) {
  AVAudioSession *session = AVAudioSession.sharedInstance;
  NSMutableDictionary *info = [NSMutableDictionary dictionary];
  if (begin) {
    NSError *error = nil;
    BOOL stopped = [session setActive:NO error:&error];
    note([NSString stringWithFormat:@"音声を止めた: %@", stopped ? @"成功" : error.localizedDescription]);
    info[AVAudioSessionInterruptionTypeKey] = @(AVAudioSessionInterruptionTypeBegan);
  } else {
    info[AVAudioSessionInterruptionTypeKey] = @(AVAudioSessionInterruptionTypeEnded);
    info[AVAudioSessionInterruptionOptionKey] = @(AVAudioSessionInterruptionOptionShouldResume);
  }
  [NSNotificationCenter.defaultCenter postNotificationName:AVAudioSessionInterruptionNotification
                                                    object:session
                                                  userInfo:info];
}

// MARK: - 記録

static void describe(NSString *when) {
  AVAudioSession *session = AVAudioSession.sharedInstance;
  NSMutableArray *outputs = [NSMutableArray array];
  for (AVAudioSessionPortDescription *port in session.currentRoute.outputs) {
    [outputs addObject:[NSString stringWithFormat:@"%@（%@）", port.portName, port.portType]];
  }
  note([NSString stringWithFormat:@"%@: 種類 %@ モード %@ 指定 0x%lx %.0fHz 出力先 %@", when, session.category,
                                  session.mode, (unsigned long)session.categoryOptions, session.sampleRate,
                                  [outputs componentsJoinedByString:@" "]]);
}

static void received(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object,
                     CFDictionaryRef info) {
  NSString *order = [(__bridge NSString *)name substringFromIndex:@"assist.".length];
  if ([order isEqual:@"call.begin"]) interrupt(YES);
  if ([order isEqual:@"call.end"]) interrupt(NO);
  if ([order isEqual:@"bluetooth"]) plug(@"Jabra Evolve2 65", @"BluetoothHFP");
  if ([order isEqual:@"earpods"]) plug(@"EarPods", @"USBAudio");
  if ([order isEqual:@"unplug"]) plug(nil, nil);
  if ([order isEqual:@"describe"]) describe(@"音声の設定");
}

__attribute__((constructor)) static void start(void) {
  replaceRoute();
  for (NSString *order in @[ @"call.begin", @"call.end", @"bluetooth", @"earpods", @"unplug", @"describe" ]) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, received,
                                    (__bridge CFStringRef)[@"assist." stringByAppendingString:order], NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
  }
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:AVAudioSessionInterruptionNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification *n) {
                    BOOL began = [n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] ==
                                 AVAudioSessionInterruptionTypeBegan;
                    note(began ? @"通知: 音声が中断された" : @"通知: 中断が終わった");
                  }];
  [center addObserverForName:AVAudioSessionRouteChangeNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification *n) {
                    note([NSString stringWithFormat:@"通知: 出力先が変わった（理由 %@）",
                                                    n.userInfo[AVAudioSessionRouteChangeReasonKey]]);
                  }];
  [center addObserverForName:AVAudioEngineConfigurationChangeNotification
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification *n) {
                    note(@"通知: 音声装置の構成が変わった");
                  }];
  note(getenv("ENGINE_AUDIO") ? @"始めた（音声は実機と同じ部品）" : @"始めた（音声はシミュレーター用の部品）");
}
