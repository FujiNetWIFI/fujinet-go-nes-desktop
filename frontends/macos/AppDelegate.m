/*
 * NESAppDelegate -- the window, the menu bar and the session's lifetime.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#import "AppDelegate.h"

#import "DisplayView.h"
#import "KeyForward.h"
#import "controllers/ControllersWindow.h"
#import "debugger/DebuggerWindow.h"
#import "SettingsWindow.h"
#import "help/HelpWindow.h"

#include <stdlib.h>
#include <string.h>

#define APP_TITLE @"FujiNet Go NES"

/* How long a gamepad connect/disconnect message stays over the picture. */
#define TOAST_SECONDS 3.0

@class NESAppDelegate;

/* The content view sits between AppKit and the session: it forwards keys
 * and the drop, and leaves the display purely about pixels. */
@interface NESContentView : NSView
@property (nonatomic) nessession *session;
@property (nonatomic, weak) NESAppDelegate *owner;
@end

@interface NESAppDelegate ()
- (void)runSysaction:(int)sa;
- (void)loadMedia:(NSString *)path;
@end

@implementation NESContentView

- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent *)e
{
    if ([e isARepeat]) return;
    const uint32_t ks = NESKeysymFromEvent(e);
    if (!ks) return;
    /* While the emulated keyboard captures, every key is its key (Escape,
     * Tab, F9/F11/F12 included); Cmd shortcuts stay the menus'. */
    if (nessession_keyboard_captures(self.session)) {
        if (!([e modifierFlags] & NSEventModifierFlagCommand)) nessession_key(self.session, ks, 1);
        return;
    }
    if (ks == NES_KEYSYM_F9) { [NESControllersWindow toggleWithSession:self.session]; return; }
    if (ks == NES_KEYSYM_F11) { [[self window] toggleFullScreen:nil]; return; }
    if (ks == NES_KEYSYM_F12) { [NESDebuggerWindow toggleForSession:self.session]; return; }

    const int sa = nessession_key_sysaction(self.session, ks);
    if (sa >= 0) { [self.owner runSysaction:sa]; return; }
    nessession_key(self.session, ks, 1);
}

- (void)keyUp:(NSEvent *)e
{
    const uint32_t ks = NESKeysymFromEvent(e);
    if (ks) nessession_key(self.session, ks, 0);
}

/* Modifier keys arrive as flagsChanged, not keyDown/keyUp; Select is on
 * Right Shift by default and would otherwise never press. */
- (void)flagsChanged:(NSEvent *)e
{
    int down = 0;
    const uint32_t ks = NESKeysymFromFlagsChange(e, &down);
    if (ks) nessession_key(self.session, ks, down);
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    (void)sender;
    return NSDragOperationCopy;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    NSArray *urls = [[sender draggingPasteboard] readObjectsForClasses:@[[NSURL class]] options:nil];
    if ([urls count] == 0) return NO;
    [self.owner loadMedia:[(NSURL *)urls[0] path]];
    return YES;
}
@end

@implementation NESAppDelegate {
    nessession *_session;
    const char *_cartPath;
    NSWindow *_window;
    NESDisplayView *_display;
    id<NSObject> _activity;          /* no App Nap, no timer coalescing while we run */
    NESContentView *_content;
    NSTimer *_statusTimer;
    NSTimer *_sysactTimer;

    /* the transient gamepad hot-plug message */
    NSTextField *_toast;
    unsigned _toastGeneration;
    NSUInteger _toastSerial;

    NSMenuItem *_aspectItem, *_smoothItem;

    NESSettingsWindow *_settings;
    BOOL _terminating;

    NSWindow *_logWindow;
    NSTextView *_logView;
    NSTimer *_logTimer;
}

