/*
 * settings_test: every pane of the Settings window is laid out cleanly, with every
 * card's drives too; a picture setting applies at once; Cancel drops the
 * machine's changes and OK keeps them; a machine that cannot be built cannot be
 * accepted; and the controls still work when the window is opened again.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#import "SettingsWindow.h"
#import "settings/SettingsChecks.h"

#include <string.h>

#include "h89config.h"

static void test(BOOL window, NSString *config, NSString *data, NSString *folder)
{
    h89session_paths paths;
    memset(&paths, 0, sizeof paths);
    paths.config_dir = config.fileSystemRepresentation;
    paths.data_dir = data.fileSystemRepresentation;
    paths.fujinet_lib = "";
    h89session *session = h89session_new(&paths);
    check(session != NULL, @"a session");
    if (!session) return;

    __block int closes = 0;
    __block H89SettingsOutcome last = H89SettingsNothing;
    H89SettingsWindow *settings = [[H89SettingsWindow alloc] initWithSession:session
        done:^(H89SettingsOutcome outcome) { closes++; last = outcome; }];
    checkPanes(settings, window, folder, @"h89");
    if (window) {
        [settings.window close];
        check(closes == 1 && last == H89SettingsNothing, @"closed, with nothing to apply");

        [settings showPane:@"Display & Sound"];
        check(choose(settings.pane, @"Amber (P3)") && h89session_get_int(session, "view.phosphor", 0) == 2,
              @"the phosphor applies at once");

        h89_config cfg;
        [settings showPane:@"Machine"];
        check(choose(settings.pane, @"16K") && toggle(settings.footer, @"Cancel") && closes == 2 &&
              last == H89SettingsNothing, @"Cancel closes the window");
        h89session_get_config(session, &cfg);
        check(cfg.memory != 0, @"and drops the change");

        [settings showOnPage:@"switches"];
        check([settings.shownPane isEqual:@"Switches"], @"a page by its key");
        check(toggle(settings.pane, @"Even parity"), @"a switch");
        h89session_get_config(session, &cfg);
        const uint8_t before = cfg.sw401;
        /* no ROMs here, so the machine cannot be built: OK must not take it */
        const BOOL good = h89_config_validate(&cfg, NULL, 0) != 0;
        check(toggle(settings.footer, @"OK") == good, @"OK is there when the machine can be built");
        h89session_get_config(session, &cfg);
        check((cfg.sw401 != before) == good, @"and keeps the change");
        if (settings.window.visible) [settings.window close];
        check(closes == 3 && last == (good ? H89SettingsPowerCycle : H89SettingsNothing),
              @"the app is told to start it");

        [settings showPane:@"FujiNet"];
        check(toggle(settings.pane, @"Enable FujiNet"), @"the panes work after the window was closed");
        [settings.window close];
        check(closes == 4 && last == H89SettingsRestart, @"FujiNet on or off restarts the session");
    }
    h89session_free(session);
}

int main(int argc, const char *argv[])
{
    return settingsTestMain(argc, argv, test);
}
