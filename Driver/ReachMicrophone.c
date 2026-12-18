// Reach Microphone: a virtual audio device for macOS (an Audio Server plug-in that Core Audio loads).
//
// It is a loopback. Reach plays the phone's microphone into the device's output, and the same sound comes out of
// its input, which call apps (FaceTime, Zoom, WhatsApp…) pick as their microphone. Both sides share one clock and
// one ring buffer: output writes land at their sample time, input reads them back a moment later and clears them,
// so the device is silent whenever Reach isn't playing into it.
//
// 48 kHz, 32-bit float, 2 channels. The output side can't become the Mac's default output, so it isn't offered as
// speakers in Sound settings.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

#define kPlugInObjectID   kAudioObjectPlugInObject   // 1
#define kDeviceObjectID   2
#define kInputStreamID    3
#define kOutputStreamID   4

#define kDeviceUID        "ReachMicrophone_UID"
#define kDeviceModelUID   "ReachMicrophone_ModelUID"
#define kDeviceName       "Reach Microphone"
#define kManufacturer     "Reach"
#define kSampleRate       48000.0
#define kChannels         2
#define kBytesPerFrame    (kChannels * sizeof(Float32))
#define kRingFrames       16384   // also the zero time stamp period
#define kLatencyFrames    0

static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gStateLock = PTHREAD_MUTEX_INITIALIZER;
static UInt32 gRefCount = 0;
static UInt32 gIORunning = 0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gTimeStampCount = 0;
static Float32 gRing[kRingFrames * kChannels];

// ---------------------------------------------------------------------------------------------------------------
// Basic COM plumbing

static HRESULT  ReachMic_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG    ReachMic_AddRef(void* inDriver);
static ULONG    ReachMic_Release(void* inDriver);
static OSStatus ReachMic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus ReachMic_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus ReachMic_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus ReachMic_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus ReachMic_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus ReachMic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static OSStatus ReachMic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static Boolean  ReachMic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress);
static OSStatus ReachMic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus ReachMic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize);
static OSStatus ReachMic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData);
static OSStatus ReachMic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus ReachMic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus ReachMic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus ReachMic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus ReachMic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace);
static OSStatus ReachMic_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus ReachMic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus ReachMic_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    ReachMic_QueryInterface, ReachMic_AddRef, ReachMic_Release,
    ReachMic_Initialize, ReachMic_CreateDevice, ReachMic_DestroyDevice,
    ReachMic_AddDeviceClient, ReachMic_RemoveDeviceClient,
    ReachMic_PerformDeviceConfigurationChange, ReachMic_AbortDeviceConfigurationChange,
    ReachMic_HasProperty, ReachMic_IsPropertySettable, ReachMic_GetPropertyDataSize, ReachMic_GetPropertyData, ReachMic_SetPropertyData,
    ReachMic_StartIO, ReachMic_StopIO, ReachMic_GetZeroTimeStamp,
    ReachMic_WillDoIOOperation, ReachMic_BeginIOOperation, ReachMic_DoIOOperation, ReachMic_EndIOOperation
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

/// The factory named in Info.plist's CFPlugInFactories.
void* ReachMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) return gDriverRef;
    return NULL;
}

static HRESULT ReachMic_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gStateLock); ++gRefCount; pthread_mutex_unlock(&gStateLock);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG ReachMic_AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock); ULONG n = ++gRefCount; pthread_mutex_unlock(&gStateLock);
    return n;
}

static ULONG ReachMic_Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock); ULONG n = gRefCount > 0 ? --gRefCount : 0; pthread_mutex_unlock(&gStateLock);
    return n;
}

static OSStatus ReachMic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    Float64 ticksPerSecond = 1e9 * (Float64)tb.denom / (Float64)tb.numer;
    gHostTicksPerFrame = ticksPerSecond / kSampleRate;
    return noErr;
}

