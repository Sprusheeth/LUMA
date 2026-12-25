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

NSString *ConfigureNativePhoto(AVCapturePhotoOutput *output, AVCaptureDevice *device, BOOL deferred, BOOL simple, CMVideoDimensions best) {
    @try {
        if (simple) return nil;
        output.maxPhotoQualityPrioritization = AVCapturePhotoQualityPrioritizationQuality;
        if (output.appleProRAWSupported && !output.appleProRAWEnabled) output.appleProRAWEnabled = YES;
        if (output.autoDeferredPhotoDeliverySupported && output.autoDeferredPhotoDeliveryEnabled != deferred)
            output.autoDeferredPhotoDeliveryEnabled = deferred;
        if (best.width > 0 && best.height > 0 &&
            (output.maxPhotoDimensions.width != best.width || output.maxPhotoDimensions.height != best.height))
            output.maxPhotoDimensions = best;
        return nil;
    } @catch (NSException *ex) { return ex.reason ?: ex.name; }
}

NSString *ConfigureMovieLens(AVCaptureDevice *device, AVCaptureDeviceFormat *format, BOOL hdr, int32_t fps) {
    @try {
        if (fps <= 0) return @"Invalid frame rate";
        device.activeFormat = format;
        device.activeColorSpace = hdr ? AVCaptureColorSpace_HLG_BT2020 : AVCaptureColorSpace_sRGB;
        if (@available(iOS 18.0,*)) {
            if (device.autoVideoFrameRateEnabled) device.autoVideoFrameRateEnabled = NO;
        }
        CMTime tick = CMTimeMake(1,fps);
        device.activeVideoMinFrameDuration = tick;
        device.activeVideoMaxFrameDuration = tick;
        return nil;
    } @catch (NSException *ex) { return ex.reason ?: ex.name; }
}

float ReadKelvin(AVCaptureDevice *device) {
    @try {
        AVCaptureWhiteBalanceGains g = device.deviceWhiteBalanceGains;
        float limit = device.maxWhiteBalanceGain;
        if (!(g.redGain >= 1 && g.redGain <= limit && g.blueGain >= 1 && g.blueGain <= limit &&
              g.greenGain >= 1 && g.greenGain <= limit)) return 0;
        return [device temperatureAndTintValuesForDeviceWhiteBalanceGains:g].temperature;
    } @catch (NSException *ex) { return 0; }
}

NSString *PrepareLens(AVCaptureDevice *device, BOOL closeUp, BOOL filming, CGPoint target) {
    @try {
        if (!filming && device.geometricDistortionCorrectionSupported && !device.geometricDistortionCorrectionEnabled)
            device.geometricDistortionCorrectionEnabled = YES;
        if ([device isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) {
            if (device.autoFocusRangeRestrictionSupported)
                device.autoFocusRangeRestriction = closeUp ? AVCaptureAutoFocusRangeRestrictionNear : AVCaptureAutoFocusRangeRestrictionNone;
            if (device.focusPointOfInterestSupported) device.focusPointOfInterest = target;
            device.focusMode = AVCaptureFocusModeContinuousAutoFocus;
        }
        if ([device isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) {
            device.exposureMode = AVCaptureExposureModeContinuousAutoExposure;
            if (device.minExposureTargetBias <= 0 && device.maxExposureTargetBias >= 0)
                [device setExposureTargetBias:0 completionHandler:nil];
        }
        if ([device isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance])
            device.whiteBalanceMode = AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance;
        device.videoZoomFactor = MAX(device.minAvailableVideoZoomFactor, MIN(1,device.maxAvailableVideoZoomFactor));
        return nil;
    } @catch (NSException *ex) { return ex.reason ?: ex.name; }
}
