#include "CWindowBridge.h"
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <string.h>

// All private symbols are resolved lazily with dlsym so a future macOS that drops one of them
// degrades gracefully (falls back to on-screen-only behaviour) instead of failing to launch.

typedef int32_t CWBConnectionID;
typedef CWBConnectionID (*CWBMainConnectionFn)(void);
typedef CFArrayRef (*CWBCopySpacesForWindowsFn)(CWBConnectionID cid, int mask, CFArrayRef windowIDs);
typedef CFArrayRef (*CWBCopyManagedDisplaySpacesFn)(CWBConnectionID cid);
typedef AXError (*CWBAXGetWindowFn)(AXUIElementRef element, uint32_t *windowID);
typedef AXUIElementRef (*CWBAXCreateWithRemoteTokenFn)(CFDataRef token);
typedef CGError (*CWBSetFrontProcessFn)(ProcessSerialNumber *psn, uint32_t windowID, uint32_t mode);
typedef CGError (*CWBPostEventRecordFn)(ProcessSerialNumber *psn, uint8_t *bytes);
typedef CFUUIDRef (*CWBDisplayUUIDFn)(uint32_t displayID);
typedef OSStatus (*CWBGetProcessForPIDFn)(pid_t pid, ProcessSerialNumber *psn);
typedef OSStatus (*CWBCoreDockSetPreferencesFn)(CFDictionaryRef preferences);

static pthread_once_t gResolveOnce = PTHREAD_ONCE_INIT;
static CWBMainConnectionFn gMainConnection;
static CWBCopySpacesForWindowsFn gCopySpacesForWindows;
static CWBCopyManagedDisplaySpacesFn gCopyManagedDisplaySpaces;
static AXUIElementRef (*gAXCreateWithRemoteToken)(CFDataRef token);
static CWBAXGetWindowFn gAXGetWindow;
static CWBSetFrontProcessFn gSetFrontProcess;
static CWBPostEventRecordFn gPostEventRecord;
static CWBDisplayUUIDFn gDisplayUUID;
static CWBGetProcessForPIDFn gGetProcessForPID;
static CWBCoreDockSetPreferencesFn gCoreDockSetPreferences;

static void *CWBLookup(void *handle, const char *name) {
    void *sym = handle ? dlsym(handle, name) : NULL;
    if (!sym) {
        sym = dlsym(RTLD_DEFAULT, name);
    }
    return sym;
}

static void CWBResolve(void) {
    void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
    void *coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL);
    void *hiServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY | RTLD_LOCAL);
    void *colorSync = dlopen("/System/Library/Frameworks/ColorSync.framework/ColorSync", RTLD_LAZY | RTLD_LOCAL);

    gMainConnection = (CWBMainConnectionFn)CWBLookup(skyLight, "SLSMainConnectionID");
    if (!gMainConnection) gMainConnection = (CWBMainConnectionFn)CWBLookup(coreGraphics, "CGSMainConnectionID");

    gCopySpacesForWindows = (CWBCopySpacesForWindowsFn)CWBLookup(skyLight, "SLSCopySpacesForWindows");
    if (!gCopySpacesForWindows) gCopySpacesForWindows = (CWBCopySpacesForWindowsFn)CWBLookup(coreGraphics, "CGSCopySpacesForWindows");

    gCopyManagedDisplaySpaces = (CWBCopyManagedDisplaySpacesFn)CWBLookup(skyLight, "SLSCopyManagedDisplaySpaces");
    if (!gCopyManagedDisplaySpaces) gCopyManagedDisplaySpaces = (CWBCopyManagedDisplaySpacesFn)CWBLookup(coreGraphics, "CGSCopyManagedDisplaySpaces");

    gAXGetWindow = (CWBAXGetWindowFn)CWBLookup(hiServices, "_AXUIElementGetWindow");
    gAXCreateWithRemoteToken = (CWBAXCreateWithRemoteTokenFn)CWBLookup(hiServices, "_AXUIElementCreateWithRemoteToken");
    gGetProcessForPID = (CWBGetProcessForPIDFn)CWBLookup(hiServices, "GetProcessForPID");
    gCoreDockSetPreferences = (CWBCoreDockSetPreferencesFn)CWBLookup(hiServices, "CoreDockSetPreferences");

    gSetFrontProcess = (CWBSetFrontProcessFn)CWBLookup(skyLight, "_SLPSSetFrontProcessWithOptions");
    gPostEventRecord = (CWBPostEventRecordFn)CWBLookup(skyLight, "SLPSPostEventRecordTo");

    gDisplayUUID = (CWBDisplayUUIDFn)CWBLookup(colorSync, "CGDisplayCreateUUIDFromDisplayID");
}

static inline void CWBEnsureResolved(void) {
    pthread_once(&gResolveOnce, CWBResolve);
}

bool CWBIsSpaceAPIAvailable(void) {
    CWBEnsureResolved();
    return gMainConnection != NULL && gCopySpacesForWindows != NULL && gCopyManagedDisplaySpaces != NULL;
}