- (instancetype)initWithSession:(nessession *)session cartPath:(const char *)cartPath
{
    self = [super init];
    if (!self) return nil;
    _session = session;
    _cartPath = cartPath;
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    (void)note;

    /* An emulator is latency-critical work: App Nap must not throttle the
     * machine thread or coalesce its timers when the window is behind
     * another, and Game Mode (Info.plist) asks the system to favour it. */
    _activity = [[NSProcessInfo processInfo]
        beginActivityWithOptions:(NSActivityUserInitiated | NSActivityLatencyCritical)
                          reason:@"Emulating a Nintendo Entertainment System"];

    /* 256x240 at 8:7 pixels is 292x240; three times that is a comfortable
     * first window on any Mac. */
    _window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 876, 720)
                  styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [_window setTitle:APP_TITLE];
    [_window setCollectionBehavior:NSWindowCollectionBehaviorFullScreenPrimary];
    [_window center];

    _content = [[NESContentView alloc] initWithFrame:[[_window contentView] bounds]];
    _content.session = _session;
    _content.owner = self;
    [_content setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_content registerForDraggedTypes:@[NSPasteboardTypeFileURL]];

    _display = [[NESDisplayView alloc] initWithSession:_session];
    [_display setFrame:[_content bounds]];
    [_display setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_display setTvAspect:nessession_get_int(_session, "aspect", 0) == 0];
    [_display setSmooth:nessession_get_int(_session, "smooth", 0) != 0];
    [_content addSubview:_display];

    /* The hot-plug toast: a label over the top of the picture that fades. */
    _toast = [NSTextField labelWithString:@""];
    _toast.font = [NSFont boldSystemFontOfSize:13];
    _toast.textColor = NSColor.whiteColor;
    _toast.drawsBackground = YES;
    _toast.backgroundColor = [NSColor colorWithWhite:0.0 alpha:0.7];
    _toast.alignment = NSTextAlignmentCenter;
    _toast.alphaValue = 0.0;
    [_toast setFrame:NSMakeRect(0, [_content bounds].size.height - 34, [_content bounds].size.width, 26)];
    [_toast setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [_content addSubview:_toast];

    [_window setContentView:_content];
    [self buildMenu];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_content];
    [_window setDelegate:self];

    nessession_start_opts opts;
    nessession_default_opts(_session, &opts);
    if (_cartPath) opts.cart_path = _cartPath;
    if (nessession_start(_session, &opts) != 0) {
        NSAlert *a = [[NSAlert alloc] init];
        [a setMessageText:@"Could not start"];
        [a setInformativeText:[NSString stringWithUTF8String:nessession_last_error(_session)]];
        [a runModal];
    }
    _toastGeneration = nessession_gamepad_generation(_session);

    /* The family's launch hooks, for when the app misbehaves before a menu
     * is reachable. */
    if (getenv("NES_OPEN_CONTROLLERS")) [NESControllersWindow toggleWithSession:_session];
    if (getenv("NES_OPEN_DEBUGGER")) [NESDebuggerWindow showForSession:_session];
    if (getenv("NES_OPEN_SETTINGS")) [self showSettings:nil];
    if (getenv("NES_OPEN_KEYBOARD")) [NESControllersWindow showKeyboardWithSession:_session];

    _statusTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES
        block:^(NSTimer *t) { (void)t; [self updateTitle]; }];
    /* System actions the gamepad thread resolved (it cannot touch AppKit),
     * and gamepads coming and going. */
    _sysactTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES
        block:^(NSTimer *t) {
            (void)t;
            int sa;
            while (nessession_sysaction_take(self->_session, &sa)) [self runSysaction:sa];
            const unsigned gen = nessession_gamepad_generation(self->_session);
            if (gen != self->_toastGeneration) {
                self->_toastGeneration = gen;
                char msg[160];
                if (nessession_gamepad_last_event(self->_session, msg, sizeof msg) > 0)
                    [self showToast:[NSString stringWithUTF8String:msg]];
            }
        }];
    [self updateTitle];
}

- (void)showToast:(NSString *)text
{
    if (!text) return;
    _toast.stringValue = text;
    _toast.alphaValue = 1.0;
    const NSUInteger serial = ++_toastSerial;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(TOAST_SECONDS * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        /* a newer message restarts the clock */
        if (serial != self->_toastSerial) return;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.5;
            self->_toast.animator.alphaValue = 0.0;
        } completionHandler:nil];
    });
}

- (void)runSysaction:(int)sa
{
    switch (sa) {
    case NES_SYSACT_RESET_CONFIG: nessession_sysaction(_session, sa); break;
    case NES_SYSACT_PAUSE:
        /* the debugger window attaches, which stops the machine */
        [NESDebuggerWindow showForSession:_session];
        break;
    default: break;
    }
    [self updateTitle];
}

