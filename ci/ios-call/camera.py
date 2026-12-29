"""シミュレーターにはカメラがないので、試験のときだけ、明るさの変わる絵を代わりに送る。

使っている部品（flutter_webrtc）を、その場で書き換える。配るアプリには関わらない。
Flutterは、部品をコピーしてからビルドすることがある。元とコピーの両方があるフォルダを渡す。
"""

import pathlib
import sys

before = """  } else {
    // According to step 6.2.3 of the getUserMedia() algorithm, if there is no
    // source, fail with a new OverconstrainedError.
    errorCallback(@"OverconstrainedError", /* errorMessage */ nil);
"""
after = """  } else {
    NSLog(@"simulator camera: started");
    RTCVideoSource* videoSource = [self.peerConnectionFactory videoSource];
    RTCVideoCapturer* capturer = [[RTCVideoCapturer alloc] initWithDelegate:videoSource];
    dispatch_source_t timer = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 15, NSEC_PER_MSEC);
    __block int count = 0;
    dispatch_source_set_event_handler(timer, ^{
      CVPixelBufferRef buffer = NULL;
      NSDictionary* attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
      if (CVPixelBufferCreate(NULL, 640, 360, kCVPixelFormatType_32BGRA,
                              (__bridge CFDictionaryRef)attributes, &buffer) != kCVReturnSuccess) return;
      CVPixelBufferLockBaseAddress(buffer, 0);
      memset(CVPixelBufferGetBaseAddress(buffer), (count++ * 4) % 256, CVPixelBufferGetDataSize(buffer));
      CVPixelBufferUnlockBaseAddress(buffer, 0);
      RTCCVPixelBuffer* pixels = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:buffer];
      int64_t now = (int64_t)([[NSProcessInfo processInfo] systemUptime] * NSEC_PER_SEC);
      RTCVideoFrame* frame = [[RTCVideoFrame alloc] initWithBuffer:pixels
                                                          rotation:RTCVideoRotation_0
                                                       timeStampNs:now];
      [videoSource capturer:capturer didCaptureVideoFrame:frame];
      CVPixelBufferRelease(buffer);
    });
    dispatch_resume(timer);
    NSString* trackUUID = [[NSUUID UUID] UUIDString];
    RTCVideoTrack* videoTrack = [self.peerConnectionFactory videoTrackWithSource:videoSource
                                                                         trackId:trackUUID];
    self.videoCapturerStopHandlers[trackUUID] = ^(CompletionHandler handler) {
      dispatch_source_cancel(timer);
      if (handler) handler();
    };
    videoTrack.settings = @{
      @"deviceId" : @"simulator", @"kind" : @"videoinput", @"width" : @640, @"height" : @360,
      @"frameRate" : @15, @"facingMode" : @"environment",
    };
    [mediaStream addVideoTrack:videoTrack];
    VideoProcessingAdapter* adapter = [[VideoProcessingAdapter alloc] initWithRTCVideoSource:videoSource];
    self.localTracks[trackUUID] = [[LocalVideoTrack alloc] initWithTrack:videoTrack videoProcessing:adapter];
    successCallback(mediaStream);
"""
# シミュレーターでは、カメラの処理が丸ごと飛ばされる。飛ばさずに、上の絵を送る処理へ進める
skipped = """                            mediaStream:mediaStream];
        return;
      }
#endif
    }
"""
called = """                            mediaStream:mediaStream];
        return;
      }
#else
      if (requestAccessForVideo) {
        [self getUserVideo:constraints
            successCallback:successCallback
              errorCallback:errorCallback
                mediaStream:mediaStream];
        return;
      }
#endif
    }
"""
name = "flutter_webrtc-*/ios/flutter_webrtc/Sources/flutter_webrtc/FlutterRTCMediaStream.m"
paths = [path for folder in sys.argv[1:] for path in pathlib.Path(folder).rglob(name)]
assert paths, "書き換える部品が見つかりません"
for path in paths:
    text = path.read_text()
    for old, new in ((before, after), (skipped, called)):
        assert text.count(old) == 1, "部品の中身が変わったので、書き換えられません"
        text = text.replace(old, new)
    path.write_text(text)
    print("書き換えました:", path)
