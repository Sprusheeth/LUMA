#import <AVFoundation/AVFoundation.h>
extern NSString * _Nullable SubmitStill(AVCapturePhotoOutput * _Nonnull output,
                                      AVCapturePhotoSettings * _Nonnull settings,
                                      id<AVCapturePhotoCaptureDelegate> _Nonnull delegate);

extern NSString * _Nullable ConfigureNativePhoto(AVCapturePhotoOutput * _Nonnull output,
    AVCaptureDevice * _Nonnull device, BOOL deferred, BOOL simple, CMVideoDimensions best);
extern NSString * _Nullable ConfigureMovieLens(AVCaptureDevice * _Nonnull device,
    AVCaptureDeviceFormat * _Nonnull format, BOOL hdr, int32_t fps);
extern float ReadKelvin(AVCaptureDevice * _Nonnull device);
extern NSString * _Nullable PrepareLens(AVCaptureDevice * _Nonnull device, BOOL closeUp, BOOL filming, CGPoint target);
