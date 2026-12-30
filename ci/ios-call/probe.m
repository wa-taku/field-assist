// 試験のときだけアプリに差し込む部品（DYLD_INSERT_LIBRARIES）。配るアプリには関わらない。
//
// ・シミュレーターでは起こせない出来事（着信、イヤホンの付け外し）を、OSと同じ通知で起こす
// ・音声の設定、受け取った通知、届いた映像の速さを記録する
// ・音声装置が作り直される瞬間に、画面の効果音が古い装置を使い始めると固まるので、装置を作った後に少し待つ
// ・声の処理（エコー除去など）をする装置は、GitHubのMacで確かめていないので、しない装置に替える
#import <AVFAudio/AVFAudio.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <pthread.h>
#include <stdatomic.h>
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
static _Atomic int slow;  // 次に音声装置を作るときに、かかる秒数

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
  if (call) {
    int seconds = atomic_exchange(&slow, 0);
    if (seconds) note([NSString stringWithFormat:@"音声装置の用意に%d秒かける", seconds]);
    if (!waited++) {
      note([NSString stringWithFormat:@"音声装置を作った（%s）", thread]);
      seconds = MAX(seconds, 4);
    }
    sleep(seconds);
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
  NSMutableArray *inputs = [NSMutableArray array], *outputs = [NSMutableArray array];
  for (AVAudioSessionPortDescription *port in session.currentRoute.inputs) {
    [inputs addObject:[NSString stringWithFormat:@"%@（%@）", port.portName, port.portType]];
  }
  for (AVAudioSessionPortDescription *port in session.currentRoute.outputs) {
    [outputs addObject:[NSString stringWithFormat:@"%@（%@）", port.portName, port.portType]];
  }
  note([NSString stringWithFormat:@"%@: 種類 %@ モード %@ 指定 0x%lx %.0fHz 入力 %@ 出力先 %@", when, session.category,
                                  session.mode, (unsigned long)session.categoryOptions, session.sampleRate,
                                  [inputs componentsJoinedByString:@" "], [outputs componentsJoinedByString:@" "]]);
}

/// 答えの読み上げ（AVPlayer）が、本当に進んでいるか。この部品の音は、GitHubのMacではスピーカーの記録に残らない。
static void watchPlayer(void) {
  Method method = class_getInstanceMethod(AVPlayer.class, @selector(play));
  void (*play)(id, SEL) = (void (*)(id, SEL))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(AVPlayer *player) {
                             play(player, @selector(play));
                             describe(@"再生を頼んだ");
                             dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
                               note([NSString stringWithFormat:@"再生: %.2f秒目 状態 %ld 待つ理由 %@ 音量 %.1f 消音 %d 準備 %ld 誤り %@", CMTimeGetSeconds(player.currentTime),
                                                               (long)player.timeControlStatus, player.reasonForWaitingToPlay, player.volume, player.muted,
                                                               (long)player.currentItem.status, player.currentItem.error]);
                             });
                           }));
}

static void received(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object,
                     CFDictionaryRef info) {
  NSString *order = [(__bridge NSString *)name substringFromIndex:@"assist.".length];
  if ([order isEqual:@"call.begin"]) interrupt(YES);
  if ([order isEqual:@"call.end"]) interrupt(NO);
  // 端末が混んで、音声装置が戻るのが遅れた場合
  if ([order isEqual:@"call.end.slow"]) {
    slow = 15;
    interrupt(NO);
  }
  if ([order isEqual:@"bluetooth"]) plug(@"Jabra Evolve2 65", @"BluetoothHFP");
  if ([order isEqual:@"earpods"]) plug(@"EarPods", @"USBAudio");
  if ([order isEqual:@"unplug"]) plug(nil, nil);
  if ([order isEqual:@"describe"]) describe(@"音声の設定");
}

// MARK: - 映像

static _Atomic int shown;  // 前に記録してから、画面に届いた映像の枚数

/// 相手の映像が画面に届く速さと、「AIに聞く」の取り込みにかかった時間を記録する。
static void watchVideo(void) {
  SEL render = @selector(renderFrame:);
  Method screen = class_getInstanceMethod(NSClassFromString(@"FlutterRTCVideoRenderer"), render);
  Method still = class_getInstanceMethod(NSClassFromString(@"FlutterRTCFrameCapturer"), render);
  if (!screen || !still) return note(@"映像の部品が見つからない");
  void (*show)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(screen);
  method_setImplementation(screen, imp_implementationWithBlock(^(id renderer, id frame) {
                             shown++;
                             show(renderer, render, frame);
                           }));
  void (*take)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(still);
  static char taken;
  method_setImplementation(still, imp_implementationWithBlock(^(id capturer, id frame) {
                             BOOL first = !objc_getAssociatedObject(capturer, &taken);
                             objc_setAssociatedObject(capturer, &taken, @YES, OBJC_ASSOCIATION_RETAIN);
                             NSDate *from = NSDate.date;
                             if (first) note(@"取り込む1枚が届いた");
                             take(capturer, render, frame);
                             if (first) note([NSString stringWithFormat:@"1枚を書き出した（%.1f秒）", -from.timeIntervalSinceNow]);
                           }));
  static dispatch_source_t timer;
  timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, 0);
  __block BOOL flowing = NO;
  dispatch_source_set_event_handler(timer, ^{
    const int count = atomic_exchange(&shown, 0);
    if (count || flowing) note([NSString stringWithFormat:@"届いた映像 %.1f枚/秒", count / 2.0]);
    flowing = count > 0;
  });
  dispatch_resume(timer);
}

