#ifndef TNTAudioRouter_h
#define TNTAudioRouter_h

#include <CoreAudio/CoreAudio.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TNTAudioRouter *TNTAudioRouterRef;

OSStatus TNTAudioRouterStart(AudioDeviceID inputDevice, AudioDeviceID outputDevice, TNTAudioRouterRef *outRouter);
void TNTAudioRouterStop(TNTAudioRouterRef router);

#ifdef __cplusplus
}
#endif
#endif