CFArrayRef CWBCopySpacesForWindow(uint32_t windowID) {
    CWBEnsureResolved();
    if (!gMainConnection || !gCopySpacesForWindows || windowID == 0) return NULL;

    int64_t value = (int64_t)windowID;
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &value);
    if (!number) return NULL;
    const void *values[1] = { number };
    CFArrayRef windowIDs = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
    CFRelease(number);
    if (!windowIDs) return NULL;

    // 0x7 = all Space kinds (current, other, user + fullscreen)
    CFArrayRef spaces = gCopySpacesForWindows(gMainConnection(), 0x7, windowIDs);
    CFRelease(windowIDs);
    return spaces;
}

CFArrayRef CWBCopyManagedDisplaySpaces(void) {
    CWBEnsureResolved();
    if (!gMainConnection || !gCopyManagedDisplaySpaces) return NULL;
    return gCopyManagedDisplaySpaces(gMainConnection());
}

CFStringRef CWBCopyDisplayUUIDString(uint32_t displayID) {
    CWBEnsureResolved();
    if (!gDisplayUUID) return NULL;
    CFUUIDRef uuid = gDisplayUUID(displayID);
    if (!uuid) return NULL;
    CFStringRef string = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFRelease(uuid);
    return string;
}

uint32_t CWBWindowIDForElement(AXUIElementRef element) {
    CWBEnsureResolved();
    if (!gAXGetWindow || !element) return 0;
    uint32_t windowID = 0;
    if (gAXGetWindow(element, &windowID) != kAXErrorSuccess) return 0;
    return windowID;
}

AXUIElementRef CWBCreateRemoteElement(pid_t pid, uint64_t elementID) {
    CWBEnsureResolved();
    if (!gAXCreateWithRemoteToken) return NULL;

    // Remote token layout: pid (int32) | 0 (int32) | 'coco' magic (int32) | element id (uint64)
    uint8_t token[20];
    int32_t pid32 = (int32_t)pid;
    int32_t zero = 0;
    int32_t magic = 0x636f636f;
    memcpy(token, &pid32, 4);
    memcpy(token + 4, &zero, 4);
    memcpy(token + 8, &magic, 4);
    memcpy(token + 12, &elementID, 8);

    CFDataRef data = CFDataCreate(kCFAllocatorDefault, token, sizeof(token));
    if (!data) return NULL;
    AXUIElementRef element = gAXCreateWithRemoteToken(data);
    CFRelease(data);
    return element;
}

bool CWBFocusWindow(pid_t pid, uint32_t windowID) {
    CWBEnsureResolved();
    if (!gSetFrontProcess || !gGetProcessForPID || windowID == 0) return false;

    ProcessSerialNumber psn = { 0, 0 };
    if (gGetProcessForPID(pid, &psn) != noErr) return false;

    // 0x200 = kCPSUserGenerated: behaves like a user click, so the window server switches
    // to the display / Space that owns the window.
    if (gSetFrontProcess(&psn, windowID, 0x200) != kCGErrorSuccess) return false;

    // Make that exact window key (otherwise the app's previously key window keeps focus).
    if (gPostEventRecord) {
        uint8_t bytes[0xf8];
        memset(bytes, 0, sizeof(bytes));
        bytes[0x04] = 0xf8;
        bytes[0x3a] = 0x10;
        memcpy(&bytes[0x3c], &windowID, sizeof(windowID));
        memset(&bytes[0x20], 0xff, 0x10);
        bytes[0x08] = 0x01;
        gPostEventRecord(&psn, bytes);
        bytes[0x08] = 0x02;
        gPostEventRecord(&psn, bytes);
    }
    return true;
}

bool CWBSetCoreDockPreferences(CFDictionaryRef preferences) {
    CWBEnsureResolved();
    if (!gCoreDockSetPreferences || !preferences) return false;
    return gCoreDockSetPreferences(preferences) == noErr;
}

void CWBEnableTrackpadMultiFingerPinch(void) {
    dlopen("/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/PreferencePanesSupport", RTLD_LAZY | RTLD_LOCAL);
    Class cls = objc_getClass("MTTGestureBackEnd");
    if (!cls) return;
    Class meta = object_getClass((id)cls);
    SEL sharedSel = sel_registerName("sharedInstance");
    if (!meta || !class_respondsToSelector(meta, sharedSel)) return;
    id backend = ((id (*)(id, SEL))objc_msgSend)((id)cls, sharedSel);
    if (!backend) return;

    SEL coalesceSel = sel_registerName("setAllowToCoalesce:");
    if (class_respondsToSelector(cls, coalesceSel)) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(backend, coalesceSel, NO);
    }
    SEL pinchSel = sel_registerName("setMultiFingerPinch:");
    if (class_respondsToSelector(cls, pinchSel)) {
        ((void (*)(id, SEL, int64_t))objc_msgSend)(backend, pinchSel, 2);
    }
}