// MARK: - 画面に触れた指

/// 試験が押した場所が、アプリに届いているか。
static void watchTouches(void) {
  Class application = NSClassFromString(@"UIApplication");
  SEL send = NSSelectorFromString(@"sendEvent:");
  Method method = class_getInstanceMethod(application, send);
  if (!method) return note(@"画面の部品が見つからない");
  void (*original)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(id app, id event) {
                             for (id touch in [[event valueForKey:@"allTouches"] allObjects]) {
                               const long phase = [[touch valueForKey:@"phase"] longValue];
                               if (phase != 0 && phase != 3 && phase != 4) continue;  // 触れた、離した、取り消された
                               SEL place = NSSelectorFromString(@"locationInView:");
                               CGPoint at = ((CGPoint (*)(id, SEL, id))[touch methodForSelector:place])(touch, place, nil);
                               note([NSString stringWithFormat:@"指が%@ (%.0f, %.0f)", phase == 0 ? @"触れた" : phase == 3 ? @"離れた" : @"取り消された", at.x, at.y]);
                               // 取り消したのが、アプリの中か、外（OSや試験の道具）かを見分ける
                               if (phase == 4) note([[NSThread.callStackSymbols componentsJoinedByString:@" / "]
                                   stringByReplacingOccurrencesOfString:@"   " withString:@""]);
                             }
                             original(app, send, event);
                           }));
}

/// 声と映像の入り切りを記録する。アプリは、訳を再生している間、マイクの音を無音にする。
static void watchSwitches(void) {
  SEL turn = NSSelectorFromString(@"setIsEnabled:");
  Method method = class_getInstanceMethod(NSClassFromString(@"RTCMediaStreamTrack"), turn);
  if (!method) return note(@"入り切りの部品が見つからない");
  void (*set)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(id track, BOOL on) {
                             BOOL before = [[track valueForKey:@"isEnabled"] boolValue];
                             set(track, turn, on);
                             if (before == on) return;
                             NSString *name = [track valueForKey:@"trackId"];
                             note([NSString stringWithFormat:@"%@ %@ を%@", [track valueForKey:@"kind"],
                                                             [name substringToIndex:MIN(8, name.length)], on ? @"入れた" : @"切った"]);
                           }));
}

/// 音声装置が動き始めたときと、止まったときに、再生とマイクのどちらを使うかを記録する。
static void watchEngine(void) {
  Class observer = NSClassFromString(@"livekit_client.LKAudioEngineObserver");
  if (!observer) return note(@"音声装置を見る部品が見つからない");
  NSDictionary *steps = @{
    @"audioDeviceModule:willStartEngine:isPlayoutEnabled:isRecordingEnabled:" : @"動き始める",
    @"audioDeviceModule:didStopEngine:isPlayoutEnabled:isRecordingEnabled:" : @"止まった",
    @"audioDeviceModule:didDisableEngine:isPlayoutEnabled:isRecordingEnabled:" : @"使い終えた",
  };
  for (NSString *name in steps) {
    SEL step = NSSelectorFromString(name);
    Method method = class_getInstanceMethod(observer, step);
    if (!method) {
      note([@"見つからない: " stringByAppendingString:name]);
      continue;
    }
    NSString *what = steps[name];
    NSInteger (*call)(id, SEL, id, id, BOOL, BOOL) = (NSInteger(*)(id, SEL, id, id, BOOL, BOOL))method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSInteger(id me, id module, id engine, BOOL plays, BOOL records) {
                               note([NSString stringWithFormat:@"音声装置 %04lx が%@（再生 %@、マイク %@）",
                                                               (unsigned long)engine >> 4 & 0xffff, what,
                                                               plays ? @"あり" : @"なし", records ? @"あり" : @"なし"]);
                               return call(me, step, module, engine, plays, records);
                             }));
  }
}

