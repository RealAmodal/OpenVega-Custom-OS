/* SPDX-License-Identifier: Apache-2.0 */
// Bring-up audio check: plays a sine through AudioTrack (AudioFlinger -> audio HAL
// -> HDMI). Run on device: CLASSPATH=/data/local/tmp/tone.dex app_process / PlayTone [hz] [sec]
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;

public class PlayTone {
    public static void main(String[] args) throws Exception {
        int hz = args.length > 0 ? Integer.parseInt(args[0]) : 1000;
        int sec = args.length > 1 ? Integer.parseInt(args[1]) : 4;
        int rate = 48000;
        short[] pcm = new short[rate * sec * 2];
        for (int i = 0; i < rate * sec; i++) {
            short v = (short) (8000 * Math.sin(2 * Math.PI * hz * i / rate));
            pcm[2 * i] = v; pcm[2 * i + 1] = v;
        }
        AudioTrack t = new AudioTrack.Builder()
            .setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(rate * 4 / 5).build();
        t.play();
        t.write(pcm, 0, pcm.length);
        Thread.sleep(300);
        t.stop(); t.release();
        System.out.println("PlayTone: " + hz + " Hz " + sec + " s done");
    }
}
