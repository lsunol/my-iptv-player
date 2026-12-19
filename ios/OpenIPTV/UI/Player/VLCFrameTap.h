#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// Receives VLC's decoded pictures as NV12 pixel buffers (libVLC's memory
/// video output) instead of letting VLC draw them with OpenGL ES.
///
/// iOS only offers Picture in Picture for video it shows itself; with this,
/// what VLC decodes (HEVC in MPEG-TS, which AVPlayer cannot show) goes to an
/// `AVSampleBufferDisplayLayer`, which can. VLC still decodes and keeps the
/// sound in sync: `handler` runs on VLC's video thread at each picture's
/// display time.
@interface VLCFrameTap : NSObject

- (instancetype)initWithHandler:(void (^)(CVPixelBufferRef pixelBuffer))handler NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Installs the callbacks on `player` (a `VLCMediaPlayer`), before it plays.
/// NO when its libVLC handle cannot be reached: VLC then draws as before.
- (BOOL)attachToPlayer:(id)player;

@end

NS_ASSUME_NONNULL_END
