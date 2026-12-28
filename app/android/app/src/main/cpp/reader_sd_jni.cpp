#include <jni.h>
#include <android/log.h>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>

#if READER_HAS_SDCPP
#include "stable-diffusion.h"
#endif

#define LOG_TAG "ReaderSD"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {
std::mutex g_sd_mutex;
#if READER_HAS_SDCPP
sd_ctx_t* g_sd_ctx = nullptr;
std::string g_loaded_model_path;
int g_loaded_threads = 0;
#endif

std::string jstringToStdString(JNIEnv* env, jstring jstr) {
    if (jstr == nullptr) return "";
    const char* chars = env->GetStringUTFChars(jstr, nullptr);
    if (chars == nullptr) return "";
    std::string out(chars);
    env->ReleaseStringUTFChars(jstr, chars);
    return out;
}
} // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_com_miaortizma_reader_SdNativeBridge_nativeIsSupported(
    JNIEnv* /*env*/,
    jobject /*thiz*/) {
#if READER_HAS_SDCPP
    return JNI_TRUE;
#else
    return JNI_FALSE;
#endif
}

JNIEXPORT void JNICALL
Java_com_miaortizma_reader_SdNativeBridge_nativeRelease(
    JNIEnv* /*env*/,
    jobject /*thiz*/) {
    std::lock_guard<std::mutex> lock(g_sd_mutex);
#if READER_HAS_SDCPP
    if (g_sd_ctx != nullptr) {
        sd_ctx_free(g_sd_ctx);
        g_sd_ctx = nullptr;
        g_loaded_model_path.clear();
        g_loaded_threads = 0;
    }
#endif
}

JNIEXPORT jbyteArray JNICALL
Java_com_miaortizma_reader_SdNativeBridge_nativeGenerateRgb(
    JNIEnv* env,
    jobject /*thiz*/,
    jstring jModelPath,
    jstring jPrompt,
    jstring jNegativePrompt,
    jint width,
    jint height,
    jint steps,
    jfloat cfgScale,
    jlong seed,
    jint nThreads) {
#if !READER_HAS_SDCPP
    (void)env;
    (void)jModelPath;
    (void)jPrompt;
    (void)jNegativePrompt;
    (void)width;
    (void)height;
    (void)steps;
    (void)cfgScale;
    (void)seed;
    (void)nThreads;
    return nullptr;
#else
    std::lock_guard<std::mutex> lock(g_sd_mutex);

    const std::string modelPath = jstringToStdString(env, jModelPath);
    const std::string prompt = jstringToStdString(env, jPrompt);
    const std::string negPrompt = jstringToStdString(env, jNegativePrompt);
    const int threads = nThreads > 0 ? nThreads : 6;

    if (modelPath.empty() || prompt.empty()) {
        LOGE("Model path or prompt is empty.");
        return nullptr;
    }

    if (g_sd_ctx == nullptr || g_loaded_model_path != modelPath || g_loaded_threads != threads) {
        if (g_sd_ctx != nullptr) {
            sd_ctx_free(g_sd_ctx);
            g_sd_ctx = nullptr;
        }
        sd_ctx_opt_t* ctxOpt = sd_ctx_opt_create();
        if (!ctxOpt) {
            LOGE("sd_ctx_opt_create failed");
            return nullptr;
        }
        sd_status_t st = sd_opt_set_string(ctxOpt, "model_path", modelPath.c_str());
        if (st == SD_STATUS_OK) {
            st = sd_opt_set_int(ctxOpt, "n_threads", threads);
        }
        if (st == SD_STATUS_OK) {
            st = sd_opt_set_bool(ctxOpt, "vae_tiling.enabled", true);
        }
        if (st == SD_STATUS_OK) {
            st = sd_ctx_create(ctxOpt, &g_sd_ctx);
        }
        sd_opt_free(ctxOpt);
        if (st != SD_STATUS_OK || g_sd_ctx == nullptr) {
            LOGE("sd_ctx_create failed (%d): %s", static_cast<int>(st), sd_get_last_error());
            g_sd_ctx = nullptr;
            return nullptr;
        }
        g_loaded_model_path = modelPath;
        g_loaded_threads = threads;
        LOGI("Loaded SD GGUF model: %s (threads=%d)", modelPath.c_str(), threads);
    }

    sd_img_gen_opt_t* imgOpt = sd_img_gen_opt_create();
    if (!imgOpt) {
        LOGE("sd_img_gen_opt_create failed");
        return nullptr;
    }

    sd_status_t st = sd_opt_set_string(imgOpt, "prompt", prompt.c_str());
    if (st == SD_STATUS_OK && !negPrompt.empty()) {
        st = sd_opt_set_string(imgOpt, "negative_prompt", negPrompt.c_str());
    }
    if (st == SD_STATUS_OK) st = sd_opt_set_int(imgOpt, "width", width);
    if (st == SD_STATUS_OK) st = sd_opt_set_int(imgOpt, "height", height);
    if (st == SD_STATUS_OK) st = sd_opt_set_int(imgOpt, "seed", static_cast<int64_t>(seed));
    if (st == SD_STATUS_OK) st = sd_opt_set_int(imgOpt, "sample.steps", steps);
    if (st == SD_STATUS_OK) st = sd_opt_set_string(imgOpt, "sample.method", "euler_a");
    if (st == SD_STATUS_OK) st = sd_opt_set_float(imgOpt, "sample.guidance.txt_cfg", static_cast<double>(cfgScale));

    sd_result_t* result = nullptr;
    if (st == SD_STATUS_OK) {
        LOGI("Generating %dx%d bookplate (steps=%d)...", width, height, steps);
        st = sd_generate_image(g_sd_ctx, imgOpt, &result);
    }
    sd_opt_free(imgOpt);

    if (st != SD_STATUS_OK || result == nullptr || sd_result_get_image_count(result) == 0) {
        LOGE("sd_generate_image failed (%d): %s", static_cast<int>(st), sd_get_last_error());
        if (result != nullptr) sd_result_free(result);
        return nullptr;
    }

    const sd_tensor_t* imgTensor = sd_result_get_image(result, 0);
    const void* rawData = imgTensor ? sd_tensor_data(imgTensor) : nullptr;
    const size_t byteSize = imgTensor ? sd_tensor_byte_size(imgTensor) : 0;

    jbyteArray outArray = nullptr;
    if (rawData != nullptr && byteSize > 0) {
        outArray = env->NewByteArray(static_cast<jsize>(byteSize));
        if (outArray != nullptr) {
            env->SetByteArrayRegion(
                outArray,
                0,
                static_cast<jsize>(byteSize),
                reinterpret_cast<const jbyte*>(rawData));
        }
    }

    sd_result_free(result);
    return outArray;
#endif
}

} // extern "C"
