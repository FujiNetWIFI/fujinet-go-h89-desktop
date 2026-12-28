/*
 * H89SettingsWindow -- see SettingsWindow.h.
 *
 * The machine, its slots, drives and switches, the CP/NET host and the card's
 * delay are one h89_config, edited in a copy: the line under the panes says
 * whether that machine can be built, OK stores it and offers the power cycle
 * it needs, and Cancel or the close button drops it. The picture and the sound
 * apply at once, OK or not; audio and FujiNet on or off restart the session
 * when the window closes.
 *
 * Copyright (C) 2026 Thomas Cherryhomes
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#import "SettingsWindow.h"

#import "help/HelpWindow.h"
#import "settings/SettingsForm.h"
#import "settings/SettingsPanes.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "h89config.h"
#include "h89roms.h"

NSString *const H89ViewSettingsChangedNotification = @"H89ViewSettingsChanged";

#define SW501_FIELDS 8          /* a switch has eight */
#define FOOTER_W     550.0      /* the panes' width */

/* The panes, and what the environment and Help call them. */
static NSString *const kPages[][2] = {
    { @"Machine", @"machine" }, { @"Slots & Drives", @"slots" }, { @"Switches", @"switches" },
    { @"CP/NET", @"cpnet" }, { @"Display & Sound", @"display" }, { @"FujiNet", @"fujinet" },
};
#define PAGES (sizeof kPages / sizeof kPages[0])

static NSString *str(const char *text)
{
    return (text ? [NSString stringWithUTF8String:text] : nil) ?: @"";
}

