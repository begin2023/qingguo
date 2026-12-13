// Local MP4 adapter for AVPlayer. Reads the SDK's playback option from stdin.
#include <libavformat/avformat.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <errno.h>

int main(int argc, char **argv) {
    char key[33] = {0};
    if (argc != 4 || fread(key, 1, 32, stdin) != 32) return 1;
    rlim_t bytes = strtoull(argv[3], NULL, 10);
    struct rlimit limit = {bytes, bytes};
    if (!bytes || setrlimit(RLIMIT_FSIZE, &limit) != 0) return 1;
    AVFormatContext *input = NULL, *output = NULL;
    AVDictionary *options = NULL;
    AVPacket *packet = av_packet_alloc();
    int result = 1;
    av_dict_set(&options, "decryption_key", key, 0);
    if (!packet || avformat_open_input(&input, argv[1], av_find_input_format("mov"), &options) < 0 ||
        avformat_find_stream_info(input, NULL) < 0 ||
        avformat_alloc_output_context2(&output, NULL, "mp4", argv[2]) < 0) goto cleanup;

    for (unsigned i = 0; i < input->nb_streams; i++) {
        AVStream *source = input->streams[i];
        AVStream *target = avformat_new_stream(output, NULL);
        if (!target || avcodec_parameters_copy(target->codecpar, source->codecpar) < 0) goto cleanup;
        target->time_base = source->time_base;
        target->codecpar->codec_tag = target->codecpar->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1') : 0;
    }
    if (avio_open(&output->pb, argv[2], AVIO_FLAG_WRITE) < 0 ||
        avformat_write_header(output, NULL) < 0) goto cleanup;
    int status;
    while ((status = av_read_frame(input, packet)) >= 0) {
        int index = packet->stream_index;
        av_packet_rescale_ts(packet, input->streams[index]->time_base, output->streams[index]->time_base);
        packet->pos = -1;
        if (av_interleaved_write_frame(output, packet) < 0) goto cleanup;
    }
    if (status == AVERROR_EOF && av_write_trailer(output) == 0) result = 0;
cleanup:
    av_dict_free(&options);
    av_packet_free(&packet);
    avformat_close_input(&input);
    if (output && output->pb) {
        avio_flush(output->pb);
        if (output->pb->error == AVERROR(EFBIG)) result = 3;
        else if (output->pb->error < 0) result = 1;
        if (avio_closep(&output->pb) < 0 && result == 0) result = 1;
    }
    avformat_free_context(output);
    return result;
}
