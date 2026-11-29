// Title bar of the window on macOS, compiled on macOS only.
//
// Overlay style: the content view takes the whole window (full size content
// view), the title bar is transparent, the title is hidden, and the three
// standard buttons (close, minimize, zoom) can be moved. AppKit puts the
// buttons back at their default place when it lays the title bar out again
// (after a resize, when the window leaves fullscreen, when it becomes key...),
// so observers apply the position again after those notifications.
//
// Position of the buttons: `x` is the distance from the left edge of the
// window to the left edge of the close button, `y` the distance from the top
// edge of the window to the top edge of the buttons, in points. A negative
// value keeps the default place of the system on that axis.

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

#ifndef HXCPP_H
#include <hxcpp.h>
#endif

#include <vector>

#include "linc_sdl.h"

// What is kept for the title bar of one window. An app can have more windows
// than the main one, each with its own style. A state is created the first
// time a window is given a style, and dropped when the window is destroyed
// (forgetWindowTitleBar); the one of the main window lives as long as the app.
struct ClayTitleBarState {
    SDL_Window *sdlWindow;
    // Not retained: the state is dropped before the window is destroyed
    __unsafe_unretained NSWindow *nsWindow;
    int style;
    CGFloat buttonsX;
    CGFloat buttonsY;
    BOOL buttonsMoved;
    // Tokens of the notification observers of this window
    NSMutableArray *observers;
};

// Only touched on the main thread
static std::vector<ClayTitleBarState *> _clayTitleBarStates;

static ClayTitleBarState *clayTitleBarStateOf(NSWindow *nsWindow) {
    if (nsWindow == nil) {
        return NULL;
    }
    for (size_t i = 0; i < _clayTitleBarStates.size(); i++) {
        if (_clayTitleBarStates[i]->nsWindow == nsWindow) {
            return _clayTitleBarStates[i];
        }
    }
    return NULL;
}

static ClayTitleBarState *clayTitleBarStateOfSdl(SDL_Window *window) {
    for (size_t i = 0; i < _clayTitleBarStates.size(); i++) {
        if (_clayTitleBarStates[i]->sdlWindow == window) {
            return _clayTitleBarStates[i];
        }
    }
    return NULL;
}

// Overlay style and window drags. With a full size content view, the views
// of AppKit's title bar (about 34 points at the top) lie above the content
// view: a press there reaches the content view, and AppKit also starts a
// window move when the mouse is dragged. A drag that starts on a control
// drawn in that strip, a tab for instance, moved the window instead of the
// tab. In overlay style with hit regions, the window is therefore not
// movable by the system (`setMovable:NO`, as Chromium does for its own title
// bars), and a press on a draggable region starts the move explicitly
// (`performWindowDragWithEvent:`); a double click there does what the
// system's title bar does (zoom or minimize, from the user's preference).
// Without hit regions, and in the default style, the window stays movable
// by the system and nothing changes.
static IMP _claySdlMouseDown = NULL;

// Whether a press at `location` (window coordinates of AppKit, from the
// bottom) is on a draggable region: 1 or 0 from the hit regions in overlay
// style, -1 when the system decides
static int clayCanMoveWindowAt(NSWindow *nsWindow, NSPoint location) {
    ClayTitleBarState *state = clayTitleBarStateOf(nsWindow);
    if (state == NULL || state->style != 1) {
        return -1;
    }
    // Window coordinates from the top, computed like SDL's own hit test
    const int height = (int)[[nsWindow contentView] frame].size.height;
    const int kind = linc::sdl::windowHitKindAt(state->sdlWindow, (int)location.x, height - (((int)location.y) - 1));
    if (kind < 0) {
        return -1;
    }
    return kind == SDL_HITTEST_DRAGGABLE ? 1 : 0;
}