static NSString *trimmed(NSTextField *field)
{
    return [field.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

/* One control, and what a new value of it does: a pop-up's item, a checkbox's
 * 0 or 1, a number. */
@interface H89Row : NSObject
@property (nonatomic, strong) NSControl *control;
@property (nonatomic, strong) NSControl *second;        /* a number's arrows */
@property (nonatomic, copy) void (^take)(int value);
@end
@implementation H89Row
@end

@implementation H89SettingsWindow {
    h89session *_session;
    void (^_done)(H89SettingsOutcome outcome);
    h89_config _cfg, _orig;
    H89SettingsOutcome _outcome;
    BOOL _hostChanged;
    NSMutableArray<H89Row *> *_rows;

    NSPopUpButton *_monitorList;
    NSMutableArray<NSNumber *> *_monitors;      /* ROMs, by the pop-up's items */
    NSGridRow *_romNote;
    NSMutableDictionary<NSNumber *, NSMutableArray<NSGridRow *> *> *_cardRows;
    NSMutableArray<NSPopUpButton *> *_switches; /* SW501's fields */
    NSMutableArray<NSGridRow *> *_switchRows;
    NSTextField *_folder;
    NSTextField *_address;
    NSGridRow *_webNote;
    NSTextField *_delay;
    NSStepper *_delayStepper;

    NSTextField *_status;
    NSButton *_ok;
}

+ (NSArray<NSString *> *)paneNames
{
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (size_t i = 0; i < PAGES; i++) [names addObject:kPages[i][0]];
    return names;
}

- (instancetype)initWithSession:(h89session *)session done:(void (^)(H89SettingsOutcome outcome))done
{
    self = [super init];
    if (!self) return nil;
    _session = session;
    _done = [done copy];
    return self;
}

- (void)setHelpContext:(NSString *)context
{
    for (size_t i = 0; i < PAGES; i++)
        if ([context isEqual:[@"prefs/" stringByAppendingString:kPages[i][0]]])
            context = [@"prefs/" stringByAppendingString:kPages[i][1]];
    H89SetHelpContext(self.window, context);
}

- (void)showOnPage:(NSString *)page
{
    const char *asked = getenv("H89_PREFS_PAGE");
    if (!page && !self.window.visible && asked) page = str(asked);
    for (size_t i = 0; i < PAGES; i++)
        if ([page isEqual:kPages[i][1]]) {
            [self showPane:kPages[i][0]];
            return;
        }
    [self show];
}

/* ---- rows ---------------------------------------------------------------- */

- (void)bind:(NSControl *)control take:(void (^)(int value))take
{
    H89Row *row = [[H89Row alloc] init];
    row.control = control;
    row.take = take;
    [_rows addObject:row];
}

- (void)rowChanged:(NSControl *)sender
{
    for (H89Row *row in _rows) {
        if (row.control != sender && row.second != sender) continue;
        int value = sender.intValue;
        if ([sender isKindOfClass:[NSPopUpButton class]])
            value = (int)((NSPopUpButton *)sender).indexOfSelectedItem;
        else if ([sender isKindOfClass:[NSButton class]])
            value = ((NSButton *)sender).state == NSControlStateValueOn;
        if (value < 0 && [sender isKindOfClass:[NSPopUpButton class]]) return;
        if (row.second) row.control.intValue = row.second.intValue = value;
        row.take(value);
        break;
    }
    [self changed];
}

/* One of the configuration's choices: its value is the item's place, or
 * values' there. */
- (NSGridRow *)choice:(NSString *)label names:(NSArray<NSString *> *)names field:(int *)field
               values:(const int *)values into:(FujiSettingsForm *)form
{
    NSInteger selected = values ? 0 : *field;
    for (int i = 0; values && i < (int)names.count; i++)
        if (values[i] == *field) selected = i;
    NSPopUpButton *popup = FujiSettingsPopUp(names, selected, self, @selector(rowChanged:));
    [self bind:popup take:^(int value) { *field = values ? values[value] : value; }];
    return [form addLabel:label control:popup];
}

- (NSButton *)box:(NSString *)title on:(BOOL)checked take:(void (^)(int value))take
             into:(FujiSettingsForm *)form
{
    NSButton *box = FujiSettingsCheckBox(title, checked, self, @selector(rowChanged:));
    [self bind:box take:take];
    [form addLabel:nil control:box];
    return box;
}

- (void)bit:(NSString *)title byte:(uint8_t *)byte mask:(uint8_t)mask into:(FujiSettingsForm *)form
{
    [self box:title on:(*byte & mask) != 0 take:^(int value) {
        *byte = (uint8_t)(value ? *byte | mask : *byte & ~mask);
    } into:form];
}

- (NSTextField *)number:(NSString *)label field:(int *)field max:(int)max into:(FujiSettingsForm *)form
{
    NSTextField *number;
    NSStepper *stepper;
    [form addLabel:label control:FujiSettingsNumber(0, self, @selector(rowChanged:), &number, &stepper)];
    stepper.maxValue = max;
    number.intValue = stepper.intValue = *field;
    [self bind:number take:^(int value) { *field = value; }];
    _rows.lastObject.second = stepper;
    return number;
}

/* A setting of the app's, not of the configuration: stored as it is changed.
 * A view setting is applied then; a host one restarts the session later. */
- (void)store:(const char *)key value:(int)value fallback:(int)def view:(BOOL)view host:(BOOL)host
{
    if (h89session_get_int(_session, key, def) == value) return;
    h89session_set_int(_session, key, value);
    if (host) _hostChanged = YES;
    if (!view) return;
    h89session_apply_view(_session);
    [NSNotificationCenter.defaultCenter postNotificationName:H89ViewSettingsChangedNotification object:self];
}

- (void)setting:(NSString *)title key:(const char *)key fallback:(int)def view:(BOOL)view host:(BOOL)host
           into:(FujiSettingsForm *)form
{
    __weak H89SettingsWindow *weakSelf = self;
    [self box:title on:h89session_get_int(_session, key, def) != 0 take:^(int value) {
        [weakSelf store:key value:value fallback:def view:view host:host];
    } into:form];
}

- (void)viewChoice:(NSString *)label names:(NSArray<NSString *> *)names key:(const char *)key
              into:(FujiSettingsForm *)form
{
    __weak H89SettingsWindow *weakSelf = self;
    NSPopUpButton *popup = FujiSettingsPopUp(names, h89session_get_int(_session, key, 0), self,
                                             @selector(rowChanged:));
    [self bind:popup take:^(int value) {
        [weakSelf store:key value:value fallback:0 view:YES host:NO];
    }];
    [form addLabel:label control:popup];
}

/* ---- the configuration as a whole ---------------------------------------- */

- (BOOL)hasCard:(int)card
{
    for (int i = 0; i < H89_SLOTS; i++)
        if (_cfg.slot[i] == card) return YES;
    return NO;
}

/* Something was changed: whether the machine can be built, and the rows that
 * depend on others. */
- (void)changed
{
    char why[256] = "";
    const BOOL good = h89_config_validate(&_cfg, why, sizeof why) != 0;
    _ok.enabled = good;
    _status.textColor = good ? NSColor.secondaryLabelColor : NSColor.systemRedColor;
    _status.stringValue = !good
        ? [@"This machine cannot be built: " stringByAppendingString:str(why)]
        : memcmp(&_cfg, &_orig, sizeof _cfg) == 0
            ? @"The configuration is as it is now."
            : @"The configuration is changed: OK applies it with a power cycle.";
    for (NSNumber *card in _cardRows) {
        const BOOL fitted = [self hasCard:card.intValue];
        for (NSGridRow *row in _cardRows[card]) row.hidden = !fitted;
    }
    _delay.enabled = _delayStepper.enabled = [self hasCard:H89_CARD_FUJINET];
    [self refreshSwitches];
    [self fitWindow];
}

/* SW501's fields are the monitor's. Set from the slots, the device fields show
 * what the slots make them and cannot be changed. */
- (void)refreshSwitches
{
    const char *monitor = _cfg.monitor;
    const uint8_t set = h89_config_effective_sw501(&_cfg);
    const uint8_t fixed = _cfg.sw501_auto ? h89_sw501_auto_mask(monitor) : 0;
    const int count = h89_sw501_field_count(monitor);
    for (int i = 0; i < (int)_switches.count; i++) {
        NSPopUpButton *popup = _switches[(NSUInteger)i];
        _switchRows[(NSUInteger)i].hidden = i >= count;
        if (i >= count) continue;
        const uint8_t mask = h89_sw501_field_mask(monitor, i);
        /* "Disk I/O #2 (174Q)": the label's column is narrow */
        [FujiSettingsForm setLabel:_switchRows[(NSUInteger)i]
                              text:[str(h89_sw501_field_name(monitor, i))
                                       stringByReplacingOccurrencesOfString:@"(port " withString:@"("]];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSInteger selected = -1;
        for (int o = 0; o < h89_sw501_option_count(monitor, i); o++) {
            [names addObject:str(h89_sw501_option_name(monitor, i, o))];
            if ((uint8_t)(set & mask) == h89_sw501_option_value(monitor, i, o)) selected = o;
        }
        if (![popup.itemTitles isEqual:names]) {        /* another monitor's */
            [popup removeAllItems];
            for (NSString *name in names)               /* the menu keeps two of the same name */
                [popup.menu addItemWithTitle:name action:nil keyEquivalent:@""];
        }
        [popup selectItemAtIndex:selected];
        popup.enabled = (mask & fixed) == 0;
    }
}

- (void)setSwitch:(int)field option:(int)option
{
    const uint8_t mask = h89_sw501_field_mask(_cfg.monitor, field);
    _cfg.sw501 = (uint8_t)((_cfg.sw501 & (uint8_t)~mask) |
                           h89_sw501_option_value(_cfg.monitor, field, option));
}

- (void)panesBuilt
{
    [self refreshRoms];
    [self refreshWebUI];
    [self changed];
}

- (void)tick { [self refreshWebUI]; }

/* ---- Machine ------------------------------------------------------------- */

- (void)refreshRoms
{
    int found[16];
    const int count = h89session_monitors(_session, found, 15);
    NSInteger selected = -1;
    [_monitorList removeAllItems];
    _monitors = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        const h89_rom_info *rom = h89_rom_at(found[i]);
        [_monitorList.menu addItemWithTitle:rom ? str(rom->desc) : @"?" action:nil keyEquivalent:@""];
        [_monitors addObject:@(found[i])];
        if (rom && strcmp(rom->file, _cfg.monitor) == 0) selected = i;
    }
    if (selected < 0 && _cfg.monitor[0]) {
        const int place = h89_rom_find_file(_cfg.monitor);
        const h89_rom_info *rom = place >= 0 ? h89_rom_at(place) : NULL;
        [_monitorList.menu addItemWithTitle:[str(rom ? rom->name : _cfg.monitor)
                                                stringByAppendingString:@" (not imported)"]
                                     action:nil keyEquivalent:@""];
        [_monitors addObject:@(place)];
        selected = (NSInteger)_monitors.count - 1;
    }
    [_monitorList selectItemAtIndex:selected];

    char what[512] = "";
    [FujiSettingsForm setNote:_romNote text:h89session_missing_roms(_session, what, sizeof what) > 0
        ? [@"Still needed: " stringByAppendingString:str(what)]
        : @"Everything this machine needs is imported."];
}

- (void)setMonitor:(int)item
{
    const int place = item < (int)_monitors.count ? _monitors[(NSUInteger)item].intValue : -1;
    if (place >= 0) snprintf(_cfg.monitor, sizeof _cfg.monitor, "%s", h89_rom_at(place)->file);
}

- (void)buildMachine:(FujiSettingsForm *)form
{
    static const int speeds[] = { 0, 2, 3, 4, 6, 8, 10, 16, 20, 40 };
    __weak H89SettingsWindow *weakSelf = self;
    [self choice:@"Model" names:FujiSettingsNames(h89_model_name) field:&_cfg.model values:NULL into:form];
    [self choice:@"Memory" names:FujiSettingsNames(h89_memory_name) field:&_cfg.memory values:NULL into:form];
    [self choice:@"Memory slot P503" names:FujiSettingsNames(h89_p503_name) field:&_cfg.p503 values:NULL into:form];
    [self choice:@"Speed-up" names:@[ @"None (2.048 MHz)", @"2x", @"3x", @"4x", @"6x", @"8x", @"10x",
                                      @"16x", @"20x", @"40x" ]
           field:&_cfg.speedup values:speeds into:form];
    [form beginGroup];
    _monitorList = FujiSettingsPopUp(@[], 0, self, @selector(rowChanged:));
    [self bind:_monitorList take:^(int item) { [weakSelf setMonitor:item]; }];
    [form addLabel:@"Monitor ROM" control:_monitorList];
    [form addButtons:@[ [NSButton buttonWithTitle:@"Import ROMs\u2026" target:self
                                           action:@selector(importRoms:)] ]];
    [form addNote:@"From MAME's h89.zip and heath_tlb.zip, or loose ROM images."];
    _romNote = [form addNote:@""];
}

- (void)importRoms:(id)sender
{
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.message = @"MAME's h89.zip and heath_tlb.zip, or loose ROM images";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        NSMutableArray<NSString *> *log = [NSMutableArray array];
        int total = 0;
        for (NSURL *url in panel.URLs) {
            char text[1024] = "";
            const int count = h89session_import_roms(self->_session, url.fileSystemRepresentation,
                                                     text, sizeof text);
            if (count > 0) total += count;
            [log addObject:str(text)];
        }
        [self refreshRoms];
        [self changed];
        /* once the panel's sheet is gone */
        dispatch_async(dispatch_get_main_queue(), ^{
            [self say:total > 0 ? @"ROMs Imported" : @"Nothing Imported"
                 text:[log componentsJoinedByString:@"\n\n"] warn:total <= 0];
        });
    }];
}

