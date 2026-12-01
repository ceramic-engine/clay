package clay.soloud;

import clay.audio.AudioData;
import soloud.RegionWav;
import soloud.Wav;
import soloud.WavStream;

class SoloudAudioData extends clay.audio.AudioData {

    @:unreflective public var wav:Wav;
    @:unreflective public var wavStream:WavStream;

    /**
     * What plays the samples of `wav`: a sound that can loop on a part of
     * them, to the sample. Created when the sound is first played.
     */
    @:unreflective public var regionWav:RegionWav;

    inline public function new(
        app:Clay,
        // ?wav:Wav,
        // ?wavStream:WavStream,
        options:AudioDataOptions
    ) {

        // this.wav = wav;
        // this.wavStream = wavStream;

        super(app, options);

    }

    override public function destroy() {

        if (destroyed)
            return;

        // Before the wav it reads
        if (regionWav != null) {
            regionWav.destroy();
            regionWav = untyped __cpp__('NULL');
        }

        if (wav != null) {
            wav.destroy();
            wav = untyped __cpp__('NULL');
        }

        if (wavStream != null) {
            wavStream.destroy();
            wavStream = untyped __cpp__('NULL');
        }

        super.destroy();

    }

}
