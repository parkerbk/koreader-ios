//
// ios_open.m
//
// SDL turns a URL the app is asked to open into a path, which loses the
// permission to read a file in another app's folder. This takes the URL first
// (see IncomingFiles.swift).
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

extern void ko_ios_open_url(NSURL *url);

static void handle_url(id self, SEL _cmd, NSURL *url) {
    ko_ios_open_url(url);
}

__attribute__((constructor)) static void take_urls(void) {
    Class delegate = NSClassFromString(@"SDLUIKitSceneDelegate");
    Method method = class_getInstanceMethod(delegate, NSSelectorFromString(@"handleURL:"));
    if (method) {
        method_setImplementation(method, (IMP)handle_url);
    } else {
        NSLog(@"ios_open: SDL's scene delegate has changed, files from other apps won't open");
    }
}
