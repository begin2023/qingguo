#include "GuoguoMediaC.h"
#include <errno.h>
#include <fcntl.h>
#include <libavformat/avformat.h>
#include <string.h>
#include <unistd.h>

// Per-call I/O state. Process-wide file limits and signal handlers would also
// affect unrelated files when the adapter runs inside an iOS app.
typedef struct {
    int fd;
    int64_t position, size, limit;
    GGMediaIsCancelled is_cancelled;
    void *context;
    int32_t failure;
} Output;

static int interrupted(void *opaque) {
    Output *file = opaque;
    if (!file->failure && file->is_cancelled && file->is_cancelled(file->context))
        file->failure = GG_MEDIA_CANCELLED;
    return file->failure != 0;
}

static int io_error(Output *file, int error) {
    file->failure = (error == EFBIG || error == ENOSPC) ? GG_MEDIA_DISK_LIMIT : GG_MEDIA_FAILED;
    return AVERROR(error);
}

// The MP4 muxer seeks back to patch headers. Bound the final file extent,
// not the sum of all writes (which would count those patches twice).
static int64_t seek_output(void *opaque, int64_t offset, int whence) {
    Output *file = opaque;
    if (interrupted(file)) return AVERROR_EXIT;
    if (whence == AVSEEK_SIZE) return file->size;
    // avio_seek translates relative seeks to absolute positions.
    if (whence != SEEK_SET || offset < 0) return io_error(file, EINVAL);
    if (offset > file->limit) return io_error(file, EFBIG);
    return file->position = offset;
}

static int write_output(void *opaque, const uint8_t *data, int length) {
    Output *file = opaque;
    if (interrupted(file)) return AVERROR_EXIT;
    if (length > file->limit - file->position) return io_error(file, EFBIG);
    for (int written = 0; written < length;) {
        ssize_t n = pwrite(file->fd, data + written, length - written, file->position);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return io_error(file, n == 0 ? EIO : errno);
        file->position += n;
        written += (int)n;
    }
    if (file->position > file->size) file->size = file->position;
    return length;
}

static AVIOContext *make_writer(Output *file) {
    const int capacity = 32768;
    uint8_t *buffer = av_malloc(capacity);
    if (!buffer) return NULL;
    AVIOContext *writer = avio_alloc_context(buffer, capacity, 1, file, NULL,
                                             write_output, seek_output);
    if (!writer) av_free(buffer);
    return writer;
}

int32_t guoguo_prepare_mp4(const char *input_path, const char *output_path,
                           const char *key, int64_t max_output_bytes,
                           GGMediaIsCancelled is_cancelled, void *context) {
    if (!input_path || !output_path) return GG_MEDIA_FAILED;
    if (max_output_bytes <= 0) return GG_MEDIA_DISK_LIMIT;
    // Reject malformed secrets before passing any text to FFmpeg's option parser.
    if (key && (strlen(key) != 32 || strspn(key, "0123456789abcdefABCDEF") != 32))
        return GG_MEDIA_FAILED;

    Output file = {.fd = -1, .limit = max_output_bytes,
                   .is_cancelled = is_cancelled, .context = context};
    if (interrupted(&file)) return file.failure;
    AVFormatContext *input = avformat_alloc_context(), *output = NULL;
    AVIOContext *writer = NULL;
    AVDictionary *options = NULL;
    AVPacket *packet = av_packet_alloc();
    int32_t result = GG_MEDIA_FAILED;
    if (!input || !packet) goto cleanup;
    input->interrupt_callback = (AVIOInterruptCB){interrupted, &file};
    if (key && av_dict_set(&options, "decryption_key", key, 0) < 0) goto cleanup;
    if (avformat_open_input(&input, input_path, av_find_input_format("mov"), &options) < 0 ||
        avformat_find_stream_info(input, NULL) < 0 || interrupted(&file) ||
        avformat_alloc_output_context2(&output, NULL, "mp4", output_path) < 0) goto cleanup;

    for (unsigned i = 0; i < input->nb_streams; i++) {
        AVStream *source = input->streams[i];
        AVStream *target = avformat_new_stream(output, NULL);
        if (!target || avcodec_parameters_copy(target->codecpar, source->codecpar) < 0) goto cleanup;
        target->time_base = source->time_base;
        target->codecpar->codec_tag = target->codecpar->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1') : 0;
    }

    writer = make_writer(&file);
    if (!writer) goto cleanup;
    output->pb = writer;
    output->flags |= AVFMT_FLAG_CUSTOM_IO;
    file.fd = open(output_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (file.fd < 0) {
        io_error(&file, errno);
        goto cleanup;
    }
    if (avformat_write_header(output, NULL) < 0) goto cleanup;
    int status, has_packets = 0;
    while (!interrupted(&file) && (status = av_read_frame(input, packet)) >= 0) {
        int index = packet->stream_index;
        if ((packet->flags & AV_PKT_FLAG_CORRUPT) || (unsigned)index >= output->nb_streams) goto cleanup;
        av_packet_rescale_ts(packet, input->streams[index]->time_base, output->streams[index]->time_base);
        packet->pos = -1;
        if (av_interleaved_write_frame(output, packet) < 0) goto cleanup;
        has_packets = 1;
    }
    if (file.failure || !has_packets || status != AVERROR_EOF || av_write_trailer(output) < 0) goto cleanup;
    avio_flush(writer);
    if (!interrupted(&file) && writer->error >= 0) result = GG_MEDIA_OK;

cleanup:
    av_dict_free(&options);
    av_packet_free(&packet);
    avformat_close_input(&input);
    avformat_free_context(output);
    if (writer) {
        av_freep(&writer->buffer);
        avio_context_free(&writer);
    }
    if (file.failure) result = file.failure;
    if (file.fd >= 0) {
        if (close(file.fd) != 0 && result == GG_MEDIA_OK) result = GG_MEDIA_FAILED;
        if (result != GG_MEDIA_OK) unlink(output_path);
    }
    return result;
}