static OSStatus ReachMic_CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef desc, const AudioServerPlugInClientInfo* c, AudioObjectID* out) {
    (void)d; (void)desc; (void)c; (void)out; return kAudioHardwareUnsupportedOperationError;
}
static OSStatus ReachMic_DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID id) { (void)d; (void)id; return kAudioHardwareUnsupportedOperationError; }
static OSStatus ReachMic_AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID id, const AudioServerPlugInClientInfo* c) { (void)d; (void)c; return id == kDeviceObjectID ? noErr : kAudioHardwareBadObjectError; }
static OSStatus ReachMic_RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID id, const AudioServerPlugInClientInfo* c) { (void)d; (void)c; return id == kDeviceObjectID ? noErr : kAudioHardwareBadObjectError; }
static OSStatus ReachMic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID id, UInt64 a, void* i) { (void)d; (void)id; (void)a; (void)i; return noErr; }
static OSStatus ReachMic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID id, UInt64 a, void* i) { (void)d; (void)id; (void)a; (void)i; return noErr; }

// ---------------------------------------------------------------------------------------------------------------
// Properties

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof f);
    f.mSampleRate = kSampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = kBytesPerFrame;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = kBytesPerFrame;
    f.mChannelsPerFrame = kChannels;
    f.mBitsPerChannel = 32;
    return f;
}

static Boolean IsStream(AudioObjectID id) { return id == kInputStreamID || id == kOutputStreamID; }

static Boolean ReachMic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a) {
    (void)pid;
    if (inDriver != gDriverRef || a == NULL) return false;
    switch (inObjectID) {
    case kPlugInObjectID:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyManufacturer: case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: case kAudioPlugInPropertyTranslateUIDToDevice:
        case kAudioPlugInPropertyResourceBundle:
            return true;
        }
        return false;
    case kDeviceObjectID:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyDeviceUID: case kAudioDevicePropertyModelUID: case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices: case kAudioDevicePropertyClockDomain: case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning: case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyStreams: case kAudioObjectPropertyControlList: case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyNominalSampleRate: case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden: case kAudioDevicePropertyPreferredChannelsForStereo:
        case kAudioDevicePropertyZeroTimeStampPeriod: case kAudioDevicePropertyClockIsStable:
            return true;
        }
        return false;
    case kInputStreamID: case kOutputStreamID:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects: case kAudioObjectPropertyName:
        case kAudioStreamPropertyIsActive: case kAudioStreamPropertyDirection: case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel: case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        }
        return false;
    }
    return false;
}

static OSStatus ReachMic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a, Boolean* outIsSettable) {
    if (inDriver != gDriverRef || outIsSettable == NULL) return kAudioHardwareBadObjectError;
    if (!ReachMic_HasProperty(inDriver, inObjectID, pid, a)) return kAudioHardwareUnknownPropertyError;
    // The format is fixed; accepting the (only) values lets apps "set" them without an error.
    *outIsSettable = (inObjectID == kDeviceObjectID && a->mSelector == kAudioDevicePropertyNominalSampleRate) ||
                     (IsStream(inObjectID) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat));
    return noErr;
}

static UInt32 StreamCount(AudioObjectPropertyScope scope) {
    return scope == kAudioObjectPropertyScopeGlobal ? 2 : (scope == kAudioObjectPropertyScopeInput || scope == kAudioObjectPropertyScopeOutput) ? 1 : 0;
}

