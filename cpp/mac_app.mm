// macOS app behavior: EasyBoard has a Dock icon only while its window is open. While it only runs in
// the menu bar (closed to the tray, or started minimized), it switches to an "accessory" app: no Dock
// icon and no menu bar of its own, like other menu bar apps. Also reads pictures out of drags.
// Used by src/ui/backend.rs.
#import <AppKit/AppKit.h>
#include <cstdio>

// The picture inside the last drag onto the window, written to `path` as a PNG. Some browsers drag
// a picture that is also a link as just the link (to a web page) plus the picture's own data, which
// Qt doesn't pass on. Called while the drop is handled (qml/Main.qml, droppedPicture).
extern "C" bool easyboard_dragged_picture(const char *path) {
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
        NSString *type = [board availableTypeFromArray:@[ NSPasteboardTypePNG, @"public.jpeg", @"com.compuserve.gif",
                                                          @"org.webmproject.webp", NSPasteboardTypeTIFF ]];
        NSData *data = type ? [board dataForType:type] : nil;
        NSBitmapImageRep *picture = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
        NSData *png = picture ? [picture representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
        if (!png) {
            // for bug reports: what the drag did contain
            fprintf(stderr, "dragged picture: none in %s\n", [[[board types] componentsJoinedByString:@", "] UTF8String] ?: "(nothing)");
            return false;
        }
        return [png writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
    }
}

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

// The window's blur and shadow (see cpp/blur.cpp). `view` is the window's QWindow::winId(), an NSView.
// Blur: a system "behind window" effect view under Qt's own view (Qt's drawing is see-through), cut to the
// window's rounded corners. Shadow: the system draws it around what the window shows, so it only has to be on.
extern "C" bool easyboard_mac_blur(uintptr_t view, bool on, int radius) {
    @autoreleasepool {
        NSView *v = (__bridge NSView *)(void *)view;
        NSWindow *window = v.window;
        NSView *frame = window.contentView.superview;
        if (!window || !frame)
            return false;
        NSVisualEffectView *fx = nil;
        for (NSView *sub in frame.subviews)
            if ([sub.identifier isEqualToString:@"easyboard-blur"])
                fx = (NSVisualEffectView *)sub;
        if (!on) {
            [fx removeFromSuperview];
            return false;
        }
        window.opaque = NO;
        window.backgroundColor = [NSColor clearColor];
        if (!fx) {
            fx = [[NSVisualEffectView alloc] initWithFrame:window.contentView.frame];
            fx.identifier = @"easyboard-blur";
            fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            fx.material = NSVisualEffectMaterialUnderWindowBackground;
            fx.state = NSVisualEffectStateActive;
            fx.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [frame addSubview:fx positioned:NSWindowBelow relativeTo:window.contentView];
        }
        const CGFloat r = radius > 0 ? radius : 0;
        NSImage *mask = [NSImage imageWithSize:NSMakeSize(2 * r + 1, 2 * r + 1) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            [[NSColor blackColor] set];
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:r yRadius:r] fill];
            return YES;
        }];
        mask.capInsets = NSEdgeInsetsMake(r, r, r, r);
        mask.resizingMode = NSImageResizingModeStretch;
        fx.maskImage = mask;
        [window invalidateShadow];
        return true;
    }
}

extern "C" bool easyboard_mac_shadow(uintptr_t view, int radius) {
    @autoreleasepool {
        NSWindow *window = ((__bridge NSView *)(void *)view).window;
        if (!window)
            return false;
        window.hasShadow = radius >= 0;
        [window invalidateShadow];
        return radius >= 0;
    }
}
