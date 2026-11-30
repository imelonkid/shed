#include "IconCapture.h"
#include <dlfcn.h>

CGImageRef ShedCopyExtraImage(CGWindowID window) {
    if (!CGPreflightScreenCaptureAccess()) return NULL;
    CGWindowImageOption options = kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution;
    typedef CGImageRef (*CopyImage)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
    CopyImage capture = (CopyImage)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    if (capture) {
        CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, window, options);
        if (image) return image;
    }
    typedef CGImageRef (*CopyArrayImage)(CGRect, CFArrayRef, CGWindowImageOption);
    CopyArrayImage captureArray = (CopyArrayImage)dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray");
    if (!captureArray) return NULL;
    const void *values[1] = { (const void *)(uintptr_t)window };
    CFArrayRef list = CFArrayCreate(kCFAllocatorDefault, values, 1, NULL);
    if (!list) return NULL;
    CGImageRef image = captureArray(CGRectNull, list, options);
    CFRelease(list);
    return image;
}
