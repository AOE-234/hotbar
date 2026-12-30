// The same as in core/src/lib.rs; core/tests/shared.rs compares them at every build.
#pragma once
#include <stdbool.h>
#include <stdint.h>
typedef struct { uint32_t id; bool builtin; bool adjustable; float brightness; float nits; } DCDisplay;
typedef struct {
    DCDisplay displays[8]; uint32_t count;
    bool only_external; bool mac_screen_off; bool has_external; bool monitor_off;
    bool volume_ready; bool muted; float volume; float quietest; float loudest; bool loudest_ready; char note[128];
} DCState;
/// What a callback is about.
static const uint32_t DC_BRIGHTNESS = 1;
static const uint32_t DC_VOLUME = 2;
static const uint32_t DC_CHANGED = 3;
typedef void (*DCCallback)(uint32_t kind, uint32_t display, float value, float nits);
void dc_start(const char *folder, DCCallback callback);
void dc_stop(void);
DCState dc_state(void);
void dc_displays_changed(void);
void dc_woke(void);
void dc_set_only_external(bool on);
void dc_set_brightness(uint32_t display, float value);
void dc_monitor_power(bool on);
void dc_set_volume(float value);
void dc_set_quietest(float value);
void dc_set_loudest(float value);
void dc_toggle_mute(void);
void dc_take_over(bool on);
/// May sound go to a monitor now? Not while one that was left loud still has to be turned down.
bool dc_sound_calm(void);
bool dc_sound_allowed(void);
bool dc_brightness_key(uint32_t display, float by);
bool dc_volume_key(float by);
void dc_guard(int32_t parent, uint32_t mac);
void dc_print_status(void);
/// Puts the Dell in its best color mode. In ColorMode.m, not the engine.
int dc_best_color(bool status_only);
/// From now on SIGHUP does nothing, and SIGTERM and SIGINT only arrive as these, at the end of the pipe that is returned (-1: it failed). In Signals.c.
typedef struct { int32_t number; int32_t pid; uint32_t uid; } DCSignal;
int dc_signals(void);
/// Does this one count? The only place with that rule; the handler uses it too.
bool dc_obeys(DCSignal s);
/// Has one arrived that counts?
bool dc_must_end(void);
