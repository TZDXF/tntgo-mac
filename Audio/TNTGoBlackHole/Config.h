#ifndef TNTGo_BlackHole_Config_h
#define TNTGo_BlackHole_Config_h
#define BlackHole_Create TNTGo_Create
#define kDriver_Name "TNTGo"
#define kPlugIn_BundleID "dev.tntgo.mac.blackhole"
#define kPlugIn_Icon ""
#define kHas_Driver_Name_Format false
#define kDevice_Name "TNT Go"
#define kDevice2_Name "TNT Go Mirror"
#define kDevice_IsHidden false
#define kDevice2_IsHidden true
#define kDevice_HasInput false
#define kDevice_HasOutput true
#define kDevice2_HasInput false
#define kNumber_Of_Channels 2
#define kEnableVolumeControl true
#define kCanBeDefaultDevice true
#define kCanBeDefaultSystemDevice true
/* Pin the device to 48 kHz. BlackHole.c defaults to a 13-entry rate list and
 * lets clients switch, but the shared ring (TNTGO_RING_SAMPLE_RATE) and the
 * app's output unit to the physical speaker are both fixed at 48 kHz — a
 * client choosing 44.1 kHz would shift pitch/speed by ~8.8%. */
#define kSampleRates 48000.0
#endif
