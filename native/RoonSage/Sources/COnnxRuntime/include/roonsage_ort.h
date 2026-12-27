#ifndef ROONSAGE_ORT_H
#define ROONSAGE_ORT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RoonSageOrtSession RoonSageOrtSession;

/// Initializes a shared ONNX Runtime environment once and opens a model file.
/// Returns NULL on error and writes a short message into `err_buf`.
RoonSageOrtSession *roonsage_ort_create(const char *model_path, int intra_threads, char *err_buf, size_t err_cap);

/// Releases an ONNX Runtime session.
void roonsage_ort_destroy(RoonSageOrtSession *session);

/// Runs CLAP audio inference: input_features [1,1,frames,mels] float32 -> out_emb [out_dim] float32.
/// Returns 0 on success, non-zero on error.
int roonsage_ort_run_audio(
    RoonSageOrtSession *session,
    const float *input_features,
    int64_t frames,
    int64_t mels,
    float *out_emb,
    int64_t out_dim,
    char *err_buf,
    size_t err_cap
);

/// Runs CLAP text inference: input_ids [1,seq_len] int64, attention_mask [1,seq_len] int64 -> out_emb [out_dim] float32.
/// Returns 0 on success, non-zero on error.
int roonsage_ort_run_text(
    RoonSageOrtSession *session,
    const int64_t *input_ids,
    const int64_t *attention_mask,
    int64_t seq_len,
    float *out_emb,
    int64_t out_dim,
    char *err_buf,
    size_t err_cap
);

#ifdef __cplusplus
}
#endif

#endif
