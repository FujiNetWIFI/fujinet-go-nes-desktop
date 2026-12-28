/*
 * NESSettingsWindow -- the Settings window: Machine, Display, Audio, Input and FujiNet.
 * See SettingsWindow.m, and settings/ for what every machine shares.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#pragma once

#import "settings/SettingsPanes.h"

#include "nessession.h"

@interface NESSettingsWindow : FujiSettingsPanes
- (instancetype)initWithSession:(nessession *)session;

/* The keyboard on the expansion port changed. */
@property (nonatomic, copy) void (^onMachine)(void);
@end