static OSStatus ReachMic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a, UInt32 qs, const void* q, UInt32* outDataSize) {
    (void)qs; (void)q;
    if (inDriver != gDriverRef || outDataSize == NULL) return kAudioHardwareBadObjectError;
    if (!ReachMic_HasProperty(inDriver, inObjectID, pid, a)) return kAudioHardwareUnknownPropertyError;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: *outDataSize = sizeof(AudioClassID); return noErr;
    case kAudioObjectPropertyOwner: *outDataSize = sizeof(AudioObjectID); return noErr;
    case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioDevicePropertyDeviceUID:
    case kAudioDevicePropertyModelUID: case kAudioPlugInPropertyResourceBundle:
        *outDataSize = sizeof(CFStringRef); return noErr;
    case kAudioPlugInPropertyTranslateUIDToDevice: *outDataSize = sizeof(AudioObjectID); return noErr;
    case kAudioObjectPropertyControlList: *outDataSize = 0; return noErr;
    }
    if (inObjectID == kPlugInObjectID) {
        // OwnedObjects, DeviceList
        *outDataSize = sizeof(AudioObjectID); return noErr;
    }
    if (inObjectID == kDeviceObjectID) {
        switch (a->mSelector) {
        case kAudioObjectPropertyOwnedObjects: case kAudioDevicePropertyStreams:
            *outDataSize = StreamCount(a->mScope) * sizeof(AudioObjectID); return noErr;
        case kAudioDevicePropertyRelatedDevices: *outDataSize = sizeof(AudioObjectID); return noErr;
        case kAudioDevicePropertyNominalSampleRate: *outDataSize = sizeof(Float64); return noErr;
        case kAudioDevicePropertyAvailableNominalSampleRates: *outDataSize = sizeof(AudioValueRange); return noErr;
        case kAudioDevicePropertyPreferredChannelsForStereo: *outDataSize = 2 * sizeof(UInt32); return noErr;
        default: *outDataSize = sizeof(UInt32); return noErr;
        }
    }
    switch (a->mSelector) { // streams
    case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return noErr;
    case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat: *outDataSize = sizeof(AudioStreamBasicDescription); return noErr;
    case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats: *outDataSize = sizeof(AudioStreamRangedDescription); return noErr;
    default: *outDataSize = sizeof(UInt32); return noErr;
    }
}

#define NEED(type) do { if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError; *outDataSize = sizeof(type); } while (0)

