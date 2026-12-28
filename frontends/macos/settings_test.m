/*
 * settings_test: every pane of the Settings window is laid out cleanly; what applies
 * at once does; an address that is not one keeps the window open; changes that
 * wait for the window restart once when it closes; and the controls still work
 * when it is opened again.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#import "SettingsWindow.h"
#import "settings/SettingsChecks.h"

#include <string.h>

static void test(BOOL window, NSString *config, NSString *data, NSString *folder)
{
    nessession_paths paths;
    memset(&paths, 0, sizeof paths);
    paths.config_dir = config.fileSystemRepresentation;
    paths.data_dir = data.fileSystemRepresentation;
    paths.fujinet_lib = "";
    nessession *session = nessession_new(&paths);
    check(session != NULL, @"a session");
    if (!session) return;

    __block int restarts = 0, displays = 0, opened = 0;
    NESSettingsWindow *settings = [[NESSettingsWindow alloc] initWithSession:session];
    settings.onRestart = ^{ restarts++; };
    settings.onDisplay = ^{ displays++; };
    settings.onControls = ^(BOOL open) { opened += open; };

    __block int machines = 0;
    settings.onMachine = ^{ machines++; };
    checkPanes(settings, window, folder, @"nes");
    if (window) {
        [settings showPane:@"Machine"];
        check(choose(settings.pane, @(nes_keyboard_name(NES_KBD_SUBOR))) && machines == 1 &&
              nessession_keyboard(session) == NES_KBD_SUBOR, @"the keyboard applies at once");

        [settings showPane:@"Display"];
        check(choose(settings.pane, @"Square pixels") && displays == 1 &&
              nessession_get_int(session, "aspect", 0) == 1, @"the aspect ratio applies at once");
        nessession_set_int(session, "smooth", 1);
        [settings refreshDisplay];
        check(toggle(settings.pane, @"Smooth scaling") && nessession_get_int(session, "smooth", 1) == 0,
              @"the pane followed the View menu");
        [settings.window close];
        check(restarts == 0, @"what applies at once restarts nothing");

        [settings showPane:@"FujiNet"];
        check(toggle(settings.pane, @"Use external FujiNet") && restarts == 0,
              @"nothing restarts while the window is open");
        [settings.window close];
        check(restarts == 1, @"closing restarts once");
        [settings showPane:@"Input"];
        check(toggle(settings.pane, @"Open Controllers") && opened == 1,
              @"the Input pane works after the window was closed");
        [settings.window close];
        check(restarts == 1, @"closing with nothing to apply restarts nothing");
    }
    nessession_free(session);
}

int main(int argc, const char *argv[])
{
    return settingsTestMain(argc, argv, test);
}