- (void)updateTitle
{
    NSString *state;
    char st[160];
    if (!nessession_is_running(_session)) {
        state = @"stopped";
    } else {
        nessession_cart_status(_session, st, sizeof st);
        state = [NSString stringWithFormat:@"FujiNet: %s", st];
        const char *cart = nessession_cart_path(_session);
        if (cart && cart[0])
            state = [NSString stringWithFormat:@"%@ — %@",
                     [[NSString stringWithUTF8String:cart] lastPathComponent], state];
    }
    /* the expansion-port keyboard and its Data Recorder */
    if (nessession_keyboard_captures(_session))
        state = [state stringByAppendingString:@" — KBD"];
    switch (nessession_tape_state(_session)) {
    case NES_TAPE_PLAYING:   state = [state stringByAppendingString:@" — Tape: PLAY"]; break;
    case NES_TAPE_RECORDING: state = [state stringByAppendingString:@" — Tape: REC"]; break;
    default: break;
    }
    /* The title bar is the status bar here: an AppKit window has no natural
     * place for one, and a floating HUD over the picture would be worse. */
    [_window setTitle:[NSString stringWithFormat:@"%@ — %@", APP_TITLE, state]];
}

/* Losing key status with keys held would leave the machine believing they
 * are still down. Only the keyboard's holds go: the Controllers panel's
 * pointer and the gamepads are not this window's to drop. */