static OSStatus ReachMic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a, UInt32 qs, const void* q, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    if (inDriver != gDriverRef || outDataSize == NULL || outData == NULL) return kAudioHardwareBadObjectError;
    if (!ReachMic_HasProperty(inDriver, inObjectID, pid, a)) return kAudioHardwareUnknownPropertyError;

    if (inObjectID == kPlugInObjectID) {
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return noErr;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioPlugInClassID; return noErr;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kAudioObjectUnknown; return noErr;
        case kAudioObjectPropertyManufacturer: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kManufacturer); return noErr;
        case kAudioPlugInPropertyResourceBundle: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(""); return noErr;
        case kAudioObjectPropertyOwnedObjects: case kAudioPlugInPropertyDeviceList:
            if (inDataSize < sizeof(AudioObjectID)) { *outDataSize = 0; return noErr; }
            *(AudioObjectID*)outData = kDeviceObjectID; *outDataSize = sizeof(AudioObjectID); return noErr;
        case kAudioPlugInPropertyTranslateUIDToDevice:
            NEED(AudioObjectID);
            *(AudioObjectID*)outData = (qs == sizeof(CFStringRef) && q != NULL && *(CFStringRef const*)q != NULL &&
                                        CFStringCompare(*(CFStringRef const*)q, CFSTR(kDeviceUID), 0) == kCFCompareEqualTo)
                                       ? kDeviceObjectID : kAudioObjectUnknown;
            return noErr;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (inObjectID == kDeviceObjectID) {
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return noErr;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioDeviceClassID; return noErr;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kPlugInObjectID; return noErr;
        case kAudioObjectPropertyName: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kDeviceName); return noErr;
        case kAudioObjectPropertyManufacturer: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kManufacturer); return noErr;
        case kAudioDevicePropertyDeviceUID: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kDeviceUID); return noErr;
        case kAudioDevicePropertyModelUID: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kDeviceModelUID); return noErr;
        case kAudioDevicePropertyTransportType: NEED(UInt32); *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; return noErr;
        case kAudioDevicePropertyRelatedDevices: NEED(AudioObjectID); *(AudioObjectID*)outData = kDeviceObjectID; return noErr;
        case kAudioDevicePropertyClockDomain: NEED(UInt32); *(UInt32*)outData = 0; return noErr;
        case kAudioDevicePropertyDeviceIsAlive: NEED(UInt32); *(UInt32*)outData = 1; return noErr;
        case kAudioDevicePropertyDeviceIsRunning:
            NEED(UInt32);
            pthread_mutex_lock(&gStateLock); *(UInt32*)outData = gIORunning > 0; pthread_mutex_unlock(&gStateLock);
            return noErr;
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            // A microphone, not speakers: offered as the Mac's input, never as its output.
            NEED(UInt32); *(UInt32*)outData = a->mScope == kAudioObjectPropertyScopeOutput ? 0 : 1; return noErr;
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: NEED(UInt32); *(UInt32*)outData = 0; return noErr;
        case kAudioDevicePropertyLatency: NEED(UInt32); *(UInt32*)outData = kLatencyFrames; return noErr;
        case kAudioDevicePropertySafetyOffset: NEED(UInt32); *(UInt32*)outData = 0; return noErr;
        case kAudioDevicePropertyIsHidden: NEED(UInt32); *(UInt32*)outData = 0; return noErr;
        case kAudioDevicePropertyClockIsStable: NEED(UInt32); *(UInt32*)outData = 1; return noErr;
        case kAudioDevicePropertyZeroTimeStampPeriod: NEED(UInt32); *(UInt32*)outData = kRingFrames; return noErr;
        case kAudioDevicePropertyNominalSampleRate: NEED(Float64); *(Float64*)outData = kSampleRate; return noErr;
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            if (inDataSize < sizeof(AudioValueRange)) { *outDataSize = 0; return noErr; }
            AudioValueRange r = { kSampleRate, kSampleRate };
            *(AudioValueRange*)outData = r; *outDataSize = sizeof r; return noErr;
        }
        case kAudioDevicePropertyPreferredChannelsForStereo:
            if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            ((UInt32*)outData)[0] = 1; ((UInt32*)outData)[1] = 2; *outDataSize = 2 * sizeof(UInt32); return noErr;
        case kAudioObjectPropertyControlList: *outDataSize = 0; return noErr;
        case kAudioObjectPropertyOwnedObjects: case kAudioDevicePropertyStreams: {
            AudioObjectID ids[2]; UInt32 n = 0;
            if (a->mScope == kAudioObjectPropertyScopeGlobal || a->mScope == kAudioObjectPropertyScopeInput) ids[n++] = kInputStreamID;
            if (a->mScope == kAudioObjectPropertyScopeGlobal || a->mScope == kAudioObjectPropertyScopeOutput) ids[n++] = kOutputStreamID;
            UInt32 fit = inDataSize / sizeof(AudioObjectID);
            if (n > fit) n = fit;
            memcpy(outData, ids, n * sizeof(AudioObjectID));
            *outDataSize = n * sizeof(AudioObjectID);
            return noErr;
        }
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsStream(inObjectID)) {
        Boolean input = inObjectID == kInputStreamID;
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return noErr;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioStreamClassID; return noErr;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kDeviceObjectID; return noErr;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return noErr;
        case kAudioObjectPropertyName: NEED(CFStringRef); *(CFStringRef*)outData = input ? CFSTR("Phone microphone") : CFSTR("From Reach"); return noErr;
        case kAudioStreamPropertyIsActive: NEED(UInt32); *(UInt32*)outData = 1; return noErr;
        case kAudioStreamPropertyDirection: NEED(UInt32); *(UInt32*)outData = input ? 1 : 0; return noErr;
        case kAudioStreamPropertyTerminalType: NEED(UInt32); *(UInt32*)outData = input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker; return noErr;
        case kAudioStreamPropertyStartingChannel: NEED(UInt32); *(UInt32*)outData = 1; return noErr;
        case kAudioStreamPropertyLatency: NEED(UInt32); *(UInt32*)outData = kLatencyFrames; return noErr;
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
            NEED(AudioStreamBasicDescription); *(AudioStreamBasicDescription*)outData = StreamFormat(); return noErr;
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats: {
            if (inDataSize < sizeof(AudioStreamRangedDescription)) { *outDataSize = 0; return noErr; }
            AudioStreamRangedDescription r;
            r.mFormat = StreamFormat();
            r.mSampleRateRange.mMinimum = kSampleRate; r.mSampleRateRange.mMaximum = kSampleRate;
            *(AudioStreamRangedDescription*)outData = r; *outDataSize = sizeof r; return noErr;
        }
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus ReachMic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t pid, const AudioObjectPropertyAddress* a, UInt32 qs, const void* q, UInt32 inDataSize, const void* inData) {
    (void)qs; (void)q;
    if (inDriver != gDriverRef || inData == NULL) return kAudioHardwareBadObjectError;
    if (!ReachMic_HasProperty(inDriver, inObjectID, pid, a)) return kAudioHardwareUnknownPropertyError;
    if (inObjectID == kDeviceObjectID && a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return *(const Float64*)inData == kSampleRate ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    if (IsStream(inObjectID) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription* f = inData;
        AudioStreamBasicDescription ours = StreamFormat();
        return (f->mSampleRate == ours.mSampleRate && f->mFormatID == ours.mFormatID && f->mChannelsPerFrame == ours.mChannelsPerFrame &&
                f->mBitsPerChannel == ours.mBitsPerChannel) ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    return kAudioHardwareUnsupportedOperationError;
}

// ---------------------------------------------------------------------------------------------------------------
// IO

static OSStatus ReachMic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kDeviceObjectID) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateLock);
    if (gIORunning == 0) {
        gTimeStampCount = 0;
        gAnchorHostTime = mach_absolute_time();
        memset(gRing, 0, sizeof gRing);
    }
    ++gIORunning;
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus ReachMic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kDeviceObjectID) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateLock);
    if (gIORunning > 0) --gIORunning;
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus ReachMic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kDeviceObjectID) return kAudioHardwareBadObjectError;
    // One "zero time stamp" per trip around the ring, paced by the host clock.
    pthread_mutex_lock(&gStateLock);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerRing = gHostTicksPerFrame * kRingFrames;
    UInt64 next = gAnchorHostTime + (UInt64)((Float64)(gTimeStampCount + 1) * ticksPerRing);
    if (next <= now) ++gTimeStampCount;
    *outSampleTime = (Float64)(gTimeStampCount * kRingFrames);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gTimeStampCount * ticksPerRing);
    *outSeed = 1;
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus ReachMic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kDeviceObjectID) return kAudioHardwareBadObjectError;
    Boolean will = inOperationID == kAudioServerPlugInIOOperationReadInput || inOperationID == kAudioServerPlugInIOOperationWriteMix;
    if (outWillDo) *outWillDo = will;
    if (outWillDoInPlace) *outWillDoInPlace = true;
    return noErr;
}

