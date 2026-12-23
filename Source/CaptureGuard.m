#import "CaptureGuard.h"

// AVFoundation can raise an Objective-C exception synchronously when a
// settings combination is rejected. Keep the boundary outside Swift frames.
NSString *SubmitStill(AVCapturePhotoOutput *output, AVCapturePhotoSettings *settings,
                      id<AVCapturePhotoCaptureDelegate> delegate) {
    @try {
        [output capturePhotoWithSettings:settings delegate:delegate];
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}
