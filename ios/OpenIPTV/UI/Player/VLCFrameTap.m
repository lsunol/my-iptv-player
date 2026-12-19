#import "VLCFrameTap.h"
#import <os/lock.h>

// The few libVLC 3 entry points used here (vlc/libvlc_media_player.h, which
// MobileVLCKit ships but keeps out of its module).
typedef struct libvlc_media_player_t libvlc_media_player_t;
typedef void *(*libvlc_video_lock_cb)(void *opaque, void **planes);
typedef void (*libvlc_video_unlock_cb)(void *opaque, void *picture, void *const *planes);
typedef void (*libvlc_video_display_cb)(void *opaque, void *picture);
typedef unsigned (*libvlc_video_format_cb)(void **opaque, char *chroma, unsigned *width, unsigned *height,
                                           unsigned *pitches, unsigned *lines);
typedef void (*libvlc_video_cleanup_cb)(void *opaque);
extern void libvlc_video_set_callbacks(libvlc_media_player_t *mp, libvlc_video_lock_cb lock,
                                       libvlc_video_unlock_cb unlock, libvlc_video_display_cb display,
                                       void *opaque);
extern void libvlc_video_set_format_callbacks(libvlc_media_player_t *mp, libvlc_video_format_cb setup,
                                              libvlc_video_cleanup_cb cleanup);

@implementation VLCFrameTap {
    void (^_handler)(CVPixelBufferRef);
    os_unfair_lock _lock;
    CVPixelBufferPoolRef _pool;
    /// Pictures handed to VLC, oldest first. One that is never displayed
    /// (a dropped frame) is released when a later one is.
    CFMutableArrayRef _pending;
}

- (instancetype)initWithHandler:(void (^)(CVPixelBufferRef))handler {
    if ((self = [super init])) {
        _handler = [handler copy];
        _lock = OS_UNFAIR_LOCK_INIT;
        _pending = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    }
    return self;
}

- (void)dealloc {
    if (_pool) CVPixelBufferPoolRelease(_pool);
    CFRelease(_pending);
}

// MARK: libVLC callbacks

static unsigned TapSetup(void **opaque, char *chroma, unsigned *width, unsigned *height,
                         unsigned *pitches, unsigned *lines) {
    VLCFrameTap *tap = (__bridge VLCFrameTap *)*opaque;
    return [tap setupWidth:*width height:*height chroma:chroma pitches:pitches lines:lines];
}

static void TapCleanup(void *opaque) {
    [(__bridge VLCFrameTap *)opaque cleanup];
}

static void *TapLock(void *opaque, void **planes) {
    return [(__bridge VLCFrameTap *)opaque lockPlanes:planes];
}

static void TapUnlock(void *opaque, void *picture, void *const *planes) {
    CVPixelBufferUnlockBaseAddress((CVPixelBufferRef)picture, 0);
}

static void TapDisplay(void *opaque, void *picture) {
    [(__bridge VLCFrameTap *)opaque display:(CVPixelBufferRef)picture];
}

- (BOOL)attachToPlayer:(id)player {
    // VLCMediaPlayer's own libVLC handle (VLCKit keeps it internal).
    SEL selector = NSSelectorFromString(@"libVLCMediaPlayer");
    if (![player respondsToSelector:selector]) return NO;
    void *(*handle)(id, SEL) = (void *(*)(id, SEL))[player methodForSelector:selector];
    libvlc_media_player_t *mp = handle(player, selector);
    if (mp == NULL) return NO;
    libvlc_video_set_callbacks(mp, TapLock, TapUnlock, TapDisplay, (__bridge void *)self);
    libvlc_video_set_format_callbacks(mp, TapSetup, TapCleanup);
    return YES;
}

/// Each new video: NV12 at the stream's size, with the plane layout of the
/// pixel buffers VLC will decode into.
- (unsigned)setupWidth:(unsigned)width height:(unsigned)height chroma:(char *)chroma
               pitches:(unsigned *)pitches lines:(unsigned *)lines {
    memcpy(chroma, "NV12", 4);
    NSDictionary *attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    CVPixelBufferPoolRef pool = NULL;
    if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) return 0;
    CVPixelBufferRef sample = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &sample) != kCVReturnSuccess) {
        CVPixelBufferPoolRelease(pool);
        return 0;
    }
    for (size_t plane = 0; plane < 2; plane++) {
        pitches[plane] = (unsigned)CVPixelBufferGetBytesPerRowOfPlane(sample, plane);
        lines[plane] = (unsigned)CVPixelBufferGetHeightOfPlane(sample, plane);
    }
    CVPixelBufferRelease(sample);
    os_unfair_lock_lock(&_lock);
    if (_pool) CVPixelBufferPoolRelease(_pool);
    _pool = pool;
    CFArrayRemoveAllValues(_pending);
    os_unfair_lock_unlock(&_lock);
    return 1;
}

- (void)cleanup {
    os_unfair_lock_lock(&_lock);
    if (_pool) CVPixelBufferPoolRelease(_pool);
    _pool = NULL;
    CFArrayRemoveAllValues(_pending);
    os_unfair_lock_unlock(&_lock);
}

- (void *)lockPlanes:(void **)planes {
    CVPixelBufferRef buffer = NULL;
    os_unfair_lock_lock(&_lock);
    if (_pool) CVPixelBufferPoolCreatePixelBuffer(NULL, _pool, &buffer);
    if (buffer) {
        CFArrayAppendValue(_pending, buffer);
        CVPixelBufferRelease(buffer); // the pending list owns it now
    }
    os_unfair_lock_unlock(&_lock);
    if (buffer == NULL) return NULL;
    CVPixelBufferLockBaseAddress(buffer, 0);
    planes[0] = CVPixelBufferGetBaseAddressOfPlane(buffer, 0);
    planes[1] = CVPixelBufferGetBaseAddressOfPlane(buffer, 1);
    return buffer;
}

- (void)display:(CVPixelBufferRef)picture {
    if (picture == NULL) return;
    CVPixelBufferRetain(picture);
    os_unfair_lock_lock(&_lock);
    // This picture and every older one (dropped, never displayed) leave the list.
    CFIndex index = CFArrayGetFirstIndexOfValue(_pending, CFRangeMake(0, CFArrayGetCount(_pending)), picture);
    if (index != kCFNotFound) CFArrayReplaceValues(_pending, CFRangeMake(0, index + 1), NULL, 0);
    os_unfair_lock_unlock(&_lock);
    _handler(picture);
    CVPixelBufferRelease(picture);
}

@end
