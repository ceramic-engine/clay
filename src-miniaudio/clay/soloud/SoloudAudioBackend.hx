package clay.soloud;

import soloud.Soloud.SoloudBackends;
import soloud.Soloud;

#if clay_sdl
@:headerCode('#include <SDL3/SDL.h>')
#end

/**
 * Audio backend initializer for miniaudio/SDL.
 *
 * This class handles the platform-specific audio backend initialization
 * for SoLoud. By default it uses miniaudio, but can use SDL2 if the
 * `soloud_use_sdl` define is set.
 *
 * This file is located in src-miniaudio and included via classpath for
 * standard desktop/mobile builds. Other platforms can provide
 * their own SoloudAudioBackend.hx to use different audio backends.
 *
 * Muted mode: when the environment variable `CLAY_AUDIO_MUTED` is set to
 * anything but an empty string or `0` (or when the app is built with
 * `-D clay_audio_muted`), the audio device is opened on the null backend of
 * miniaudio. The mixer, the voices and the bus filters keep running on an
 * audio thread at the pace of a real device, but no audio device of the
 * system is opened, so no sound can come out. This is meant for tests and
 * for machines that must stay silent:
 *
 *     CLAY_AUDIO_MUTED=1 ./MyApp
 *
 * `muted` tells afterwards whether the null device is the one in use.
 */
@:cppFileCode('
namespace SoLoud {
    void miniaudio_use_null_device(bool aUseNullDevice);
    bool miniaudio_is_null_device();
    bool miniaudio_set_device_started(bool aStarted);
}
')
class SoloudAudioBackend {

    /**
     * `true` if muted mode was requested, by the `CLAY_AUDIO_MUTED`
     * environment variable or the `clay_audio_muted` define.
     *
     * (Not reflective, like every function of this class: a function that
     * a script could call would make the cppia host build generate script
     * glue for the whole class, and the glue of `init()` does not compile
     * with its native pointer. A cppia client cannot call it.)
     */
    @:unreflective public static function mutedRequested():Bool {
        #if clay_audio_muted
        return true;
        #else
        final value = Sys.getEnv('CLAY_AUDIO_MUTED');
        return value != null && value != '' && value != '0';
        #end
    }

    /**
     * `true` if the audio device in use is the null device of miniaudio,
     * which plays nothing. Valid once `init()` has succeeded.
     * (Not reflective, see `mutedRequested()`.)
     */
    @:unreflective public static function muted():Bool {
        #if (!soloud_use_miniaudio && soloud_use_sdl)
        return false;
        #else
        return untyped __cpp__('SoLoud::miniaudio_is_null_device()');
        #end
    }

    /**
     * Stops (`false`) or starts again (`true`) the audio device. Stopped, it
     * no longer calls the mixer and its thread waits without waking up:
     * voices keep their state and the clock of the engine stands still until
     * it starts again. Returns whether the device is in the state asked for
     * (`false` with the SDL backend, which cannot do it, and before `init()`).
     * Never call it while the mixer is held (between `Soloud.batchBegin()`
     * and `Soloud.batchEnd()`): stopping waits for the mixer to finish.
     * (Not reflective, see `mutedRequested()`.)
     */
    @:unreflective public static function setDeviceStarted(started:Bool):Bool {
        #if (!soloud_use_miniaudio && soloud_use_sdl)
        return false;
        #else
        return untyped __cpp__('SoLoud::miniaudio_set_device_started({0})', started);
        #end
    }

    /**
     * Initializes the SoLoud audio backend.
     *
     * @param soloud The SoLoud instance to initialize
     * @return 0 on success, error code on failure
     */
    @:unreflective public static function init(soloud:Soloud):Int {
        #if (!soloud_use_miniaudio && soloud_use_sdl)
        if (mutedRequested()) {
            // The SDL backend has no null device here: refuse to open a real
            // one rather than play sound when silence was asked for.
            return 7; // UNKNOWN_ERROR
        }
        return soloud.init(0, SDL2, 0, 64, 2);
        #else
        final useNullDevice = mutedRequested();
        untyped __cpp__('SoLoud::miniaudio_use_null_device({0})', useNullDevice);
        return soloud.init(0, MINIAUDIO, 0, 0, 2);
        #end
    }

}
