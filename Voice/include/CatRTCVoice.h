#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct CatVoiceState CatVoiceState;
CatVoiceState * _Nullable CatVoiceCreate(void);
void CatVoiceReset(CatVoiceState * _Nullable state);
void CatVoiceDestroy(CatVoiceState * _Nullable state);
// Exactly one planar 10 ms frame, PCM16 scale. Output is delayed by one frame.
bool CatVoiceFilter(CatVoiceState * _Nullable state, float * _Nonnull left, float * _Nullable right);
bool CatVoiceFilterProtected(CatVoiceState * _Nullable state, float * _Nonnull left, float * _Nullable right, bool protectMusic);
#ifdef __cplusplus
}
#endif
