"""シミュレーターで試せるように、使っている部品（flutter_webrtc）を、その場で書き換える。配るアプリには関わらない。

・カメラがないので、上下左右と前後が分かる絵を、本物と同じ向きの付け方で送る。使用の許可は、本物と同じ流れで求める
・環境変数 ENGINE_AUDIO があれば、音声の処理に、実機と同じ部品（AVAudioEngine）を使う

Flutterは、部品をコピーしてからビルドすることがある。元とコピーの両方があるフォルダを渡す。
"""

import pathlib
import sys

camera = [
    # シミュレーターでは、カメラの処理が丸ごと飛ばされる
    ("""#if !TARGET_IPHONE_SIMULATOR
      if (requestAccessForVideo) {
""", """#if 1
      if (requestAccessForVideo && getenv("CAMERA_WITHOUT_ASKING")) {
        [self getUserVideo:constraints
            successCallback:successCallback
              errorCallback:errorCallback
                mediaStream:mediaStream];
        return;
      }
      if (requestAccessForVideo) {
"""),
    ("  if (mediaType == AVMediaTypeVideo && [self captureDevices].count == 0) {\n", "  if (NO) {\n"),
    ("""  } else {
    // According to step 6.2.3 of the getUserMedia() algorithm, if there is no
    // source, fail with a new OverconstrainedError.
    errorCallback(@"OverconstrainedError", /* errorMessage */ nil);
""", """  } else {
    NSLog(@"simulator camera: started %@", facingMode);
    const BOOL front = self._usingFrontCamera;
    RTCVideoSource* videoSource = [self.peerConnectionFactory videoSource];
    VideoProcessingAdapter* adapter = [[VideoProcessingAdapter alloc] initWithRTCVideoSource:videoSource];
    RTCVideoCapturer* capturer = [[RTCVideoCapturer alloc] initWithDelegate:adapter];
    dispatch_source_t timer = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 15, NSEC_PER_MSEC);
    __block int count = 0;
    __block BOOL hidden = NO;
    __block UIInterfaceOrientation orientation = UIInterfaceOrientationPortrait;
    dispatch_source_set_event_handler(timer, ^{
      dispatch_async(dispatch_get_main_queue(), ^{
        hidden = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
          if ([scene isKindOfClass:[UIWindowScene class]]) {
            orientation = ((UIWindowScene*)scene).interfaceOrientation;
          }
        }
      });
      if (hidden) return;  // the real camera also stops in the background
      // The same rule as RTCCameraVideoCapturer.
      RTCVideoRotation rotation = RTCVideoRotation_90;
      if (orientation == UIInterfaceOrientationPortraitUpsideDown) rotation = RTCVideoRotation_270;
      if (orientation == UIInterfaceOrientationLandscapeLeft) {
        rotation = front ? RTCVideoRotation_0 : RTCVideoRotation_180;
      }
      if (orientation == UIInterfaceOrientationLandscapeRight) {
        rotation = front ? RTCVideoRotation_180 : RTCVideoRotation_0;
      }
      const int turn = (int)rotation, w = 640, h = 360;
      const int width = turn % 180 ? h : w, height = turn % 180 ? w : h;
      CVPixelBufferRef buffer = NULL;
      NSDictionary* attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
      if (CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA,
                              (__bridge CFDictionaryRef)attributes, &buffer) != kCVReturnSuccess) return;
      CVPixelBufferLockBaseAddress(buffer, 0);
      uint8_t* base = (uint8_t*)CVPixelBufferGetBaseAddress(buffer);
      const size_t stride = CVPixelBufferGetBytesPerRow(buffer);
      // Upright, the top is green and the left is red (back camera) or blue (front camera).
      const uint32_t side = front ? 0xFF0000FF : 0xFFFF0000;
      const uint32_t grey = 0xFF000000 | 0x010101 * (uint32_t)(count++ * 4 % 160 + 60);
      for (int y = 0; y < h; y++) {
        uint32_t* line = (uint32_t*)(base + y * stride);
        for (int x = 0; x < w; x++) {
          const int u = turn == 90 ? h - 1 - y : turn == 180 ? w - 1 - x : turn == 270 ? y : x;
          const int v = turn == 90 ? x : turn == 180 ? h - 1 - y : turn == 270 ? w - 1 - x : y;
          line[x] = v < height / 4 ? 0xFF00B000 : u < width / 4 ? side : grey;
        }
      }
      CVPixelBufferUnlockBaseAddress(buffer, 0);
      RTCCVPixelBuffer* pixels = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:buffer];
      int64_t now = (int64_t)([[NSProcessInfo processInfo] systemUptime] * NSEC_PER_SEC);
      RTCVideoFrame* frame = [[RTCVideoFrame alloc] initWithBuffer:pixels rotation:rotation timeStampNs:now];
      [adapter capturer:capturer didCaptureVideoFrame:frame];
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
      @"frameRate" : @15, @"facingMode" : front ? @"user" : @"environment",
    };
    [mediaStream addVideoTrack:videoTrack];
    self.localTracks[trackUUID] = [[LocalVideoTrack alloc] initWithTrack:videoTrack videoProcessing:adapter];
    successCallback(mediaStream);
"""),
]
audio = [
    ("        audioDeviceModuleType = RTCAudioDeviceModuleTypePlatformDefault;\n",
     '        if (!getenv("ENGINE_AUDIO")) audioDeviceModuleType = RTCAudioDeviceModuleTypePlatformDefault;\n'),
]

for name, changes in (("FlutterRTCMediaStream.m", camera), ("FlutterWebRTCPlugin.m", audio)):
    pattern = f"flutter_webrtc-*/ios/flutter_webrtc/Sources/flutter_webrtc/{name}"
    paths = [path for folder in sys.argv[1:] for path in pathlib.Path(folder).rglob(pattern)]
    assert paths, "書き換える部品が見つかりません"
    for path in paths:
        text = path.read_text()
        for old, new in changes:
            assert text.count(old) == 1, f"{name} の中身が変わったので、書き換えられません"
            text = text.replace(old, new)
        path.write_text(text)
        print("書き換えました:", path)
