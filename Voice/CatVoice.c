#include "include/CatRTCVoice.h"
#include "RNNoise/CatNamespace.h"
#include "RNNoise/rnnoise.h"
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum { kBlock = 480 };
struct CatVoiceState {
    DenoiseState *net[2];
    float dry[2][kBlock];
    float clean[2][kBlock];
    float mix, gain;
    int quiet;
    int channels;
};

// RNNoise v0.1 initializes its shared FFT table on first use. Finish that
// before any audio callbacks, including when two rooms start concurrently.
static pthread_once_t once = PTHREAD_ONCE_INIT;
static int prepared;
static void warmup(void) {
    float silence[kBlock] = {0};
    DenoiseState *net = calloc(1, rnnoise_get_size());
    if (!net) return;
    rnnoise_init(net);
    rnnoise_process_frame(net, silence, silence);
    free(net);
    prepared = 1;
}

CatVoiceState *CatVoiceCreate(void) {
    pthread_once(&once, warmup);
    if (!prepared) return NULL;
    CatVoiceState *state = calloc(1, sizeof(*state));
    if (!state) return NULL;
    for (int i = 0; i < 2; ++i) {
        state->net[i] = calloc(1, rnnoise_get_size());
        if (!state->net[i]) { CatVoiceDestroy(state); return NULL; }
    }
    CatVoiceReset(state);
    return state;
}

void CatVoiceDestroy(CatVoiceState *state) {
    if (!state) return;
    for (int i = 0; i < 2; ++i) free(state->net[i]);
    free(state);
}

void CatVoiceReset(CatVoiceState *state) {
    if (!state) return;
    for (int i = 0; i < 2; ++i) rnnoise_init(state->net[i]);
    memset(state->dry, 0, sizeof(state->dry));
    state->channels = 0;
    state->mix = 0.8f;
    state->gain = 1;
    state->quiet = 0;
}

bool CatVoiceFilter(CatVoiceState *s, float *left, float *right) {
    return CatVoiceFilterProtected(s, left, right, false);
}

bool CatVoiceFilterProtected(CatVoiceState *s, float *left, float *right, bool protectMusic) {
    if (!s) return false;
    int channels = right ? 2 : 1;
    if (s->channels != channels) CatVoiceReset(s);
    s->channels = channels;
    float *input[2] = {left, right};
    float speech = 0, power = 0, corr = 0;
    for (int ch = 0; ch < channels; ++ch) {
        float *x = input[ch], *dry = s->dry[ch];
        for (int i = 0; i < kBlock; ++i) {
            if (!isfinite(x[i])) x[i] = 0;
            power += dry[i] * dry[i];
            if (i) corr += dry[i] * dry[i - 1];
        }
        float prob = rnnoise_process_frame(s->net[ch], s->clean[ch], x);
        if (!isfinite(prob)) { CatVoiceReset(s); return false; }
        speech = fmaxf(speech, prob);
    }
    // Preserve onsets and strong periodic content. Both channels use one mix
    // envelope, with the bypass signal delayed to align with synthesis.
    int tonal = power > 400.0f * channels * kBlock && fabsf(corr) > power * .74f;
    // A noise-only block can still contain considerable high-band energy.
    // Require sustained low speech probability before reducing the floor.
    if (protectMusic || tonal || speech > .35f || power > 640000.f * channels * kBlock) s->quiet = 0;
    else if (s->quiet < 12) ++s->quiet;
    float gain = s->quiet < 8 ? 1 : fminf(1, .35f + 2 * speech);
    if (gain < s->gain) gain = s->gain + .25f * (gain - s->gain);
    float target = protectMusic ? 0.f : tonal ? .10f : .84f - .46f * speech;
    float next = target < s->mix ? target : s->mix + .22f * (target - s->mix);
    for (int ch = 0; ch < channels; ++ch) {
        for (int i = 0; i < kBlock; ++i) {
            float a = s->mix + (next - s->mix) * ((i + 1.f) / kBlock);
            float dry = s->dry[ch][i], wet = s->clean[ch][i];
            s->dry[ch][i] = input[ch][i];
            float g = s->gain + (gain - s->gain) * fminf(1, (i + 1.f) / (gain > s->gain ? 48 : kBlock));
            input[ch][i] = isfinite(wet) ? g * (dry + a * (wet - dry)) : dry;
        }
    }
    s->gain = gain;
    s->mix = next;
    return true;
}