- (void)windowDidResignKey:(NSNotification *)note
{
    if (_session && note.object == _window) nessession_release_keyboard(_session);
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app
{
    (void)app;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)note
{
    (void)note;
    _terminating = YES;
    /* Close the windows while the session is alive: AppKit closes them after
     * this returns, and their resign-key / will-close handlers use it. */
    _window.delegate = nil;
    for (NSWindow *w in [[NSApp windows] copy])
        if (w != _window) [w close];
    [_statusTimer invalidate];
    [_sysactTimer invalidate];
    [_display stop];
    if (_activity) {
        [[NSProcessInfo processInfo] endActivity:_activity];
        _activity = nil;
    }
    nessession_stop(_session);
    nessession_free(_session);
    _session = NULL;
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename
{
    (void)app;
    [self loadMedia:filename];
    return YES;
}

/* ---- menu ------------------------------------------------------------------ */

- (NSMenuItem *)item:(NSMenu *)menu title:(NSString *)title action:(SEL)sel key:(NSString *)key
{
    NSMenuItem *it = [menu addItemWithTitle:title action:sel keyEquivalent:key];
    [it setTarget:self];
    return it;
}

- (void)buildMenu
{
    NSMenu *bar = [[NSMenu alloc] init];

    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"About " APP_TITLE action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self item:appMenu title:@"Settings…" action:@selector(showSettings:) key:@","];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];
    [bar addItem:appItem];

    NSMenuItem *machineItem = [[NSMenuItem alloc] init];
    NSMenu *machine = [[NSMenu alloc] initWithTitle:@"Machine"];
    [self item:machine title:@"Open Cartridge…" action:@selector(openCart:) key:@"o"];
    [self item:machine title:@"Eject Cartridge" action:@selector(ejectCart:) key:@""];
    [self item:machine title:@"Import Cartridge to SD…" action:@selector(importToSd:) key:@""];
    [machine addItem:[NSMenuItem separatorItem]];
    /* Backspace is a binding (the console's RESET), not a key equivalent: a
     * menu equivalent would take the key before the bindings table sees it
     * and could not be remapped. */
    [self item:machine title:@"Reset Game (⌫)" action:@selector(resetGame:) key:@""];
    [self item:machine title:@"Reset to CONFIG" action:@selector(resetConfig:) key:@"r"];
    [machine addItem:[NSMenuItem separatorItem]];
    /* A Mac has no Scroll Lock: Cmd+K toggles keyboard mode instead. */
    [self item:machine title:@"Keyboard Mode" action:@selector(toggleKeyboardMode:) key:@"k"];
    NSMenuItem *tapeItem = [machine addItemWithTitle:@"Data Recorder" action:NULL keyEquivalent:@""];
    NSMenu *tape = [[NSMenu alloc] initWithTitle:@"Data Recorder"];
    [self item:tape title:@"Play Tape…" action:@selector(playTape:) key:@""];
    [self item:tape title:@"Record Tape…" action:@selector(recordTape:) key:@""];
    [self item:tape title:@"Stop" action:@selector(stopTape:) key:@""];
    [tapeItem setSubmenu:tape];
    [machineItem setSubmenu:machine];
    [bar addItem:machineItem];

    NSMenuItem *viewItem = [[NSMenuItem alloc] init];
    NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
    [self item:view title:@"Controllers (F9)" action:@selector(toggleControllers:) key:@"j"];
    [self item:view title:@"Debugger (F12)" action:@selector(toggleDebugger:) key:@"d"];
    [view addItem:[NSMenuItem separatorItem]];
    _aspectItem = [self item:view title:@"TV Aspect (8:7 pixels)" action:@selector(toggleAspect:) key:@""];
    [_aspectItem setState:(nessession_get_int(_session, "aspect", 0) == 0 ? NSControlStateValueOn : NSControlStateValueOff)];
    _smoothItem = [self item:view title:@"Smooth Scaling" action:@selector(toggleSmooth:) key:@""];
    [_smoothItem setState:(nessession_get_int(_session, "smooth", 0) ? NSControlStateValueOn : NSControlStateValueOff)];
    NSMenuItem *fs = [view addItemWithTitle:@"Enter Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    [fs setKeyEquivalentModifierMask:NSEventModifierFlagControl | NSEventModifierFlagCommand];
    [viewItem setSubmenu:view];
    [bar addItem:viewItem];

    NSMenuItem *fujiItem = [[NSMenuItem alloc] init];
    NSMenu *fuji = [[NSMenu alloc] initWithTitle:@"FujiNet"];
    [self item:fuji title:@"Web UI" action:@selector(openWebUI:) key:@""];
    [self item:fuji title:@"Console Log" action:@selector(showFujiNetLog:) key:@""];
    [fujiItem setSubmenu:fuji];
    [bar addItem:fujiItem];

    NSMenuItem *helpItem = [[NSMenuItem alloc] init];
    NSMenu *help = [[NSMenu alloc] initWithTitle:@"Help"];
    /* openHelp:, not showHelp: (AppKit's: "Help isn't available") */
    [self item:help title:APP_TITLE @" Help" action:@selector(openHelp:) key:@"?"];
    [helpItem setSubmenu:help];
    [bar addItem:helpItem];

    [NSApp setMainMenu:bar];
    [NSApp setHelpMenu:help];
    /* the Help menu's search field finds the Help's sections too */
    [NSApp registerUserInterfaceItemSearchHandler:[NESHelpWindow shared]];
}

/* For the window in front: Settings, the debugger's tab ... */
- (void)openHelp:(id)sender
{
    (void)sender;
    [[NESHelpWindow shared] showFor:[NSApp keyWindow]];
}

/* ---- actions ---------------------------------------------------------------- */

- (void)alert:(NSString *)title text:(NSString *)text
{
    NSAlert *a = [[NSAlert alloc] init];
    [a setMessageText:title];
    if (text) [a setInformativeText:text];
    [a runModal];
}

- (void)openCartAtPath:(NSString *)path
{
    if (nessession_load_cart(_session, [path fileSystemRepresentation]) != 0)
        [self alert:@"Could not open" text:[NSString stringWithUTF8String:nessession_last_error(_session)]];
    [self updateTitle];
}

- (void)loadMedia:(NSString *)path
{
    if (nessession_media_is_cartridge([path fileSystemRepresentation])) {
        [self openCartAtPath:path];
        return;
    }
    char dest[1024];
    if (nessession_import_media(_session, [path fileSystemRepresentation], dest, sizeof dest) != 0) {
        [self alert:@"Import failed" text:[NSString stringWithUTF8String:nessession_last_error(_session)]];
        return;
    }
    [self alert:@"Imported" text:@"Copied to FujiNet's SD folder. Mount it from CONFIG."];
}

- (NSString *)pickCartridge:(NSString *)title
{
    NSOpenPanel *p = [NSOpenPanel openPanel];
    [p setTitle:title];
    [p setAllowedFileTypes:@[@"nes", @"fuji"]];
    if ([p runModal] != NSModalResponseOK) return nil;
    return [[p URL] path];
}

- (void)openCart:(id)sender
{
    (void)sender;
    NSString *path = [self pickCartridge:@"Open Cartridge"];
    if (path) [self openCartAtPath:path];
}

- (void)ejectCart:(id)sender
{
    (void)sender;
    if (nessession_eject(_session) != 0)
        [self alert:@"Could not eject" text:[NSString stringWithUTF8String:nessession_last_error(_session)]];
    [self updateTitle];
}

- (void)importToSd:(id)sender
{
    (void)sender;
    NSString *path = [self pickCartridge:@"Import Cartridge to SD"];
    if (!path) return;
    char dest[1024];
    if (nessession_import_cart_to_sd(_session, [path fileSystemRepresentation], dest, sizeof dest) != 0) {
        [self alert:@"Import failed" text:[NSString stringWithUTF8String:nessession_last_error(_session)]];
        return;
    }
    [self alert:@"Imported"
           text:[NSString stringWithFormat:@"%@ is on the SD host. Boot it from CONFIG.",
                 [[NSString stringWithUTF8String:dest] lastPathComponent]]];
}

- (void)resetGame:(id)sender { (void)sender; nessession_reset_game(_session); }
- (void)resetConfig:(id)sender { (void)sender; [self runSysaction:NES_SYSACT_RESET_CONFIG]; }

/* ---- the expansion-port keyboard and the Data Recorder ---------------------- */

- (void)toggleKeyboardMode:(id)sender
{
    (void)sender;
    if (nessession_keyboard(_session) == NES_KBD_NONE) return;
    nessession_set_keyboard_mode(_session, !nessession_keyboard_mode(_session));
    [self updateTitle];
}

- (void)tapeResult:(int)rc title:(NSString *)title
{
    if (rc != 0)
        [self alert:title text:[NSString stringWithUTF8String:nessession_last_error(_session)]];
    [self updateTitle];
}

- (NSURL *)tapesURL
{
    const char *dir = nessession_tapes_path(_session);
    return (dir && dir[0]) ? [NSURL fileURLWithPath:[NSString stringWithUTF8String:dir] isDirectory:YES] : nil;
}

- (void)playTape:(id)sender
{
    (void)sender;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    [p setTitle:@"Play Tape"];
    NSURL *dir = [self tapesURL];
    if (dir) [p setDirectoryURL:dir];
    if ([p runModal] != NSModalResponseOK) return;
    [self tapeResult:nessession_tape_play(_session, [[[p URL] path] fileSystemRepresentation])
               title:@"Could not play the tape"];
}

- (void)recordTape:(id)sender
{
    (void)sender;
    NSSavePanel *p = [NSSavePanel savePanel];
    [p setTitle:@"Record Tape"];
    NSURL *dir = [self tapesURL];
    if (dir) [p setDirectoryURL:dir];
    [p setNameFieldStringValue:@"untitled.fbt"];
    if ([p runModal] != NSModalResponseOK) return;
    [self tapeResult:nessession_tape_record(_session, [[[p URL] path] fileSystemRepresentation])
               title:@"Could not record a tape"];
}

- (void)stopTape:(id)sender
{
    (void)sender;
    [self tapeResult:nessession_tape_stop(_session) title:@"Could not stop the tape"];
}

/* Keyboard Mode needs a keyboard; the Data Recorder comes with the Family
 * BASIC keyboard only. The check mark follows the session (Scroll Lock on
 * an external keyboard toggles it too). */
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    const SEL a = [item action];
    const int kbd = nessession_keyboard(_session);
    if (a == @selector(toggleKeyboardMode:)) {
        [item setState:(kbd != NES_KBD_NONE && nessession_keyboard_mode(_session))
                       ? NSControlStateValueOn : NSControlStateValueOff];
        return kbd != NES_KBD_NONE;
    }
    if (a == @selector(playTape:) || a == @selector(recordTape:))
        return kbd == NES_KBD_FAMILY_BASIC;
    if (a == @selector(stopTape:))
        return kbd == NES_KBD_FAMILY_BASIC && nessession_tape_state(_session) != NES_TAPE_IDLE;
    return YES;
}