- (void)say:(NSString *)title text:(NSString *)text warn:(BOOL)warn
{
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = text;
    alert.alertStyle = warn ? NSAlertStyleWarning : NSAlertStyleInformational;
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

/* ---- Slots & Drives ------------------------------------------------------ */

- (void)buildSlots:(FujiSettingsForm *)form
{
    static const int ports[] = { 0x78, 0x7c }, interrupts[] = { 0, 3, 4, 5 };
    NSArray<NSString *> *floppies = FujiSettingsNames(h89_fdd_name);
    for (int i = 0; i < H89_SLOTS; i++)
        [self choice:[NSString stringWithFormat:@"Slot P%d", 504 + i] names:FujiSettingsNames(h89_card_name)
               field:&_cfg.slot[i] values:NULL into:form];
    [form addNote:@"A card's drives are listed when it is in a slot."];

    NSMutableArray<NSGridRow *> *rows = [NSMutableArray array];
    _cardRows[@(H89_CARD_H17)] = rows;
    [rows addObject:[form addHeading:@"H-88-1 drives"]];
    for (int i = 0; i < H89_H17_DRIVES; i++)
        [rows addObject:[self choice:[NSString stringWithFormat:@"Drive %d", i + 1]
                               names:FujiSettingsNames(h89_h17_drive_name) field:&_cfg.h17_drive[i]
                              values:NULL into:form]];

    _cardRows[@(H89_CARD_H37)] = rows = [NSMutableArray array];
    [rows addObject:[form addHeading:@"Z-89-37 drives"]];
    for (int i = 0; i < H89_H37_DRIVES; i++)
        [rows addObject:[self choice:[NSString stringWithFormat:@"Drive %d", i + 1] names:floppies
                               field:&_cfg.h37_drive[i] values:NULL into:form]];

    _cardRows[@(H89_CARD_MMS77316)] = rows = [NSMutableArray array];
    [rows addObject:[form addHeading:@"MMS 77316 drives"]];
    for (int i = 0; i < H89_MMS316_DRIVES; i++)
        [rows addObject:[self choice:[NSString stringWithFormat:@"Unit %d (%@)", i + 1, i < 4 ? @"8\"" : @"5\""]
                               names:floppies field:&_cfg.mms316_drive[i] values:NULL into:form]];

    _cardRows[@(H89_CARD_MMS77320)] = rows = [NSMutableArray array];
    [rows addObject:[form addHeading:@"MMS 77320 SASI"]];
    [rows addObject:[self choice:@"Port" names:@[ @"170Q (0x78, JP1A)", @"174Q (0x7C, JP1B)" ]
                           field:&_cfg.mms320_port values:ports into:form]];
    [rows addObject:[self choice:@"Interrupt" names:@[ @"None", @"INT 3 (JP2A)", @"INT 4 (JP2B)", @"INT 5 (JP2C)" ]
                           field:&_cfg.mms320_intr values:interrupts into:form]];
    for (int i = 0; i < H89_MMS320_DRIVES; i++)
        [rows addObject:[self choice:[NSString stringWithFormat:@"Unit %d", i]
                               names:FujiSettingsNames(h89_sasi_name) field:&_cfg.mms320_drive[i]
                              values:NULL into:form]];
}

/* ---- Switches ------------------------------------------------------------ */

- (void)buildSwitches:(FujiSettingsForm *)form
{
    static const struct { const char *name; uint8_t mask; } line[] = {
        { "Parity", 0x10 }, { "Even parity", 0x20 }, { "Stick parity", 0x40 }, { "Full duplex", 0x80 },
    }, terminal[] = {
        { "Block cursor", 0x01 }, { "No key click", 0x02 }, { "Wrap at the end of a line", 0x04 },
        { "Line feed on carriage return", 0x08 }, { "Carriage return on line feed", 0x10 },
        { "ANSI mode at power-up", 0x20 }, { "Keypad shifted", 0x40 }, { "50 Hz refresh", 0x80 },
    };
    __weak H89SettingsWindow *weakSelf = self;
    int *automatic = &_cfg.sw501_auto;
    uint8_t *sw401 = &_cfg.sw401;

    [form addHeading:@"SW501 (CPU board)"];
    [self box:@"Set the device switches from the slots" on:_cfg.sw501_auto != 0
         take:^(int value) { *automatic = value; } into:form];
    [form addNote:@"The monitor reads SW501 at power-up."];
    _switches = [NSMutableArray array];
    _switchRows = [NSMutableArray array];
    for (int i = 0; i < SW501_FIELDS; i++) {
        NSPopUpButton *popup = FujiSettingsPopUp(@[], 0, self, @selector(rowChanged:));
        [self bind:popup take:^(int option) { [weakSelf setSwitch:i option:option]; }];
        [_switches addObject:popup];
        [_switchRows addObject:[form addLabel:@"" control:popup]];
    }

    [form addHeading:@"SW401 (H19: the line)"];
    const int code = _cfg.sw401 & 0x0f;
    NSPopUpButton *baud = FujiSettingsPopUp(@[ @"110", @"150", @"300", @"600", @"1200", @"1800", @"2000",
        @"2400", @"3600", @"4800", @"7200", @"9600", @"19200" ],
        code >= 1 && code <= 13 ? code - 1 : 11, self, @selector(rowChanged:));
    [self bind:baud take:^(int item) { *sw401 = (uint8_t)((*sw401 & 0xf0) | (item + 1)); }];
    [form addLabel:@"Baud rate" control:baud];
    for (size_t i = 0; i < sizeof line / sizeof line[0]; i++)
        [self bit:str(line[i].name) byte:sw401 mask:line[i].mask into:form];

    [form addHeading:@"SW402 (H19: the terminal)"];
    for (size_t i = 0; i < sizeof terminal / sizeof terminal[0]; i++)
        [self bit:str(terminal[i].name) byte:&_cfg.sw402 mask:terminal[i].mask into:form];
}

/* ---- CP/NET -------------------------------------------------------------- */

- (void)buildCpnet:(FujiSettingsForm *)form
{
    int *enabled = &_cfg.cpnet_enabled;
    [self box:@"CP/NET device" on:_cfg.cpnet_enabled != 0 take:^(int value) { *enabled = value; } into:form];
    [form addNote:@"A folder of this Mac's served to CP/NET as its drives: a, b, \u2026 are folders inside it."];
    [form beginGroup];
    [self number:@"Port" field:&_cfg.cpnet_port max:0xfe into:form];
    [self number:@"Client ID" field:&_cfg.cpnet_clientid max:0xfe into:form];
    _folder = [form addFile:@"Host folder" buttons:@[
        [NSButton buttonWithTitle:@"Choose\u2026" target:self action:@selector(chooseFolder:)] ]];
    [self refreshFolder];
}

- (void)refreshFolder
{
    _folder.stringValue = _cfg.cpnet_root[0] ? str(_cfg.cpnet_root) : @"(the default)";
    _folder.toolTip = _folder.stringValue;
}

- (void)chooseFolder:(id)sender
{
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.canCreateDirectories = YES;
    panel.message = @"The CP/NET Host Folder";
    panel.prompt = @"Choose";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URL) return;
        snprintf(self->_cfg.cpnet_root, sizeof self->_cfg.cpnet_root, "%s",
                 panel.URL.fileSystemRepresentation);
        [self refreshFolder];
        [self changed];
    }];
}