static OSStatus ReachMic_BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID id, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* i) {
    (void)c; (void)op; (void)n; (void)i;
    return (d == gDriverRef && id == kDeviceObjectID) ? noErr : kAudioHardwareBadObjectError;
}
static OSStatus ReachMic_EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID id, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* i) {
    (void)c; (void)op; (void)n; (void)i;
    return (d == gDriverRef && id == kDeviceObjectID) ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus ReachMic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 frames, const AudioServerPlugInIOCycleInfo* cycle, void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inClientID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || inDeviceObjectID != kDeviceObjectID) return kAudioHardwareBadObjectError;
    if (ioMainBuffer == NULL || cycle == NULL) return noErr;
    Float32* buf = ioMainBuffer;

    if (inOperationID == kAudioServerPlugInIOOperationWriteMix && inStreamObjectID == kOutputStreamID) {
        UInt64 start = (UInt64)cycle->mOutputTime.mSampleTime % kRingFrames;
        UInt32 first = frames < kRingFrames - start ? frames : (UInt32)(kRingFrames - start);
        memcpy(gRing + start * kChannels, buf, first * kBytesPerFrame);
        if (frames > first) memcpy(gRing, buf + first * kChannels, (frames - first) * kBytesPerFrame);
    } else if (inOperationID == kAudioServerPlugInIOOperationReadInput && inStreamObjectID == kInputStreamID) {
        UInt64 start = (UInt64)cycle->mInputTime.mSampleTime % kRingFrames;
        UInt32 first = frames < kRingFrames - start ? frames : (UInt32)(kRingFrames - start);
        memcpy(buf, gRing + start * kChannels, first * kBytesPerFrame);
        memset(gRing + start * kChannels, 0, first * kBytesPerFrame);
        if (frames > first) {
            memcpy(buf + first * kChannels, gRing, (frames - first) * kBytesPerFrame);
            memset(gRing, 0, (frames - first) * kBytesPerFrame);
        }
    }
    return noErr;
}
