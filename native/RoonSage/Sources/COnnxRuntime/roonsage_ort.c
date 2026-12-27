#define _POSIX_C_SOURCE 200809L
#include "roonsage_ort.h"

#ifdef __linux__
#include <onnxruntime_c_api.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static pthread_once_t g_env_once = PTHREAD_ONCE_INIT;
static const OrtApi *g_ort = NULL;
static OrtEnv *g_env = NULL;
static char g_env_err[256] = {0};

struct RoonSageOrtSession {
    OrtSession *session;
    OrtMemoryInfo *mem_info;
    char *input_names[2];
    size_t num_inputs;
    char *output_name;
};

static void copy_err(char *buf, size_t cap, const char *msg) {
    if (!buf || cap == 0) return;
    snprintf(buf, cap, "%s", msg ? msg : "unknown ONNX Runtime error");
}

static int check_status(OrtStatus *st, char *err_buf, size_t err_cap) {
    if (!st) return 0;
    const char *msg = g_ort->GetErrorMessage(st);
    copy_err(err_buf, err_cap, msg);
    g_ort->ReleaseStatus(st);
    return -1;
}

static void init_env(void) {
    g_ort = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!g_ort) {
        copy_err(g_env_err, sizeof(g_env_err), "OrtGetApiBase()->GetApi returned NULL");
        return;
    }
    OrtStatus *st = g_ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "roonsage", &g_env);
    if (st) {
        copy_err(g_env_err, sizeof(g_env_err), g_ort->GetErrorMessage(st));
        g_ort->ReleaseStatus(st);
        g_env = NULL;
    }
}

RoonSageOrtSession *roonsage_ort_create(const char *model_path, int intra_threads, char *err_buf, size_t err_cap) {
    pthread_once(&g_env_once, init_env);
    if (!g_ort || !g_env) {
        copy_err(err_buf, err_cap, g_env_err[0] ? g_env_err : "ONNX Runtime env init failed");
        return NULL;
    }
    OrtSessionOptions *opts = NULL;
    if (check_status(g_ort->CreateSessionOptions(&opts), err_buf, err_cap) != 0) return NULL;
    if (intra_threads > 0) {
        g_ort->SetIntraOpNumThreads(opts, intra_threads);
    }
    g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC);

    OrtSession *session = NULL;
    if (check_status(g_ort->CreateSession(g_env, model_path, opts, &session), err_buf, err_cap) != 0) {
        g_ort->ReleaseSessionOptions(opts);
        return NULL;
    }
    g_ort->ReleaseSessionOptions(opts);

    OrtMemoryInfo *mem = NULL;
    if (check_status(g_ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &mem), err_buf, err_cap) != 0) {
        g_ort->ReleaseSession(session);
        return NULL;
    }

    OrtAllocator *alloc = NULL;
    if (check_status(g_ort->GetAllocatorWithDefaultOptions(&alloc), err_buf, err_cap) != 0) {
        g_ort->ReleaseMemoryInfo(mem);
        g_ort->ReleaseSession(session);
        return NULL;
    }

    RoonSageOrtSession *handle = (RoonSageOrtSession *)calloc(1, sizeof(RoonSageOrtSession));
    handle->session = session;
    handle->mem_info = mem;

    size_t in_count = 0;
    g_ort->SessionGetInputCount(session, &in_count);
    if (in_count > 2) in_count = 2;
    handle->num_inputs = in_count;
    for (size_t i = 0; i < in_count; i++) {
        char *nm = NULL;
        if (check_status(g_ort->SessionGetInputName(session, i, alloc, &nm), err_buf, err_cap) == 0 && nm) {
            handle->input_names[i] = strdup(nm);
            alloc->Free(alloc, nm);
        }
    }
    char *out_nm = NULL;
    if (check_status(g_ort->SessionGetOutputName(session, 0, alloc, &out_nm), err_buf, err_cap) == 0 && out_nm) {
        handle->output_name = strdup(out_nm);
        alloc->Free(alloc, out_nm);
    }
    return handle;
}

void roonsage_ort_destroy(RoonSageOrtSession *handle) {
    if (!handle) return;
    for (size_t i = 0; i < 2; i++) {
        if (handle->input_names[i]) free(handle->input_names[i]);
    }
    if (handle->output_name) free(handle->output_name);
    if (handle->mem_info && g_ort) g_ort->ReleaseMemoryInfo(handle->mem_info);
    if (handle->session && g_ort) g_ort->ReleaseSession(handle->session);
    free(handle);
}

