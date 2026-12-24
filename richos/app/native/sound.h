#pragma once
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>

// Even constructing a playback unit on a duplex output can ask for the mic.
// Inspect the current output's streams without opening it. The default input
// can be a different device entirely.
static inline BOOL richUseSystemSound(void) {
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusNotDetermined)
        return NO;

    AudioObjectPropertyAddress output = {kAudioHardwarePropertyDefaultOutputDevice,
                                         kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &output, 0, NULL, &size, &device) != noErr ||
        device == kAudioObjectUnknown) return NO;

    AudioObjectPropertyAddress inputs = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput,
                                         kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyDataSize(device, &inputs, 0, NULL, &size) == noErr && size > 0;
}

// These are app sounds. Ignore the interface effects switch. The system
// service still follows alert volume, so reserve it for the case above.
static inline SystemSoundID richSystemSound(NSURL *url) {
    SystemSoundID sound;
    if (AudioServicesCreateSystemSoundID((__bridge CFURLRef)url, &sound) != noErr) return 0;
    UInt32 isUI = 0;
    if (AudioServicesSetProperty(kAudioServicesPropertyIsUISound, sizeof(sound), &sound,
                                 sizeof(isUI), &isUI) != noErr) {
        AudioServicesDisposeSystemSoundID(sound);
        return 0;
    }
    return sound;
}
