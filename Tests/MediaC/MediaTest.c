// Synthetic AAC in MP4, built and read back locally without encoders or downloads.
#include "GuoguoMediaC.h"
#include <assert.h>
#include <libavformat/avformat.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

static const char test_key[] = "00000000000000000000000000000000";
static const uint8_t silence[] = {0x21, 0x10, 0x04, 0x60, 0x8c, 0x1c};
// Exceed the adapter's AVIO buffer to exercise a seek back to the MP4 header.
enum { samples = 6000 };

static void make_input(void) {
    AVFormatContext *output = NULL;
    assert(avformat_alloc_output_context2(&output, NULL, "mp4", "input.mp4") >= 0);
    AVStream *stream = avformat_new_stream(output, NULL);
    assert(stream);
    stream->time_base = (AVRational){1, 44100};
    AVCodecParameters *codec = stream->codecpar;
    codec->codec_type = AVMEDIA_TYPE_AUDIO;
    codec->codec_id = AV_CODEC_ID_AAC;
    codec->sample_rate = 44100;
    codec->frame_size = 1024;
    av_channel_layout_default(&codec->ch_layout, 2);
    codec->extradata_size = 2;
    codec->extradata = av_mallocz(2 + AV_INPUT_BUFFER_PADDING_SIZE);
    assert(codec->extradata);
    codec->extradata[0] = 0x12; // AAC-LC, 44.1 kHz, stereo
    codec->extradata[1] = 0x10;
    AVDictionary *options = NULL;
    assert(av_dict_set(&options, "encryption_scheme", "cenc-aes-ctr", 0) == 0);
    assert(av_dict_set(&options, "encryption_key", test_key, 0) == 0);
    assert(av_dict_set(&options, "encryption_kid", test_key, 0) == 0);
    assert(avio_open(&output->pb, "input.mp4", AVIO_FLAG_WRITE) == 0);
    assert(avformat_write_header(output, &options) >= 0 && !options);
    AVPacket *packet = av_packet_alloc();
    assert(packet && av_new_packet(packet, sizeof silence) == 0);
    memcpy(packet->data, silence, sizeof silence);
    packet->duration = 1024;
    packet->flags = AV_PKT_FLAG_KEY;
    for (int i = 0; i < samples; i++) {
        packet->pts = packet->dts = i * 1024;
        assert(av_write_frame(output, packet) >= 0);
    }
    av_packet_free(&packet);
    assert(av_write_trailer(output) == 0);
    assert(avio_closep(&output->pb) == 0);
    avformat_free_context(output);
}

static void verify_packets(const char *path) {
    AVFormatContext *input = NULL;
    AVPacket *packet = av_packet_alloc();
    assert(packet && avformat_open_input(&input, path, NULL, NULL) == 0);
    for (int i = 0; i < samples; i++) {
        assert(av_read_frame(input, packet) == 0);
        assert(packet->size == sizeof silence && memcmp(packet->data, silence, sizeof silence) == 0);
        assert(packet->pts == i * 1024);
        av_packet_unref(packet);
    }
    assert(av_read_frame(input, packet) == AVERROR_EOF);
    av_packet_free(&packet);
    avformat_close_input(&input);
}

static int32_t cancel_after_write(void *context) {
    struct stat info;
    return stat(context, &info) == 0 && info.st_size > 0;
}

int main(void) {
    struct rlimit before, after;
    assert(getrlimit(RLIMIT_FSIZE, &before) == 0);
    make_input();
    assert(guoguo_prepare_mp4("input.mp4", "plain.mp4", test_key, INT64_MAX, NULL, NULL) == GG_MEDIA_OK);
    verify_packets("plain.mp4");
    struct stat info;
    assert(stat("plain.mp4", &info) == 0 && info.st_size > 32768);
    assert(guoguo_prepare_mp4("input.mp4", "plain.mp4", test_key, INT64_MAX, NULL, NULL) == GG_MEDIA_FAILED);
    verify_packets("plain.mp4");
    assert(guoguo_prepare_mp4("plain.mp4", "copy.mp4", NULL, info.st_size, NULL, NULL) == GG_MEDIA_OK);
    verify_packets("copy.mp4");

    char path[] = "partial.mp4";
    assert(guoguo_prepare_mp4("input.mp4", path, test_key, info.st_size - 1, NULL, NULL) == GG_MEDIA_DISK_LIMIT);
    assert(access(path, F_OK) == -1);
    assert(guoguo_prepare_mp4("input.mp4", path, test_key, 1, NULL, NULL) == GG_MEDIA_DISK_LIMIT);
    assert(access(path, F_OK) == -1);
    assert(guoguo_prepare_mp4("input.mp4", path, test_key, INT64_MAX, cancel_after_write, path) == GG_MEDIA_CANCELLED);
    assert(access(path, F_OK) == -1);
    assert(guoguo_prepare_mp4("input.mp4", path, "invalid", INT64_MAX, NULL, NULL) == GG_MEDIA_FAILED);
    assert(truncate("copy.mp4", 32) == 0);
    assert(guoguo_prepare_mp4("copy.mp4", path, NULL, INT64_MAX, NULL, NULL) == GG_MEDIA_FAILED);
    assert(access(path, F_OK) == -1);
    assert(getrlimit(RLIMIT_FSIZE, &after) == 0);
    assert(before.rlim_cur == after.rlim_cur && before.rlim_max == after.rlim_max);
    return 0;
}