int roonsage_ort_run_audio(
    RoonSageOrtSession *handle,
    const float *input_features,
    int64_t frames,
    int64_t mels,
    float *out_emb,
    int64_t out_dim,
    char *err_buf,
    size_t err_cap
) {
    if (!handle || !g_ort || handle->num_inputs < 1 || !handle->input_names[0] || !handle->output_name) {
        copy_err(err_buf, err_cap, "Invalid audio ORT session");
        return -1;
    }
    int64_t shape[4] = {1, 1, frames, mels};
    size_t elem_count = (size_t)(frames * mels);
    OrtValue *in_tensor = NULL;
    if (check_status(g_ort->CreateTensorWithDataAsOrtValue(
            handle->mem_info, (void *)input_features, elem_count * sizeof(float),
            shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor), err_buf, err_cap) != 0) {
        return -1;
    }
    const char *in_names[1] = {handle->input_names[0]};
    const OrtValue *in_vals[1] = {in_tensor};
    const char *out_names[1] = {handle->output_name};
    OrtValue *out_tensor = NULL;
    int rc = check_status(g_ort->Run(handle->session, NULL, in_names, in_vals, 1, out_names, 1, &out_tensor), err_buf, err_cap);
    g_ort->ReleaseValue(in_tensor);
    if (rc != 0 || !out_tensor) return -1;

    float *data = NULL;
    rc = check_status(g_ort->GetTensorMutableData(out_tensor, (void **)&data), err_buf, err_cap);
    if (rc == 0 && data) {
        memcpy(out_emb, data, (size_t)out_dim * sizeof(float));
    }
    g_ort->ReleaseValue(out_tensor);
    return rc;
}

int roonsage_ort_run_text(
    RoonSageOrtSession *handle,
    const int64_t *input_ids,
    const int64_t *attention_mask,
    int64_t seq_len,
    float *out_emb,
    int64_t out_dim,
    char *err_buf,
    size_t err_cap
) {
    if (!handle || !g_ort || handle->num_inputs < 2 || !handle->input_names[0] || !handle->input_names[1] || !handle->output_name) {
        copy_err(err_buf, err_cap, "Invalid text ORT session");
        return -1;
    }
    int64_t shape[2] = {1, seq_len};
    size_t byte_len = (size_t)seq_len * sizeof(int64_t);
    OrtValue *ids_t = NULL;
    OrtValue *mask_t = NULL;
    if (check_status(g_ort->CreateTensorWithDataAsOrtValue(
            handle->mem_info, (void *)input_ids, byte_len,
            shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &ids_t), err_buf, err_cap) != 0) {
        return -1;
    }
    if (check_status(g_ort->CreateTensorWithDataAsOrtValue(
            handle->mem_info, (void *)attention_mask, byte_len,
            shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &mask_t), err_buf, err_cap) != 0) {
        g_ort->ReleaseValue(ids_t);
        return -1;
    }
    const char *in_names[2] = {handle->input_names[0], handle->input_names[1]};
    const OrtValue *in_vals[2] = {ids_t, mask_t};
    const char *out_names[1] = {handle->output_name};
    OrtValue *out_tensor = NULL;
    int rc = check_status(g_ort->Run(handle->session, NULL, in_names, in_vals, 2, out_names, 1, &out_tensor), err_buf, err_cap);
    g_ort->ReleaseValue(ids_t);
    g_ort->ReleaseValue(mask_t);
    if (rc != 0 || !out_tensor) return -1;

    float *data = NULL;
    rc = check_status(g_ort->GetTensorMutableData(out_tensor, (void **)&data), err_buf, err_cap);
    if (rc == 0 && data) {
        memcpy(out_emb, data, (size_t)out_dim * sizeof(float));
    }
    g_ort->ReleaseValue(out_tensor);
    return rc;
}

#else
RoonSageOrtSession *roonsage_ort_create(const char *model_path, int intra_threads, char *err_buf, size_t err_cap) {
    (void)model_path; (void)intra_threads;
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
    return NULL;
}
void roonsage_ort_destroy(RoonSageOrtSession *session) { (void)session; }
int roonsage_ort_run_audio(RoonSageOrtSession *s, const float *f, int64_t fr, int64_t m, float *o, int64_t d, char *e, size_t c) {
    (void)s; (void)f; (void)fr; (void)m; (void)o; (void)d; (void)e; (void)c; return -1;
}
int roonsage_ort_run_text(RoonSageOrtSession *s, const int64_t *id, const int64_t *mk, int64_t l, float *o, int64_t d, char *e, size_t c) {
    (void)s; (void)id; (void)mk; (void)l; (void)o; (void)d; (void)e; (void)c; return -1;
}
#endif