// The system's title bar double click: the user's preference
static void clayTitleBarDoubleClick(NSWindow *nsWindow) {
    NSString *action = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleActionOnDoubleClick"];
    if (action == nil) {
        // Older systems: a boolean for minimize
        if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AppleMiniaturizeOnDoubleClick"]) {
            action = @"Minimize";
        }
        else {
            action = @"Maximize";
        }
    }
    if ([action isEqualToString:@"Minimize"]) {
        [nsWindow performMiniaturize:nil];
    }
    else if ([action isEqualToString:@"Maximize"] || [action isEqualToString:@"Fill"]) {
        [nsWindow performZoom:nil];
    }
}

static void clayMouseDown(id self, SEL _cmd, NSEvent *event) {
    NSWindow *nsWindow = [(NSView *)self window];
    if (nsWindow != nil && ![nsWindow isMovable] && clayCanMoveWindowAt(nsWindow, [event locationInWindow]) == 1) {
        if ([event clickCount] == 2) {
            clayTitleBarDoubleClick(nsWindow);
        }
        else {
            [nsWindow performWindowDragWithEvent:event];
        }
        return;
    }
    if (_claySdlMouseDown != NULL) {
        ((void (*)(id, SEL, NSEvent *))_claySdlMouseDown)(self, _cmd, event);
    }
}

// Replaces `mouseDown:` of the class of the window's content view (SDL's
// view), once: every window of SDL has a content view of that class
static void clayInstallMouseDown(NSWindow *nsWindow) {
    if (_claySdlMouseDown != NULL) {
        return;
    }
    NSView *contentView = [nsWindow contentView];
    if (contentView == nil) {
        return;
    }
    Class viewClass = [contentView class];
    SEL selector = @selector(mouseDown:);
    Method method = class_getInstanceMethod(viewClass, selector);
    if (method == NULL) {
        return;
    }
    _claySdlMouseDown = method_getImplementation(method);
    class_replaceMethod(viewClass, selector, (IMP)clayMouseDown, method_getTypeEncoding(method));
}

// Movable by the system unless the overlay title bar has hit regions
static void clayUpdateMovable(SDL_Window *window, NSWindow *nsWindow) {
    if (window == NULL || nsWindow == nil) {
        return;
    }
    ClayTitleBarState *state = clayTitleBarStateOf(nsWindow);
    const BOOL regions = state != NULL && linc::sdl::windowHitKindAt(window, 0, 0) >= 0;
    const BOOL movable = !(state != NULL && state->style == 1 && regions);
    if ([nsWindow isMovable] != movable) {
        [nsWindow setMovable:movable];
    }
    // The drags are then started here (clayMouseDown), not by SDL
    linc::sdl::setWindowDragsHandledByApp(window, !movable);
}

