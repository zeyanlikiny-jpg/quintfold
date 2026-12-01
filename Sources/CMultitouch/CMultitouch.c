#include "CMultitouch.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t fingerId;
    int32_t handId;
    MTVector normalizedPosition;
    float total;
    float pressure;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absolutePosition;
    int32_t field14;
    int32_t field15;
    float density;
} MTTouch;

typedef void *MTDeviceRef;
typedef int32_t (*MTFrameCallbackFunc)(MTDeviceRef device, MTTouch *touches, int32_t numTouches, double timestamp, int32_t frame);

typedef CFArrayRef (*MTDeviceCreateListFn)(void);
typedef MTDeviceRef (*MTDeviceCreateDefaultFn)(void);
typedef void (*MTRegisterContactFrameCallbackFn)(MTDeviceRef, MTFrameCallbackFunc);
typedef void (*MTUnregisterContactFrameCallbackFn)(MTDeviceRef, MTFrameCallbackFunc);
typedef int32_t (*MTDeviceStartFn)(MTDeviceRef, int32_t);
typedef int32_t (*MTDeviceStopFn)(MTDeviceRef);
typedef int32_t (*MTDeviceGetFamilyIDFn)(MTDeviceRef, int32_t *);
typedef int32_t (*MTDeviceGetSensorSurfaceDimensionsFn)(MTDeviceRef, int32_t *, int32_t *);

static void *gHandle = NULL;
static MTDeviceCreateListFn fnCreateList = NULL;
static MTDeviceCreateDefaultFn fnCreateDefault = NULL;
static MTRegisterContactFrameCallbackFn fnRegister = NULL;
static MTUnregisterContactFrameCallbackFn fnUnregister = NULL;
static MTDeviceStartFn fnStart = NULL;
static MTDeviceStopFn fnStop = NULL;
static MTDeviceGetFamilyIDFn fnGetFamilyID = NULL;
static MTDeviceGetSensorSurfaceDimensionsFn fnGetDimensions = NULL;

#define MAX_MT_DEVICES 16
static MTDeviceRef gDevices[MAX_MT_DEVICES];
static int32_t gDeviceCount = 0;
static CFArrayRef gRetainedList = NULL;
static CMTFrameCallback gCallback = NULL;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;

static bool ensureLoaded(void) {
    if (gHandle != NULL) {
        return fnRegister != NULL && fnStart != NULL;
    }
    gHandle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
    if (!gHandle) {
        return false;
    }
    fnCreateList = (MTDeviceCreateListFn)dlsym(gHandle, "MTDeviceCreateList");
    fnCreateDefault = (MTDeviceCreateDefaultFn)dlsym(gHandle, "MTDeviceCreateDefault");
    fnRegister = (MTRegisterContactFrameCallbackFn)dlsym(gHandle, "MTRegisterContactFrameCallback");
    fnUnregister = (MTUnregisterContactFrameCallbackFn)dlsym(gHandle, "MTUnregisterContactFrameCallback");
    fnStart = (MTDeviceStartFn)dlsym(gHandle, "MTDeviceStart");
    fnStop = (MTDeviceStopFn)dlsym(gHandle, "MTDeviceStop");
    fnGetFamilyID = (MTDeviceGetFamilyIDFn)dlsym(gHandle, "MTDeviceGetFamilyID");
    fnGetDimensions = (MTDeviceGetSensorSurfaceDimensionsFn)dlsym(gHandle, "MTDeviceGetSensorSurfaceDimensions");
    return (fnRegister != NULL && fnStart != NULL && (fnCreateList != NULL || fnCreateDefault != NULL));
}

static int32_t internalFrameCallback(MTDeviceRef device, MTTouch *touches, int32_t numTouches, double timestamp, int32_t frame) {
    (void)frame;
    CMTFrameCallback cb = gCallback;
    if (!cb || numTouches < 0) {
        return 0;
    }

    int32_t devIdx = 0;
    for (int32_t i = 0; i < gDeviceCount; i++) {
        if (gDevices[i] == device) {
            devIdx = i;
            break;
        }
    }

    CMTTouchSample stackSamples[32];
    int32_t count = numTouches > 32 ? 32 : numTouches;
    int32_t outCount = 0;

    for (int32_t i = 0; i < count; i++) {
        MTTouch t = touches[i];
        // State 3 = MakeTouch, 4 = Touching
        if (t.state == 3 || t.state == 4) {
            stackSamples[outCount].identifier = t.identifier;
            stackSamples[outCount].state = t.state;
            stackSamples[outCount].x = t.normalizedPosition.position.x;
            stackSamples[outCount].y = t.normalizedPosition.position.y;
            stackSamples[outCount].size = t.total;
            outCount++;
        }
    }

    cb(devIdx, stackSamples, outCount, timestamp);
    return 0;
}

static void stopUnlocked(void) {
    for (int32_t i = 0; i < gDeviceCount; i++) {
        MTDeviceRef dev = gDevices[i];
        if (dev) {
            if (fnUnregister) {
                fnUnregister(dev, internalFrameCallback);
            }
            if (fnStop) {
                fnStop(dev);
            }
        }
        gDevices[i] = NULL;
    }
    gDeviceCount = 0;
    if (gRetainedList) {
        CFRelease(gRetainedList);
        gRetainedList = NULL;
    }
}

int32_t CMTStartListening(CMTFrameCallback callback) {
    pthread_mutex_lock(&gLock);
    stopUnlocked();
    gCallback = callback;

    if (!callback || !ensureLoaded()) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }

    if (fnCreateList) {
        CFArrayRef list = fnCreateList();
        if (list) {
            gRetainedList = list;
            CFIndex total = CFArrayGetCount(list);
            for (CFIndex i = 0; i < total && gDeviceCount < MAX_MT_DEVICES; i++) {
                MTDeviceRef dev = (MTDeviceRef)CFArrayGetValueAtIndex(list, i);
                if (!dev) continue;

                // Skip Magic Mouse (Family IDs 112 / 113)
                if (fnGetFamilyID) {
                    int32_t fam = 0;
                    if (fnGetFamilyID(dev, &fam) == 0 && (fam == 112 || fam == 113)) {
                        continue;
                    }
                }

                // Skip narrow Touch Bar strips (height < 2500); both built-in & external Magic Trackpad have height >= 8000
                if (fnGetDimensions) {
                    int32_t w = 0, h = 0;
                    if (fnGetDimensions(dev, &w, &h) == 0 && h > 0 && h < 2500) {
                        continue;
                    }
                }

                gDevices[gDeviceCount++] = dev;
                fnRegister(dev, internalFrameCallback);
                fnStart(dev, 0);
            }
        }
    }

    if (gDeviceCount == 0 && fnCreateDefault) {
        MTDeviceRef def = fnCreateDefault();
        if (def) {
            gDevices[gDeviceCount++] = def;
            fnRegister(def, internalFrameCallback);
            fnStart(def, 0);
        }
    }

    int32_t started = gDeviceCount;
    pthread_mutex_unlock(&gLock);
    return started;
}

void CMTStopListening(void) {
    pthread_mutex_lock(&gLock);
    gCallback = NULL;
    stopUnlocked();
    pthread_mutex_unlock(&gLock);
}
