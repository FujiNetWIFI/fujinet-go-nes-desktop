/*
 * NESSettingsWindow -- see SettingsWindow.h.
 *
 * Same keys and defaults as the other frontends' Preferences, so a machine
 * configured in one comes up the same in another. The controllers, the keyboard,
 * the analog stick, the region (at the next power cycle), the picture and the
 * volume apply at once; audio, gamepads and FujiNet on or off restart the
 * session when the window closes.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#import "SettingsWindow.h"

#import "help/HelpWindow.h"

FUJI_SETTINGS_STORE(store, nessession);
FUJI_SETTINGS_PADS(pads, nessession);

@implementation NESSettingsWindow {
    nessession *_session;
}

+ (NSArray<NSString *> *)paneNames
{
    return @[ @"Machine", @"Display", @"Audio", @"Input", @"FujiNet" ];
}

- (instancetype)initWithSession:(nessession *)session
{
    self = [super initWithSession:session store:&store pads:&pads];
    if (!self) return nil;
    _session = session;
    self.holdsBadAddress = YES;
    return self;
}

- (NSButton *)helpButton { return NESHelpButton(nil); }
- (void)setHelpContext:(NSString *)context { NESSetHelpContext(self.window, context); }
- (void)resetBindings { nessession_bindings_reset(_session); }

- (void)set:(NSString *)key value:(int)value
{
    if ([key isEqual:@"region"]) {
        nessession_set_region(_session, value);
    } else if ([key isEqual:@"port0_type"] || [key isEqual:@"port1_type"]) {
        nessession_set_port_type(_session, [key isEqual:@"port1_type"], value);
        if (self.onInput) self.onInput();
    } else if ([key isEqual:@"keyboard"]) {
        nessession_set_keyboard(_session, value);
        if (_onMachine) _onMachine();
    } else if ([key isEqual:@"analog_joystick"]) {
        nessession_set_analog(_session, value);
    } else if ([key isEqual:@"volume"]) {
        nessession_set_volume(_session, value);
    } else {
        [super set:key value:value];
    }
}

- (NSView *)buildMachinePane
{
    FujiSettingsForm *form = [self form];
    [form addLabel:@"Region" control:[self popUp:FujiSettingsNames(nes_region_name) key:@"region"
                                        fallback:NES_REGION_AUTO]];
    [form addNote:@"Takes effect at the next power cycle."];
    [form beginGroup];
    [form addLabel:@"Expansion port" control:[self popUp:FujiSettingsNames(nes_keyboard_name)
                                                     key:@"keyboard" fallback:NES_KBD_NONE]];
    [form addNote:@"A keyboard on the Famicom's expansion port. Applies at once."];
    return form;
}

- (NSView *)buildDisplayPane
{
    FujiSettingsForm *form = [self form];
    [self addAspects:@[ @"4:3 TV (8:7 pixels)", @"Square pixels" ] key:@"aspect" smooth:@"smooth"
                  into:form];
    [form addNote:@"These apply at once. They are in the View menu too."];
    return form;
}

- (NSView *)buildInputPane
{
    FujiSettingsForm *form = [self form];
    NSArray<NSString *> *types = FujiSettingsNames(nes_ctrl_type_name);
    [form addLabel:@"Player 1" control:[self popUp:types key:@"port0_type" fallback:NES_CTRL_STANDARD]];
    [form addLabel:@"Player 2" control:[self popUp:types key:@"port1_type" fallback:NES_CTRL_STANDARD]];
    [form beginGroup];
    [self addPads:@[ @"Automatic", @"Player 1", @"Player 2" ] label:@"Plays as" into:form];
    [form addLabel:nil control:[self box:@"Left stick drives the D-pad" key:@"analog_joystick"
                                fallback:1]];
    [form addNote:@"These apply at once."];
    [form beginGroup];
    [form addLabel:nil control:[self box:@"Enable gamepads" key:@"enable_gamepad" fallback:1]];
    [form addNote:@"Restarts the session when this window closes."];
    [form beginGroup];
    [self addControlsInto:form];
    return form;
}

- (NSView *)buildPane:(NSString *)name
{
    if ([name isEqual:@"Machine"]) return [self buildMachinePane];
    if ([name isEqual:@"Display"]) return [self buildDisplayPane];
    if ([name isEqual:@"Audio"]) return [self audioPaneWithVolume:YES];
    if ([name isEqual:@"Input"]) return [self buildInputPane];
    return [self fujiNetPane:@"127.0.0.1:11506"];
}
@end