static NSWindow *clayCocoaWindow(SDL_Window *window) {
    if (window == NULL) {
        return nil;
    }
    SDL_PropertiesID props = SDL_GetWindowProperties(window);
    return (__bridge NSWindow *)SDL_GetPointerProperty(props, SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
}

// Places the three standard buttons. The view that holds the title bar is
// resized so that the buttons sit at the requested distance from the top.
static void clayLayoutTitleBarButtons(ClayTitleBarState *state) {
    NSWindow *nsWindow = state != NULL ? state->nsWindow : nil;
    if (nsWindow == nil) {
        return;
    }
    if (([nsWindow styleMask] & NSWindowStyleMaskFullScreen) != 0) {
        // In fullscreen the title bar belongs to another window of the system
        return;
    }
    NSButton *close = [nsWindow standardWindowButton:NSWindowCloseButton];
    NSButton *miniaturize = [nsWindow standardWindowButton:NSWindowMiniaturizeButton];
    NSButton *zoom = [nsWindow standardWindowButton:NSWindowZoomButton];
    if (close == nil || miniaturize == nil || zoom == nil) {
        // Borderless window: no button
        return;
    }
    NSView *titleBarView = [close superview];
    NSView *container = titleBarView != nil ? [titleBarView superview] : nil;
    if (container == nil) {
        return;
    }

    BOOL custom = state->style == 1 && (state->buttonsX >= 0 || state->buttonsY >= 0);
    if (!custom) {
        if (state->buttonsMoved) {
            // Back to the layout of the system: AppKit computes it again
            state->buttonsMoved = NO;
            NSRect frame = [nsWindow frame];
            NSRect contentLayout = [nsWindow contentLayoutRect];
            CGFloat height = frame.size.height - (contentLayout.origin.y + contentLayout.size.height);
            NSRect containerFrame = [container frame];
            if (height > 0) {
                containerFrame.size.height = height;
                containerFrame.origin.y = frame.size.height - height;
                [container setFrame:containerFrame];
            }
            [titleBarView setNeedsLayout:YES];
            [titleBarView layoutSubtreeIfNeeded];
        }
        return;
    }

    // Let AppKit finish a pending layout of the title bar first (after a
    // style change for instance), else it would undo the placement below
    NSView *themeFrame = [[nsWindow contentView] superview];
    if (themeFrame != nil) {
        [themeFrame layoutSubtreeIfNeeded];
    }

    NSRect closeFrame = [close frame];
    CGFloat spacing = [miniaturize frame].origin.x - closeFrame.origin.x;
    CGFloat buttonHeight = closeFrame.size.height;
    CGFloat x = state->buttonsX >= 0 ? state->buttonsX : closeFrame.origin.x;

    CGFloat originY = closeFrame.origin.y;
    if (state->buttonsY >= 0) {
        // The container is as high as the buttons plus the same margin above
        // and below them, and stays attached to the top of the window
        CGFloat containerHeight = buttonHeight + 2 * state->buttonsY;
        NSRect containerFrame = [container frame];
        containerFrame.size.height = containerHeight;
        containerFrame.origin.y = [nsWindow frame].size.height - containerHeight;
        [container setFrame:containerFrame];
        originY = state->buttonsY;
    }

    NSButton *buttons[3] = { close, miniaturize, zoom };
    for (int i = 0; i < 3; i++) {
        [buttons[i] setFrameOrigin:NSMakePoint(x + i * spacing, originY)];
    }
    state->buttonsMoved = YES;
}

// The overlay title bar: the content under a transparent title bar without
// its title. Applied when the style is set, and again after fullscreen
static void clayApplyOverlayStyle(NSWindow *nsWindow) {
    NSWindowStyleMask mask = [nsWindow styleMask];
    BOOL titled = (mask & NSWindowStyleMaskTitled) != 0;
    if (titled && (mask & NSWindowStyleMaskFullSizeContentView) == 0) {
        [nsWindow setStyleMask:mask | NSWindowStyleMaskFullSizeContentView];
    }
    [nsWindow setTitlebarAppearsTransparent:YES];
    [nsWindow setTitleVisibility:NSWindowTitleHidden];
}

// Applies the place of the buttons again when AppKit lays the title bar of
// the window out. The observers are added once per window.
static void clayObserveTitleBarWindow(ClayTitleBarState *state) {
    if (state->observers != nil) {
        return;
    }
    state->observers = [[NSMutableArray alloc] init];
    NSWindow *nsWindow = state->nsWindow;
    SDL_Window *sdlWindow = state->sdlWindow;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSArray *names = @[
        NSWindowDidResizeNotification,
        NSWindowDidEndLiveResizeNotification,
        NSWindowDidExitFullScreenNotification,
        NSWindowDidBecomeKeyNotification,
        NSWindowDidResignKeyNotification,
        NSWindowDidDeminiaturizeNotification,
        NSWindowDidChangeScreenNotification
    ];
    for (NSNotificationName name in names) {
        // queue:nil runs the block on the thread that posts the notification
        // (the main thread for window notifications). The blocks keep the
        // SDL window, not the state: the state is looked up again each time,
        // as it is dropped when the window is destroyed
        id observer = [center addObserverForName:name
            object:nsWindow
            queue:nil
            usingBlock:^(NSNotification *notification) {
                ClayTitleBarState *target = clayTitleBarStateOfSdl(sdlWindow);
                if (target != NULL && target->style == 1) {
                    if ([[notification name] isEqualToString:NSWindowDidExitFullScreenNotification]) {
                        // SDL gives the window its windowed style again when
                        // it leaves fullscreen (windowDidExitFullScreen:
                        // SetWindowStyle(GetWindowWindowedStyle)), which drops
                        // the full size content view: applied again once SDL
                        // is done (the next turn of the main loop)
                        dispatch_async(dispatch_get_main_queue(), ^{
                            ClayTitleBarState *again = clayTitleBarStateOfSdl(sdlWindow);
                            if (again != NULL && again->style == 1) {
                                clayApplyOverlayStyle(again->nsWindow);
                                clayLayoutTitleBarButtons(again);
                                clayUpdateMovable(again->sdlWindow, again->nsWindow);
                            }
                        });
                    }
                    clayLayoutTitleBarButtons(target);
                }
            }];
        [state->observers addObject:observer];
    }
}

namespace linc {
    namespace sdl {

        // style: 0 default (title bar of the system), 1 overlay
        void setWindowTitleBarStyle(SDL_Window* window, int style, float buttonsX, float buttonsY) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return;
                }
                ClayTitleBarState *state = clayTitleBarStateOfSdl(window);
                if (state == NULL) {
                    state = new ClayTitleBarState();
                    state->sdlWindow = window;
                    state->nsWindow = nsWindow;
                    state->style = 0;
                    state->buttonsX = -1;
                    state->buttonsY = -1;
                    state->buttonsMoved = NO;
                    state->observers = nil;
                    _clayTitleBarStates.push_back(state);
                }
                state->style = style == 1 ? 1 : 0;
                state->buttonsX = buttonsX;
                state->buttonsY = buttonsY;

                NSWindowStyleMask mask = [nsWindow styleMask];
                if (state->style == 1) {
                    clayApplyOverlayStyle(nsWindow);
                    clayObserveTitleBarWindow(state);
                    clayInstallMouseDown(nsWindow);
                }
                else {
                    if ((mask & NSWindowStyleMaskFullSizeContentView) != 0) {
                        [nsWindow setStyleMask:mask & ~NSWindowStyleMaskFullSizeContentView];
                    }
                    [nsWindow setTitlebarAppearsTransparent:NO];
                    [nsWindow setTitleVisibility:NSWindowTitleVisible];
                }
                clayLayoutTitleBarButtons(state);
                clayUpdateMovable(window, nsWindow);
            }
        }

        // The window is about to be destroyed (linc_sdl.cpp)
        void forgetWindowTitleBar(SDL_Window* window) {
            @autoreleasepool {
                for (size_t i = 0; i < _clayTitleBarStates.size(); i++) {
                    ClayTitleBarState *state = _clayTitleBarStates[i];
                    if (state->sdlWindow != window) {
                        continue;
                    }
                    if (state->observers != nil) {
                        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
                        for (id observer in state->observers) {
                            [center removeObserver:observer];
                        }
                        [state->observers removeAllObjects];
                        #if !__has_feature(objc_arc)
                        [state->observers release];
                        #endif
                        state->observers = nil;
                    }
                    _clayTitleBarStates.erase(_clayTitleBarStates.begin() + i);
                    delete state;
                    return;
                }
            }
        }

        // Called when the hit regions change (linc_sdl.cpp)
        void windowHitRegionsChanged(SDL_Window* window) {
            @autoreleasepool {
                clayUpdateMovable(window, clayCocoaWindow(window));
            }
        }

        // A tool window: SDL does nothing with SDL_WINDOW_UTILITY on macOS.
        // The window is left out of the Window menu and of the windows the
        // user cycles through (cmd-`), and follows the app from one space
        // to another instead of being a window of its own in Mission Control.
        void setWindowUtilityMac(SDL_Window* window) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return;
                }
                [nsWindow setExcludedFromWindowsMenu:YES];
                NSWindowCollectionBehavior behavior = [nsWindow collectionBehavior];
                behavior &= ~(NSWindowCollectionBehaviorManaged | NSWindowCollectionBehaviorParticipatesInCycle);
                behavior |= NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
                [nsWindow setCollectionBehavior:behavior];
            }
        }

        // After SDL showed a window opened with createExtraWindow.
        // AppKit gives a window the level of its parent when it becomes its
        // child, which SDL does each time it shows a window that has a
        // parent: a window that stays on top is given its level again, else
        // it would only stay above its parent. `orderFront`: the window is
        // brought above the others of its level, without the keyboard and
        // without activating the app.
        void windowShownMac(SDL_Window* window, bool orderFront) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil || [nsWindow isMiniaturized]) {
                    return;
                }
                const SDL_WindowFlags flags = SDL_GetWindowFlags(window);
                if ((flags & SDL_WINDOW_ALWAYS_ON_TOP) != 0 && (flags & SDL_WINDOW_FULLSCREEN) == 0
                    && [nsWindow level] != NSFloatingWindowLevel) {
                    [nsWindow setLevel:NSFloatingWindowLevel];
                }
                if (orderFront) {
                    [nsWindow orderFront:nil];
                }
            }
        }

        // The candidate (SDL window id) in front at a point of the desktop
        // (SDL's desktop coordinates: points, from the top left corner of
        // the primary display), 0 when none is there. AppKit is asked for
        // the window at the point, then for the one below it, and so on:
        // the windows that are not candidates are looked through.
        int windowIdAtGlobalPointMac(float x, float y, ::Array<int> candidates) {
            @autoreleasepool {
                // AppKit counts from the bottom left corner of the primary display
                const CGFloat primaryHeight = CGDisplayBounds(CGMainDisplayID()).size.height;
                const NSPoint point = NSMakePoint(x, primaryHeight - y);
                NSInteger number = 0;
                for (int guard = 0; guard < 1024; guard++) {
                    number = [NSWindow windowNumberAtPoint:point belowWindowWithWindowNumber:number];
                    if (number <= 0) {
                        return 0;
                    }
                    for (int i = 0; i < candidates->length; i++) {
                        NSWindow *nsWindow = clayCocoaWindow(SDL_GetWindowFromID((SDL_WindowID)candidates[i]));
                        if (nsWindow != nil && [nsWindow windowNumber] == number) {
                            return candidates[i];
                        }
                    }
                }
                return 0;
            }
        }

        // For diagnostics (CLAY_DEBUG_RESIZE): the frame of the window, the
        // bounds of its content view and, for each layer with a drawable
        // size (the Metal layer ANGLE draws to), its bounds, scale, drawable
        // size and gravity
        ::String windowLayerDescribe(SDL_Window* window) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return ::String("");
                }
                NSMutableString *out = [NSMutableString string];
                NSRect frame = [nsWindow frame];
                NSView *content = [nsWindow contentView];
                [out appendFormat:@"frame=%.0fx%.0f content=%.0fx%.0f", frame.size.width, frame.size.height,
                    [content bounds].size.width, [content bounds].size.height];
                NSMutableArray *stack = [NSMutableArray arrayWithObject:content];
                while ([stack count] > 0) {
                    NSView *view = [stack lastObject];
                    [stack removeLastObject];
                    CALayer *root = [view layer];
                    NSMutableArray *layers = root != nil ? [NSMutableArray arrayWithObject:root] : [NSMutableArray array];
                    while ([layers count] > 0) {
                        CALayer *layer = [layers lastObject];
                        [layers removeLastObject];
                        if ([layer respondsToSelector:@selector(drawableSize)]) {
                            CGSize drawable = ((CGSize (*)(id, SEL))objc_msgSend)(layer, @selector(drawableSize));
                            [out appendFormat:@" layer=%.0fx%.0f@%.1f drawable=%.0fx%.0f gravity=%@",
                                [layer bounds].size.width, [layer bounds].size.height, [layer contentsScale],
                                drawable.width, drawable.height, [layer contentsGravity]];
                        }
                        for (CALayer *sub in [layer sublayers]) [layers addObject:sub];
                    }
                    for (NSView *sub in [view subviews]) [stack addObject:sub];
                }
                return ::String([out UTF8String]);
            }
        }

        // Whether the window is in the fullscreen of a space (1) or not (0),
        // as AppKit tells it (its style mask)
        int windowIsInFullscreenSpace(SDL_Window* window) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return 0;
                }
                return ([nsWindow styleMask] & NSWindowStyleMaskFullScreen) != 0 ? 1 : 0;
            }
        }

        // Whether AppKit reports the window as visible right now
        // (`occlusionState`): 1 visible, 0 occluded, minimized or on another
        // space. For diagnostics: the app normally follows the occlusion
        // notifications (SDL_EVENT_WINDOW_OCCLUDED and EXPOSED)
        int windowOcclusionVisible(SDL_Window* window) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return -1;
                }
                return ([nsWindow occlusionState] & NSWindowOcclusionStateVisible) != 0 ? 1 : 0;
            }
        }

        // For tests: whether a press at (x, y), window coordinates from the
        // top in points, moves the window (1 or 0), and what decides: the
        // hit regions of an overlay title bar ("1 regions", "0 regions"), or
        // the system, the window being movable or not ("1 system")
        ::String windowTitleBarCanMoveAt(SDL_Window* window, int x, int y) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return ::String("");
                }
                const int height = (int)[[nsWindow contentView] frame].size.height;
                // Back to AppKit's coordinates, the inverse of the conversion above
                const NSPoint location = NSMakePoint(x, height - y + 1);
                const int answer = clayCanMoveWindowAt(nsWindow, location);
                if (answer >= 0) {
                    return ::String(answer == 1 ? "1 regions" : "0 regions");
                }
                return ::String([nsWindow isMovable] ? "1 system" : "0 system");
            }
        }

        // State of the title bar read back from AppKit, for tests:
        // "style=1 fullSize=1 transparent=1 titleHidden=1 close=12,21 spacing=20"
        // (close: left of the close button from the left of the window and
        // top of the button from the top of the window, -1,-1 without buttons)
        ::String windowTitleBarDescribe(SDL_Window* window) {
            @autoreleasepool {
                NSWindow *nsWindow = clayCocoaWindow(window);
                if (nsWindow == nil) {
                    return ::String("");
                }
                NSWindowStyleMask mask = [nsWindow styleMask];
                NSButton *close = [nsWindow standardWindowButton:NSWindowCloseButton];
                NSButton *miniaturize = [nsWindow standardWindowButton:NSWindowMiniaturizeButton];
                CGFloat closeX = -1;
                CGFloat closeY = -1;
                CGFloat spacing = 0;
                if (close != nil) {
                    NSRect inWindow = [close convertRect:[close bounds] toView:nil];
                    closeX = inWindow.origin.x;
                    closeY = [nsWindow frame].size.height - (inWindow.origin.y + inWindow.size.height);
                    if (miniaturize != nil) {
                        spacing = [miniaturize frame].origin.x - [close frame].origin.x;
                    }
                }
                ClayTitleBarState *titleBarState = clayTitleBarStateOfSdl(window);
                NSString *text = [NSString stringWithFormat:@"style=%d fullSize=%d transparent=%d titleHidden=%d close=%g,%g spacing=%g",
                    titleBarState != NULL ? titleBarState->style : 0,
                    (mask & NSWindowStyleMaskFullSizeContentView) != 0 ? 1 : 0,
                    [nsWindow titlebarAppearsTransparent] ? 1 : 0,
                    [nsWindow titleVisibility] == NSWindowTitleHidden ? 1 : 0,
                    (double)closeX, (double)closeY, (double)spacing];
                return ::String::create([text UTF8String]);
            }
        }

    }
}
