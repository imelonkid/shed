#import <CoreGraphics/CoreGraphics.h>

// Older WindowServer capture still supports individual offscreen extras on
// versions where ScreenCaptureKit omits them from SCShareableContent.
CGImageRef _Nullable ShedCopyExtraImage(CGWindowID window) CF_RETURNS_RETAINED;
