#ifndef CWindowBridge_h
#define CWindowBridge_h

#include <ApplicationServices/ApplicationServices.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

CF_ASSUME_NONNULL_BEGIN

/// True when the private SkyLight symbols needed to map windows to Mission Control Spaces resolved.
bool CWBIsSpaceAPIAvailable(void);

/// Managed Space IDs containing `windowID` (CFArray of CFNumber). NULL when unavailable.
CFArrayRef _Nullable CWBCopySpacesForWindow(uint32_t windowID) CF_RETURNS_RETAINED;

/// Mission Control layout: one dictionary per display
/// ("Display Identifier", "Current Space", "Spaces"). NULL when unavailable.
CFArrayRef _Nullable CWBCopyManagedDisplaySpaces(void) CF_RETURNS_RETAINED;

/// UUID string of a CGDirectDisplayID, matching "Display Identifier" of CWBCopyManagedDisplaySpaces.
CFStringRef _Nullable CWBCopyDisplayUUIDString(uint32_t displayID) CF_RETURNS_RETAINED;

/// CGWindowID backing an accessibility window element, or 0.
uint32_t CWBWindowIDForElement(AXUIElementRef element);

/// Accessibility element of `pid` addressed by its raw remote element id.
/// kAXWindowsAttribute only lists windows on the Spaces that are visible right now; this reaches the
/// windows sitting on other desktops / other displays' hidden Spaces. NULL when unavailable.
AXUIElementRef _Nullable CWBCreateRemoteElement(pid_t pid, uint64_t elementID) CF_RETURNS_RETAINED;

/// Makes `windowID` of `pid` the frontmost key window, switching display / Space like Mission Control.
/// Returns false when the private API is unavailable or the call failed.
bool CWBFocusWindow(pid_t pid, uint32_t windowID);

/// Updates Dock gesture preferences via HIServices CoreDockSetPreferences (e.g. showDesktopGestureEnabled).
bool CWBSetCoreDockPreferences(CFDictionaryRef preferences);

/// Ensures macOS's trackpad backend (MTTGestureBackEnd) has 4/5-finger radial gestures enabled (2)
/// so native five-finger spread ("Show Desktop") works smoothly.
void CWBEnableTrackpadMultiFingerPinch(void);

CF_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif

#endif /* CWindowBridge_h */