/* ---- Display & Sound ----------------------------------------------------- */

- (void)volumeChanged:(NSSlider *)sender { h89session_set_volume(_session, sender.intValue); }

- (void)buildDisplay:(FujiSettingsForm *)form
{
    [form addHeading:@"Display"];
    [self viewChoice:@"Phosphor" names:@[ @"White (P4)", @"Green (P1)", @"Amber (P3)" ] key:"view.phosphor" into:form];
    [self viewChoice:@"Aspect ratio" names:@[ @"The tube's 4:3", @"Square pixels" ] key:"view.aspect" into:form];
    [self setting:@"Scanlines" key:"view.scanlines" fallback:0 view:YES host:NO into:form];
    [self setting:@"Blinking cursor" key:"view.cursor_blink" fallback:1 view:YES host:NO into:form];
    [self setting:@"Smooth scaling" key:"view.smooth" fallback:1 view:YES host:NO into:form];
    [form addHeading:@"Sound"];
    [form addLabel:@"Volume" control:FujiSettingsSlider(h89session_get_int(_session, "sound.volume", 70),
                                                        self, @selector(volumeChanged:))];
    [self setting:@"Bell" key:"sound.bell" fallback:1 view:NO host:NO into:form];
    [self setting:@"Key click" key:"sound.click" fallback:1 view:NO host:NO into:form];
    [form addNote:@"Unless SW402 or ESC x2 turns it off."];
    [self setting:@"Visual bell" key:"sound.visual_bell" fallback:0 view:NO host:NO into:form];
    [form addNote:@"Flashes the screen. All of these apply at once."];
    [form beginGroup];
    [self setting:@"Enable audio" key:"enable_audio" fallback:1 view:NO host:YES into:form];
    [form addNote:@"Restarts the session when this window closes."];
}

