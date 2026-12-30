/*
 * 音频提取原生模块（AVCodec Kit C API）
 *
 * extractAudio(srcPath, dstPath): number
 *   把 MP4 里的音频轨（AAC）无损重封装为 M4A 文件（不解码、不重新编码，速度快、无音质损失）。
 *   返回 0 成功；负数失败：
 *     -1 源文件打开失败  -2 解析不到音轨  -3 创建封装器失败  -4 不支持的音频编码
 *     -5 添加音轨失败    -6 解封装器创建失败  -7 开始封装失败  -8 读取/写入失败  -9 结束封装失败
 */
#ifndef AUDIO_EXTRACT_TEST_MAIN
#include <napi/native_api.h>
#endif

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "multimedia/player_framework/native_avbuffer.h"
#include "multimedia/player_framework/native_avcodec_base.h"
#include "multimedia/player_framework/native_avdemuxer.h"
#include "multimedia/player_framework/native_avformat.h"
#include "multimedia/player_framework/native_avmuxer.h"
#include "multimedia/player_framework/native_avsource.h"

namespace {

#ifndef AUDIO_EXTRACT_TEST_MAIN
std::string GetString(napi_env env, napi_value value)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok || len == 0) {
        return std::string();
    }
    std::vector<char> buf(len + 1, 0);
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, value, buf.data(), buf.size(), &copied) != napi_ok) {
        return std::string();
    }
    return std::string(buf.data(), copied);
}
#endif

bool IsAacMime(const char *mime)
{
    if (mime == nullptr) {
        return false;
    }
    if (strcmp(mime, OH_AVCODEC_MIMETYPE_AUDIO_AAC) == 0) {
        return true;
    }
    // 少数源把 AAC 标成 audio/aac 或 audio/mp4a
    return strcmp(mime, "audio/aac") == 0 || strcmp(mime, "audio/mp4a") == 0;
}

