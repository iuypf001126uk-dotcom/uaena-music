#ifndef KUMONE_AUDIO_DSP_H
#define KUMONE_AUDIO_DSP_H

#include <stdbool.h>
#include <stdint.h>

#define KUMONE_EQUALIZER_BAND_COUNT 10

/// Publishes one complete equalizer target from the UI thread.
/// Returns the new even revision number.
uint32_t KumoneEqualizerPublish(const float gains[KUMONE_EQUALIZER_BAND_COUNT],
                                float preampDB,
                                bool bypassed);

/// Loads a coherent target on the real-time audio thread without locking.
/// Returns the even revision that was read.
uint32_t KumoneEqualizerLoad(float gains[KUMONE_EQUALIZER_BAND_COUNT],
                             float *preampDB,
                             bool *bypassed);

/// Restores the process-global store to transparent defaults. Intended for tests.
void KumoneEqualizerReset(void);

/// Publishes vocal-reduction strength (0 = off, 1 = full mid cancellation)
/// from the UI thread; loaded lock-free on the audio thread.
void KumoneVocalReductionPublish(float strength);
float KumoneVocalReductionLoad(void);

/// Professional-effect parameters (专业音效), published from the UI thread
/// and loaded lock-free on the audio thread:
/// pitchSemitones -12...12 (变调不变速), stereoWidth 0...1 (声场拓宽),
/// reverbMix 0...1 (混响湿声比例), compression 0...1 (动态压缩强度).
void KumoneProEffectPublish(float pitchSemitones, float stereoWidth,
                            float reverbMix, float compression);
void KumoneProEffectLoad(float *pitchSemitones, float *stereoWidth,
                         float *reverbMix, float *compression);

#endif
