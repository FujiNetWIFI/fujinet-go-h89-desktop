/*
 * H89SettingsWindow -- the Settings window: Machine, Slots & Drives, Switches,
 * CP/NET, Display & Sound and FujiNet. A toolbar picks the pane, and the window
 * is as tall as it. OK and Cancel are under every pane: the machine's
 * configuration is edited as a whole and applied by a power cycle.
 * SettingsWindow.m says when the rest applies.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#pragma once

#import "settings/SettingsShell.h"

#include "h89session.h"

/* Posted (main thread) when a view setting changes live: phosphor,
 * scanlines, cursor blink, aspect, smoothing. */
extern NSString *const H89ViewSettingsChangedNotification;

typedef NS_ENUM(NSInteger, H89SettingsOutcome) {
    H89SettingsNothing = 0,     /* cancelled, or nothing the machine needs */
    H89SettingsPowerCycle,      /* a new configuration: power cycle onto it */
    H89SettingsRestart,         /* FujiNet or audio switched: restart the session */
};

@interface H89SettingsWindow : FujiSettingsShell
/* done runs on the main thread when the window closes. */
- (instancetype)initWithSession:(h89session *)session
                           done:(void (^)(H89SettingsOutcome outcome))done;
/* page: "machine", "slots", "switches", "cpnet", "display", "fujinet", or
 * nil for the one last shown. */
- (void)showOnPage:(NSString *)page;
@end