- (void)toggleControllers:(id)sender { (void)sender; [NESControllersWindow toggleWithSession:_session]; }

- (void)toggleDebugger:(id)sender { (void)sender; [NESDebuggerWindow toggleForSession:_session]; }

/* The picture and the View menu follow the settings. aspect 0: a TV's
 * proportions (the default); 1: square pixels. */
- (void)applyDisplay
{
    const BOOL tv = nessession_get_int(_session, "aspect", 0) == 0;
    const BOOL smooth = nessession_get_int(_session, "smooth", 0) != 0;
    [_display setTvAspect:tv];
    [_display setSmooth:smooth];
    [_aspectItem setState:(tv ? NSControlStateValueOn : NSControlStateValueOff)];
    [_smoothItem setState:(smooth ? NSControlStateValueOn : NSControlStateValueOff)];
}

- (void)toggleAspect:(id)sender
{
    (void)sender;
    nessession_set_int(_session, "aspect", nessession_get_int(_session, "aspect", 0) == 0);
    [self applyDisplay];
    [_settings refreshDisplay];
}

- (void)toggleSmooth:(id)sender
{
    (void)sender;
    nessession_set_int(_session, "smooth", nessession_get_int(_session, "smooth", 0) == 0);
    [self applyDisplay];
    [_settings refreshDisplay];
}