/// 画面の処理が8秒返事をしなければ記録する。host.py がこの言葉を見て、何を待っているかを調べる。
/// 裏で止められている間は、この見張りも止まるので、固まったとは数えない。
static void watchMain(void) {
  static dispatch_source_t timer;
  static _Atomic int unanswered;
  timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, 0);
  dispatch_source_set_event_handler(timer, ^{
    const int missed = atomic_fetch_add(&unanswered, 1);
    if (missed == 4) note(@"画面の処理が、返事をしない");
    if (missed) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      const int waited = atomic_exchange(&unanswered, 0);
      if (waited > 4) note([NSString stringWithFormat:@"画面の処理が、約%d秒ぶりに返事をした", waited * 2]);
    });
  });
  dispatch_resume(timer);
}

/// 通信の部品が数えている、声と映像の届き方と送り方を記録する。
static void watchNetwork(void) {
  static NSHashTable *connections;
  connections = [NSHashTable weakObjectsHashTable];
  SEL answer = NSSelectorFromString(@"setRemoteDescription:completionHandler:");
  Method method = class_getInstanceMethod(NSClassFromString(@"RTCPeerConnection"), answer);
  if (!method) return note(@"通信の部品が見つからない");
  void (*set)(id, SEL, id, id) = (void (*)(id, SEL, id, id))method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(id connection, id description, id done) {
                             @synchronized(connections) { [connections addObject:connection]; }
                             set(connection, answer, description, done);
                           }));
  static dispatch_source_t timer;
  timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, 0);
  static int ticks;
  dispatch_source_set_event_handler(timer, ^{
    const BOOL video = ticks++ % 2 == 0;  // 映像は4秒ごとに記録する
    NSArray *all;
    @synchronized(connections) { all = connections.allObjects; }
    for (id connection in all) {
      void (^done)(id) = ^(id report) {
        for (id one in [[report valueForKey:@"statistics"] allValues]) {
          NSDictionary *v = [one valueForKey:@"values"];
          NSString *type = [one valueForKey:@"type"];
          if ([type isEqual:@"media-source"] && [v[@"kind"] isEqual:@"audio"]) {
            note([NSString stringWithFormat:@"マイクの音: 合計 %.1f秒 大きさの合計 %.4f いま %.3f", [v[@"totalSamplesDuration"] doubleValue],
                                            [v[@"totalAudioEnergy"] doubleValue], [v[@"audioLevel"] doubleValue]]);
          }
          if ([type isEqual:@"outbound-rtp"] && [v[@"kind"] isEqual:@"audio"]) {
            note([NSString stringWithFormat:@"声の送信: %@個 %@バイト", v[@"packetsSent"], v[@"bytesSent"]]);
          }
          if (!video || ![v[@"kind"] isEqual:@"video"]) continue;
          if ([type isEqual:@"inbound-rtp"]) {
            note([NSString stringWithFormat:@"映像の受信: %@x%@ 届いた %@枚 戻した %@枚（鍵 %@） 捨てた %@枚 | %@個 失った %@個 誤り訂正 %@個 | 再送の依頼 %@ 鍵の依頼 %@ 戻す時間 %.1f秒 待ち %.1f秒",
                                            v[@"frameWidth"], v[@"frameHeight"], v[@"framesReceived"], v[@"framesDecoded"], v[@"keyFramesDecoded"],
                                            v[@"framesDropped"], v[@"packetsReceived"], v[@"packetsLost"], v[@"fecPacketsReceived"], v[@"nackCount"],
                                            v[@"pliCount"], [v[@"totalDecodeTime"] doubleValue], [v[@"jitterBufferDelay"] doubleValue]]);
          }
          if ([type isEqual:@"outbound-rtp"]) {
            note([NSString stringWithFormat:@"映像の送信 %@: %@x%@ %@枚（鍵 %@） %@個 使用 %@ 抑えた理由 %@ 鍵の依頼 %@", v[@"rid"] ?: @"", v[@"frameWidth"],
                                            v[@"frameHeight"], v[@"framesEncoded"], v[@"keyFramesEncoded"], v[@"packetsSent"], v[@"active"],
                                            v[@"qualityLimitationReason"], v[@"pliCount"]]);
          }
        }
      };
      SEL ask = NSSelectorFromString(@"statisticsWithCompletionHandler:");
      ((void (*)(id, SEL, id))[connection methodForSelector:ask])(connection, ask, done);
    }
  });
  dispatch_resume(timer);
}

__attribute__((constructor)) static void start(void) {
  replaceRoute();
  dispatch_async(dispatch_get_main_queue(), ^{
    watchVideo();
    watchNetwork();
    watchMain();
    watchSwitches();
    watchEngine();
    watchTouches();
    watchPlayer();
  });
  for (NSString *order in @[ @"call.begin", @"call.end", @"call.end.slow", @"bluetooth", @"earpods", @"unplug", @"describe" ]) {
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