/* ---- FujiNet ------------------------------------------------------------- */

- (void)buildFujiNet:(FujiSettingsForm *)form
{
    __weak H89SettingsWindow *weakSelf = self;
    const BOOL external = h89session_get_int(_session, "fujinet_external", 0) != 0;
    [self setting:@"Enable FujiNet" key:"enable_fujinet" fallback:1 view:NO host:YES into:form];
    [form beginGroup];
    _address = FujiSettingsField(str(h89session_get_str(_session, "fujinet_external_addr", "")),
                                 @"127.0.0.1:11512", nil, NULL);
    _address.enabled = external;
    NSTextField *address = _address;
    [self box:@"Use external FujiNet" on:external take:^(int value) {
        [weakSelf store:"fujinet_external" value:value fallback:0 view:NO host:YES];
        address.enabled = value != 0;
    } into:form];
    [form addNote:@"Skips the built-in FujiNet and uses another one."];
    [form addLabel:@"Address:port" control:_address];
    [form addNote:@"Where the other FujiNet listens: its [BOIP] port."];
    [form beginGroup];
    [form addNote:@"These restart the session when this window closes."];
    [form beginGroup];
    [form addLabel:@"Web UI" control:[NSButton buttonWithTitle:@"Open" target:self
                                                        action:@selector(openWebUI:)]];
    _webNote = [form addNote:@""];
    [form beginGroup];
    _delay = [self number:@"Handshake delay" field:&_cfg.fujinet_ack_delay max:100000 into:form];
    _delayStepper = (NSStepper *)_rows.lastObject.second;
    [form addNote:@"The card's, in cycles: how long the ESP32 takes to acknowledge a byte."];
}

