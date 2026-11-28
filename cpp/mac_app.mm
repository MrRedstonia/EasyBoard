// macOS app behavior: EasyBoard has a Dock icon only while its window is open. While it only runs in
// the menu bar (closed to the tray, or started minimized), it switches to an "accessory" app: no Dock
// icon and no menu bar of its own, like other menu bar apps. Used by src/ui/backend.rs.
#import <AppKit/AppKit.h>
#include <cstdio>

extern "C" void easyboard_set_dock_icon(bool visible) {
    // after the event that hid or showed the window is done (switching in the middle of it can be
    // undone by the window's own handling)
    dispatch_async(dispatch_get_main_queue(), ^{
        NSApplicationActivationPolicy policy = visible ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory;
        if ([NSApp activationPolicy] != policy) {
            // the frontmost app keeps its Dock icon: hand the focus back to the previous app first
            if (!visible) [NSApp deactivate];
            BOOL ok = [NSApp setActivationPolicy:policy];
            fprintf(stderr, "dock icon %s: %s\n", visible ? "shown" : "hidden", ok ? "ok" : "refused by macOS");
        }
        // coming back from the menu bar: bring the window to the front, as a click on a Dock icon would
        if (visible) [NSApp activateIgnoringOtherApps:YES];
    });
}