/* ---- settings (SettingsWindow.m) --------------------------------------------- */

- (void)showSettings:(id)sender
{
    (void)sender;
    if (!_settings) {
        __weak NESAppDelegate *weakSelf = self;
        _settings = [[NESSettingsWindow alloc] initWithSession:_session];
        _settings.onDisplay = ^{ [weakSelf applyDisplay]; };
        _settings.onInput = ^{ [NESControllersWindow refresh]; };
        _settings.onMachine = ^{ [weakSelf updateTitle]; };
        _settings.onControls = ^(BOOL open) { [weakSelf controls:open]; };
        _settings.onWebUI = ^{ [weakSelf openWebUI:nil]; };
        _settings.onRestart = ^{ [weakSelf restartSession]; };
    }
    [_settings show];
}

/* The Settings window's Open Controllers and Reset Controls. */
- (void)controls:(BOOL)open
{
    if (open) {
        [NESControllersWindow showWithSession:_session];
        return;
    }
    [NESControllersWindow refresh];
    [self showToast:@"Controls reset to defaults"];
}

- (void)restartSession
{
    if (_terminating) return;
    nessession_start_opts opts;
    nessession_settings_flush(_session);
    nessession_default_opts(_session, &opts);
    nessession_stop(_session);
    if (nessession_start(_session, &opts) != 0)
        [self alert:@"Could not start" text:@(nessession_last_error(_session))];
    [self updateTitle];
}

- (void)windowWillClose:(NSNotification *)note
{
    if (note.object != _logWindow) return;
    [_logTimer invalidate];
    _logTimer = nil;
}

/* ---- FujiNet console log ------------------------------------------------------- */

- (void)refreshLog:(NSTimer *)timer
{
    (void)timer;
    static char buf[128 * 1024];
    const int n = nessession_fujinet_copy_log(_session, buf, sizeof buf);
    NSScrollView *scroll = (NSScrollView *)_logView.enclosingScrollView;
    const BOOL atEnd = !scroll || (NSMaxY(scroll.contentView.documentVisibleRect) >=
                                   NSMaxY(((NSView *)scroll.documentView).frame) - 4.0);
    NSString *text = n > 0 ? [NSString stringWithUTF8String:buf] : nil;
    [_logView setString:(text ?: @"(no FujiNet output yet)")];
    if (atEnd) [_logView scrollRangeToVisible:NSMakeRange(_logView.string.length, 0)];
}

- (void)showFujiNetLog:(id)sender
{
    (void)sender;
    if (nessession_fujinet_external(_session)) {
        [self alert:@"FujiNet is external" text:@"Its console output is in the process that is running it."];
        return;
    }
    if (_logWindow) {
        [_logWindow makeKeyAndOrderFront:nil];
        if (!_logTimer)
            _logTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                                       selector:@selector(refreshLog:) userInfo:nil repeats:YES];
        return;
    }

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 36, 860, 564)];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = NO;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _logView = [[NSTextView alloc] initWithFrame:scroll.bounds];
    _logView.editable = NO;
    _logView.richText = NO;
    _logView.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    _logView.autoresizingMask = NSViewWidthSizable;
    scroll.documentView = _logView;

    _logWindow = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 860, 600)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _logWindow.title = @"FujiNet Console Log";
    _logWindow.releasedWhenClosed = NO;
    _logWindow.delegate = self;
    {
        /* the log over a strip with the Help button */
        NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 860, 600)];
        NSButton *help = NESHelpButton(@"fujilog");
        [help setFrameOrigin:NSMakePoint(10, 6)];
        help.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
        [box addSubview:scroll];
        [box addSubview:help];
        _logWindow.contentView = box;
    }
    NESSetHelpContext(_logWindow, @"fujilog");
    [_logWindow center];

    _logTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                               selector:@selector(refreshLog:) userInfo:nil repeats:YES];
    [self refreshLog:nil];
    [_logWindow makeKeyAndOrderFront:nil];
}

- (void)openWebUI:(id)sender
{
    (void)sender;
    if (nessession_fujinet_external(_session)) {
        [self alert:@"FujiNet is external" text:@"Use the web UI of that FujiNet instance."];
        return;
    }
    if (!nessession_fujinet_running(_session)) {
        [self alert:@"FujiNet is not running" text:nil];
        return;
    }
    [[NSWorkspace sharedWorkspace] openURL:
        [NSURL URLWithString:[NSString stringWithUTF8String:nessession_fujinet_webui_url(_session)]]];
}
@end