- (void)refreshWebUI
{
    if (!_webNote) return;
    [FujiSettingsForm setNote:_webNote text:
        h89session_fujinet_external(_session) ? @"The FujiNet is external."
        : h89session_fujinet_running(_session) ? str(h89session_fujinet_webui_url(_session))
        : @"The FujiNet is not running."];
}

- (void)openWebUI:(id)sender
{
    (void)sender;
    if (!h89session_fujinet_running(_session)) return;
    NSURL *url = [NSURL URLWithString:str(h89session_fujinet_webui_url(_session))];
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

/* ---- the panes and what is under them ------------------------------------ */

- (NSView *)buildPane:(NSString *)name
{
    if ([name isEqual:kPages[0][0]]) {          /* the window opens: from the session again */
        h89session_get_config(_session, &_cfg);
        _orig = _cfg;
        _outcome = H89SettingsNothing;
        _hostChanged = NO;
        _rows = [NSMutableArray array];
        _cardRows = [NSMutableDictionary dictionary];
    }
    FujiSettingsForm *form = [[FujiSettingsForm alloc] initWithHelpButton:H89HelpButton(nil)];
    if ([name isEqual:@"Machine"]) [self buildMachine:form];
    else if ([name isEqual:@"Slots & Drives"]) [self buildSlots:form];
    else if ([name isEqual:@"Switches"]) [self buildSwitches:form];
    else if ([name isEqual:@"CP/NET"]) [self buildCpnet:form];
    else if ([name isEqual:@"Display & Sound"]) [self buildDisplay:form];
    else [self buildFujiNet:form];
    return form;
}

- (NSView *)buildFooter
{
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.selectable = NO;
    _status.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _status.preferredMaxLayoutWidth = FOOTER_W - 40.0;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelPressed:)];
    cancel.keyEquivalent = @"\033";
    _ok = [NSButton buttonWithTitle:@"OK" target:self action:@selector(okPressed:)];
    _ok.keyEquivalent = @"\r";
    NSBox *rule = [[NSBox alloc] initWithFrame:NSZeroRect];
    rule.boxType = NSBoxSeparator;

    NSView *footer = [[NSView alloc] initWithFrame:NSZeroRect];
    for (NSView *view in @[ rule, _status, cancel, _ok ]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [footer addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [rule.topAnchor constraintEqualToAnchor:footer.topAnchor],
        [rule.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
        [rule.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
        [_status.topAnchor constraintEqualToAnchor:rule.bottomAnchor constant:12.0],
        [_status.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:20.0],
        [_status.widthAnchor constraintEqualToConstant:FOOTER_W - 40.0],
        [_ok.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:12.0],
        [_ok.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-20.0],
        [_ok.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-20.0],
        [_ok.widthAnchor constraintEqualToAnchor:cancel.widthAnchor],
        [cancel.trailingAnchor constraintEqualToAnchor:_ok.leadingAnchor constant:-8.0],
        [cancel.firstBaselineAnchor constraintEqualToAnchor:_ok.firstBaselineAnchor],
    ]];
    return footer;
}

/* ---- closing ------------------------------------------------------------- */

- (void)cancelPressed:(id)sender
{
    (void)sender;
    [self.window close];
}

- (void)okPressed:(id)sender
{
    (void)sender;
    [self.window makeFirstResponder:nil];       /* commit a field edit */
    char why[256] = "", host[64];
    int port;
    if (!h89_config_validate(&_cfg, why, sizeof why)) {
        [self say:@"This Machine Cannot Be Built" text:str(why) warn:YES];
        return;
    }
    NSString *address = trimmed(_address);
    if (_address.enabled && h89session_parse_hostport(address.UTF8String, host, sizeof host, &port) != 0) {
        [self say:@"That is not an address:port" text:@"Example: 127.0.0.1:11512" warn:YES];
        return;
    }
    if (![address isEqual:str(h89session_get_str(_session, "fujinet_external_addr", ""))]) {
        h89session_set_str(_session, "fujinet_external_addr", address.UTF8String);
        _hostChanged = YES;
    }
    if (memcmp(&_cfg, &_orig, sizeof _cfg) != 0) [self commit];
    [self.window close];
}

/* The new configuration goes to the session, which may want a power cycle. */
- (void)commit
{
    const BOOL running = h89session_is_running(_session) != 0;
    const BOOL needs = running && h89session_config_needs_power_cycle(_session, &_cfg);
    h89session_set_config(_session, &_cfg);
    if (!running) {
        _outcome = H89SettingsPowerCycle;       /* the app starts it */
    } else if (needs) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Power Cycle the H89?";
        alert.informativeText = @"The new configuration takes effect when the H89 is switched off and on. "
                                @"The disks are written back first, and go back in their drives.";
        [alert addButtonWithTitle:@"Power Cycle"];
        [alert addButtonWithTitle:@"Not Now"];
        if ([alert runModal] == NSAlertFirstButtonReturn) _outcome = H89SettingsPowerCycle;
    }
}

/* OK, Cancel or the close button. */
- (void)closed
{
    h89session_settings_flush(_session);
    /* a restart builds the new configuration too */
    const H89SettingsOutcome outcome = _hostChanged ? H89SettingsRestart : _outcome;
    _hostChanged = NO;
    _outcome = H89SettingsNothing;
    if (_done) _done(outcome);
}
@end
