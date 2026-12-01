#ifndef CMultitouch_h
#define CMultitouch_h

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t identifier;
    int32_t state;
    float x;
    float y;
    float size;
} CMTTouchSample;

typedef void (*CMTFrameCallback)(int32_t deviceIndex,
                                 const CMTTouchSample *samples,
                                 int32_t sampleCount,
                                 double timestamp);

/// Starts listening on all available trackpad multitouch devices.
/// Safe to call repeatedly (stops previous listeners first).
/// Returns number of registered trackpad devices, or 0 on failure.
int32_t CMTStartListening(CMTFrameCallback callback);

/// Stops listening on all currently registered multitouch devices.
void CMTStopListening(void);

#ifdef __cplusplus
}
#endif

#endif /* CMultitouch_h */
