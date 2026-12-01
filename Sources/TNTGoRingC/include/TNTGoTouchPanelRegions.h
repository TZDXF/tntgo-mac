#ifndef TNTGO_TOUCH_PANEL_REGIONS_H
#define TNTGO_TOUCH_PANEL_REGIONS_H

#include <stdint.h>

enum { TNTGoSetTouchPanelRegions = 1 };

typedef struct {
    double minX, minY, maxX, maxY;
} TNTGoTouchPanelRect;

/* Coordinates in the display's unit rectangle, after digitizer rotation. */
typedef struct {
    TNTGoTouchPanelRect trackpad;
    TNTGoTouchPanelRect trackpadHitEllipse;
    TNTGoTouchPanelRect keyboard;
    int32_t rotation;
    uint32_t keyboardOnTop;
} TNTGoTouchPanelRegions;

#endif