int32_t ExtractAudioImpl(const std::string &srcPath, const std::string &dstPath)
{
    if (srcPath.empty() || dstPath.empty()) {
        return -1;
    }
    int32_t srcFd = open(srcPath.c_str(), O_RDONLY);
    if (srcFd < 0) {
        return -1;
    }
    struct stat st;
    if (fstat(srcFd, &st) != 0 || st.st_size <= 0) {
        close(srcFd);
        return -1;
    }

    int32_t dstFd = -1;
    OH_AVSource *source = nullptr;
    OH_AVDemuxer *demuxer = nullptr;
    OH_AVMuxer *muxer = nullptr;
    OH_AVBuffer *buffer = nullptr;
    OH_AVFormat *audioTrackFormat = nullptr;
    int32_t retCode = -8;
    bool muxerStarted = false;

    do {
        source = OH_AVSource_CreateWithFD(srcFd, 0, static_cast<int64_t>(st.st_size));
        if (source == nullptr) {
            retCode = -1;
            break;
        }
        OH_AVFormat *srcFormat = OH_AVSource_GetSourceFormat(source);
        int32_t trackCount = 0;
        if (srcFormat == nullptr || !OH_AVFormat_GetIntValue(srcFormat, OH_MD_KEY_TRACK_COUNT, &trackCount)) {
            if (srcFormat != nullptr) {
                OH_AVFormat_Destroy(srcFormat);
            }
            retCode = -2;
            break;
        }
        OH_AVFormat_Destroy(srcFormat);

        int32_t audioIndex = -1;
        for (int32_t i = 0; i < trackCount; i++) {
            OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
            if (tf == nullptr) {
                continue;
            }
            int32_t trackType = -1;
            bool ok = OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &trackType);
            if (ok && trackType == MEDIA_TYPE_AUD && audioTrackFormat == nullptr) {
                audioIndex = i;
                audioTrackFormat = tf;
                continue;
            }
            OH_AVFormat_Destroy(tf);
        }
        if (audioIndex < 0 || audioTrackFormat == nullptr) {
            retCode = -2;
            break;
        }

        const char *mime = nullptr;
        OH_AVFormat_GetStringValue(audioTrackFormat, OH_MD_KEY_CODEC_MIME, &mime);
        if (!IsAacMime(mime)) {
            retCode = -4;
            break;
        }
        int32_t sampleRate = 0;
        int32_t channels = 0;
        OH_AVFormat_GetIntValue(audioTrackFormat, OH_MD_KEY_AUD_SAMPLE_RATE, &sampleRate);
        OH_AVFormat_GetIntValue(audioTrackFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, &channels);

        dstFd = open(dstPath.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0600);
        if (dstFd < 0) {
            retCode = -3;
            break;
        }
        muxer = OH_AVMuxer_Create(dstFd, AV_OUTPUT_FORMAT_MPEG_4);
        if (muxer == nullptr) {
            retCode = -3;
            break;
        }

        OH_AVFormat *muxFormat = OH_AVFormat_Create();
        if (muxFormat == nullptr) {
            retCode = -5;
            break;
        }
        OH_AVFormat_SetStringValue(muxFormat, OH_MD_KEY_CODEC_MIME, OH_AVCODEC_MIMETYPE_AUDIO_AAC);
        if (sampleRate > 0) {
            OH_AVFormat_SetIntValue(muxFormat, OH_MD_KEY_AUD_SAMPLE_RATE, sampleRate);
        }
        if (channels > 0) {
            OH_AVFormat_SetIntValue(muxFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, channels);
        }
        uint8_t *cfgAddr = nullptr;
        size_t cfgSize = 0;
        if (OH_AVFormat_GetBuffer(audioTrackFormat, OH_MD_KEY_CODEC_CONFIG, &cfgAddr, &cfgSize) &&
            cfgAddr != nullptr && cfgSize > 0) {
            OH_AVFormat_SetBuffer(muxFormat, OH_MD_KEY_CODEC_CONFIG, cfgAddr, cfgSize);
        }
        int32_t muxTrackId = -1;
        OH_AVErrCode muxRet = OH_AVMuxer_AddTrack(muxer, &muxTrackId, muxFormat);
        OH_AVFormat_Destroy(muxFormat);
        if (muxRet != AV_ERR_OK || muxTrackId < 0) {
            retCode = -5;
            break;
        }

        demuxer = OH_AVDemuxer_CreateWithSource(source);
        if (demuxer == nullptr) {
            retCode = -6;
            break;
        }
        if (OH_AVDemuxer_SelectTrackByID(demuxer, static_cast<uint32_t>(audioIndex)) != AV_ERR_OK) {
            retCode = -6;
            break;
        }
        if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
            retCode = -7;
            break;
        }
        muxerStarted = true;

        int32_t maxInput = 0;
        OH_AVFormat_GetIntValue(audioTrackFormat, OH_MD_KEY_MAX_INPUT_SIZE, &maxInput);
        int32_t capacity = std::max<int32_t>(1024 * 1024, maxInput > 0 ? maxInput + 4096 : 0);
        buffer = OH_AVBuffer_Create(capacity);
        if (buffer == nullptr) {
            retCode = -8;
            break;
        }

        bool writeOk = true;
        bool hitEos = false;
        const int32_t maxLoops = 5000000;
        for (int32_t n = 0; n < maxLoops && !hitEos; n++) {
            OH_AVErrCode rr = OH_AVDemuxer_ReadSampleBuffer(demuxer, static_cast<uint32_t>(audioIndex), buffer);
            if (rr != AV_ERR_OK) {
                writeOk = false;
                break;
            }
            OH_AVCodecBufferAttr attr;
            memset(&attr, 0, sizeof(attr));
            if (OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) {
                writeOk = false;
                break;
            }
            if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                hitEos = true;
                break;
            }
            if (attr.size <= 0) {
                continue;
            }
            OH_AVErrCode wr = OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxTrackId), buffer);
            if (wr != AV_ERR_OK) {
                writeOk = false;
                break;
            }
        }
        if (!writeOk) {
            retCode = -8;
            break;
        }
        if (OH_AVMuxer_Stop(muxer) != AV_ERR_OK) {
            retCode = -9;
            break;
        }
        muxerStarted = false;
        retCode = 0;
    } while (false);

    if (buffer != nullptr) {
        OH_AVBuffer_Destroy(buffer);
    }
    if (demuxer != nullptr) {
        OH_AVDemuxer_Destroy(demuxer);
    }
    if (muxer != nullptr) {
        if (muxerStarted) {
            // 已 Start 但中途失败：先 Stop 再 Destroy，保证封装器正常收尾
            OH_AVMuxer_Stop(muxer);
        }
        OH_AVMuxer_Destroy(muxer);
    }
    if (audioTrackFormat != nullptr) {
        OH_AVFormat_Destroy(audioTrackFormat);
    }
    if (source != nullptr) {
        OH_AVSource_Destroy(source);
    }
    if (dstFd >= 0) {
        close(dstFd);
    }
    close(srcFd);

    if (retCode != 0) {
        // 失败时清掉半成品，避免残留 0 字节文件
        unlink(dstPath.c_str());
    } else {
        struct stat outStat;
        if (stat(dstPath.c_str(), &outStat) != 0 || outStat.st_size <= 0) {
            unlink(dstPath.c_str());
            retCode = -9;
        }
    }
    return retCode;
}

#ifndef AUDIO_EXTRACT_TEST_MAIN
napi_value ExtractAudio(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t code = -1;
    if (argc >= 2) {
        std::string src = GetString(env, args[0]);
        std::string dst = GetString(env, args[1]);
        code = ExtractAudioImpl(src, dst);
    }
    napi_value result = nullptr;
    napi_create_int32(env, code, &result);
    return result;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"extractAudio", nullptr, ExtractAudio, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

} // namespace

static napi_module g_audioExtractModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "audioextract",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterAudioExtractModule(void)
{
    napi_module_register(&g_audioExtractModule);
}
#else
} // namespace
#include <cstdio>
int main(int argc, char **argv)
{
    if (argc < 3) {
        printf("usage: %s <src.mp4> <dst.m4a>\n", argv[0]);
        return 2;
    }
    int32_t code = ExtractAudioImpl(std::string(argv[1]), std::string(argv[2]));
    printf("extract result=%d\n", code);
    return code == 0 ? 0 : 1;
}
#endif