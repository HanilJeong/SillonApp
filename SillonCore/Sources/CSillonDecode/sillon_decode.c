#include "sillon_decode.h"

#include <gme.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

/* Les musiques de jeux n'ont pas de fin écrite : sans durée connue, 2 min 30 (le choix de Game_Music_Emu), puis
   le son s'éteint en 8 secondes. */
#define GAME_RATE 44100
#define GAME_FADE_MS 8000

struct SillonDecoder {
    char *path;
    /* Une musique de jeu, rejouée par Game_Music_Emu ; NULL pour un fichier décodé par FFmpeg. */
    Music_Emu *game;
    gme_info_t *gameInfo;
    int gameTrack, gameTracks;
    char gameNumber[24];
    AVFormatContext *format;
    AVCodecContext *codec;
    SwrContext *resampler;
    AVPacket *packet;
    AVFrame *frame;
    int stream;
    int outRate, outChannels;
    int64_t length;
    /* Prochain échantillon livré. */
    int64_t position;
    /* Échantillons à jeter avant de livrer : ce qui sépare le point où FFmpeg est retombé de la position voulue. */
    int64_t toSkip;
    /* Vrai après un saut, tant que la première trame n'a pas dit où l'on est retombé ; `target` est la position voulue. */
    int landing;
    int64_t target;
    /* Le son converti qui attend d'être livré. */
    float *pending[2];
    int pendingCapacity, pendingCount, pendingOffset;
    int draining, finished, failed;
};

static int is_lossless(enum AVCodecID id) {
    switch (id) {
    case AV_CODEC_ID_FLAC: case AV_CODEC_ID_APE: case AV_CODEC_ID_WAVPACK: case AV_CODEC_ID_WMALOSSLESS:
    case AV_CODEC_ID_SHORTEN: case AV_CODEC_ID_DSD_LSBF: case AV_CODEC_ID_DSD_MSBF:
    case AV_CODEC_ID_DSD_LSBF_PLANAR: case AV_CODEC_ID_DSD_MSBF_PLANAR:
        return 1;
    default:
        return 0;
    }
}

static int is_dsd(enum AVCodecID id) {
    return id == AV_CODEC_ID_DSD_LSBF || id == AV_CODEC_ID_DSD_MSBF
        || id == AV_CODEC_ID_DSD_LSBF_PLANAR || id == AV_CODEC_ID_DSD_MSBF_PLANAR;
}

static void close_file(SillonDecoder *d) {
    av_frame_free(&d->frame);
    av_packet_free(&d->packet);
    swr_free(&d->resampler);
    avcodec_free_context(&d->codec);
    avformat_close_input(&d->format);
}

void sillon_decoder_close(SillonDecoder *d) {
    if (!d) return;
    if (d->gameInfo) gme_free_info(d->gameInfo);
    if (d->game) gme_delete(d->game);
    close_file(d);
    free(d->pending[0]);
    free(d->pending[1]);
    free(d->path);
    free(d);
}

/* Ouvre le fichier et prépare le décodage depuis son début. Renvoie 1 si c'est fait. */
static int open_file(SillonDecoder *d) {
    if (avformat_open_input(&d->format, d->path, NULL, NULL) < 0) return 0;
    if (avformat_find_stream_info(d->format, NULL) < 0) goto fail;
    const AVCodec *codec = NULL;
    d->stream = av_find_best_stream(d->format, AVMEDIA_TYPE_AUDIO, -1, -1, &codec, 0);
    if (d->stream < 0 || !codec) goto fail;
    AVStream *stream = d->format->streams[d->stream];
    d->codec = avcodec_alloc_context3(codec);
    if (!d->codec || avcodec_parameters_to_context(d->codec, stream->codecpar) < 0) goto fail;
    d->codec->pkt_timebase = stream->time_base;
    if (avcodec_open2(d->codec, codec, NULL) < 0) goto fail;
    int inRate = d->codec->sample_rate, inChannels = d->codec->ch_layout.nb_channels;
    if (inRate <= 0 || inChannels <= 0) goto fail;

    /* Le DSD décodé sort à 352,8 kHz ou plus : on le ramène à 88,2 kHz (ou 96 kHz), que tout le reste sait lire. */
    d->outRate = inRate > 192000 ? (inRate % 44100 == 0 ? 88200 : 96000) : inRate;
    d->outChannels = inChannels > 2 ? 2 : inChannels;
    AVChannelLayout outLayout;
    av_channel_layout_default(&outLayout, d->outChannels);
    AVChannelLayout inLayout;
    if (d->codec->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&inLayout, inChannels);
    else av_channel_layout_copy(&inLayout, &d->codec->ch_layout);
    int made = swr_alloc_set_opts2(&d->resampler, &outLayout, AV_SAMPLE_FMT_FLTP, d->outRate,
                                   &inLayout, d->codec->sample_fmt, inRate, 0, NULL);
    av_channel_layout_uninit(&inLayout);
    av_channel_layout_uninit(&outLayout);
    if (made < 0 || swr_init(d->resampler) < 0) goto fail;

    double seconds = 0;
    if (stream->duration != AV_NOPTS_VALUE && stream->duration > 0) seconds = stream->duration * av_q2d(stream->time_base);
    else if (d->format->duration != AV_NOPTS_VALUE && d->format->duration > 0) seconds = d->format->duration / (double)AV_TIME_BASE;
    d->length = (int64_t)(seconds * d->outRate + 0.5);
    if (strcmp(d->format->iformat->name, "dsf") == 0) {
        /* FFmpeg déduit la durée d'un DSF de la taille du fichier, tags et pochette compris : la vraie longueur
           est dans l'en-tête (le nombre d'échantillons, à l'octet 64, poids faible en premier). */
        FILE *file = fopen(d->path, "rb");
        unsigned char header[72];
        if (file && fread(header, 1, sizeof header, file) == sizeof header && memcmp(header + 28, "fmt ", 4) == 0) {
            uint64_t samples = 0;
            for (int byte = 7; byte >= 0; byte--) samples = samples << 8 | header[64 + byte];
            if (samples > 0) d->length = av_rescale(samples, d->outRate, inRate * 8);
        }
        if (file) fclose(file);
    }
    d->packet = av_packet_alloc();
    d->frame = av_frame_alloc();
    if (!d->packet || !d->frame || d->length <= 0) goto fail;
    return 1;
fail:
    close_file(d);
    return 0;
}

static int is_game_file(const char *path) {
    static const char *const extensions[] = {"spc", "vgm", "vgz", "nsf", "nsfe", "gbs", "gym", "hes", "kss", "ay", "sap", NULL};
    const char *dot = strrchr(path, '.');
    if (!dot) return 0;
    for (int index = 0; extensions[index]; index++) {
        if (strcasecmp(dot + 1, extensions[index]) == 0) return 1;
    }
    return 0;
}

/* Le numéro de piste porté par le nom du fichier : « Jeu #03.nsf » joue la troisième piste. Sillon nomme ainsi
   ses copies d'un fichier qui contient plusieurs musiques. Renvoie 0 (la première) sans numéro. */
static int game_track_in_name(const char *path) {
    const char *dot = strrchr(path, '.'), *hash = NULL;
    for (const char *c = path; dot && c < dot; c++) if (*c == '#') hash = c;
    /* Exactement la forme que Sillon écrit : une espace, « # », au moins deux chiffres. « Mega Man #2.nsf », le nom
       d'un jeu, n'est pas un numéro de piste. */
    if (!hash || hash == path || hash[-1] != ' ') return 0;
    int number = 0;
    const char *c = hash + 1;
    while (c < dot && *c >= '0' && *c <= '9' && number < 100000) number = number * 10 + (*c++ - '0');
    /* Après le numéro, rien, ou le « 2 » qu'ajoute Sillon à un nom déjà pris. */
    if (c - hash < 3) return 0;
    if (c < dot) {
        if (*c++ != ' ') return 0;
        while (c < dot) if (*c < '0' || *c++ > '9') return 0;
    }
    return number > 0 ? number - 1 : 0;
}

int sillon_game_track_count(const char *path) {
    if (!is_game_file(path)) return 0;
    Music_Emu *game = NULL;
    /* Sans fréquence, Game_Music_Emu ne lit que les informations du fichier. */
    if (gme_open_file(path, &game, gme_info_only) || !game) return 0;
    int count = gme_track_count(game);
    gme_delete(game);
    return count;
}

/* Lance la piste depuis son début, avec sa fin en fondu. */
static int start_game(SillonDecoder *d) {
    if (gme_start_track(d->game, d->gameTrack)) return 0;
    const gme_info_t *info = d->gameInfo;
    /* Une musique qui finit d'elle-même (VGM sans boucle) n'a pas besoin de fondu. */
    int ends = info->length > 0 && info->intro_length >= 0 && info->loop_length <= 0;
    if (!ends) gme_set_fade_msecs(d->game, info->play_length, info->fade_length > 0 ? info->fade_length : GAME_FADE_MS);
    d->position = 0;
    d->finished = 0;
    return 1;
}

static int open_game(SillonDecoder *d) {
    if (gme_open_file(d->path, &d->game, GAME_RATE) || !d->game) return 0;
    gme_set_autoload_playback_limit(d->game, 0);
    d->gameTracks = gme_track_count(d->game);
    d->gameTrack = game_track_in_name(d->path);
    if (d->gameTrack >= d->gameTracks) d->gameTrack = 0;
    if (d->gameTracks <= 0 || gme_track_info(d->game, &d->gameInfo, d->gameTrack) || !d->gameInfo) return 0;
    const gme_info_t *info = d->gameInfo;
    int ends = info->length > 0 && info->intro_length >= 0 && info->loop_length <= 0;
    int64_t ms = ends ? info->length : (int64_t)info->play_length + (info->fade_length > 0 ? info->fade_length : GAME_FADE_MS);
    d->length = ms * GAME_RATE / 1000;
    d->outRate = GAME_RATE;
    d->outChannels = 2;
    snprintf(d->gameNumber, sizeof d->gameNumber, "%d/%d", d->gameTrack + 1, d->gameTracks);
    return d->length > 0 && start_game(d);
}

SillonDecoder *sillon_decoder_open(const char *path) {
    av_log_set_level(AV_LOG_QUIET);
    SillonDecoder *d = calloc(1, sizeof(SillonDecoder));
    if (!d) return NULL;
    d->path = strdup(path);
    if (!d->path || !(is_game_file(path) ? open_game(d) : open_file(d))) {
        sillon_decoder_close(d);
        return NULL;
    }
    return d;
}

SillonDecoderInfo sillon_decoder_info(const SillonDecoder *d) {
    SillonDecoderInfo info = {0};
    info.sampleRate = d->outRate;
    info.channels = d->outChannels;
    info.length = d->length;
    if (d->game) {
        /* Un son fabriqué sur place, en 16 bits : rien n'a été retiré par un encodeur. */
        info.isLossless = 1;
        info.bitDepth = 16;
        info.codec = "gme";
        return info;
    }
    info.isLossless = is_lossless(d->codec->codec_id);
    if (info.isLossless) {
        int bits = d->codec->bits_per_raw_sample;
        if (bits <= 0) bits = d->format->streams[d->stream]->codecpar->bits_per_coded_sample;
        if (bits <= 0) bits = av_get_bytes_per_sample(d->codec->sample_fmt) * 8;
        /* Un bit par échantillon à plusieurs mégahertz : converti, le DSD vaut un fichier 24 bits. */
        if (is_dsd(d->codec->codec_id) || bits > 32) bits = 24;
        info.bitDepth = bits;
    }
    info.codec = avcodec_get_name(d->codec->codec_id);
    return info;
}

int64_t sillon_decoder_position(const SillonDecoder *d) { return d->position; }

static const char *game_tag(const SillonDecoder *d, const char *key) {
    const gme_info_t *info = d->gameInfo;
    const char *value = NULL;
    if (strcasecmp(key, "title") == 0) value = info->song;
    else if (strcasecmp(key, "album") == 0) value = info->game;
    else if (strcasecmp(key, "artist") == 0) value = info->author;
    else if (strcasecmp(key, "comment") == 0) value = info->comment;
    else if (strcasecmp(key, "grouping") == 0) value = info->system;
    else if (strcasecmp(key, "track") == 0 && d->gameTracks > 1) value = d->gameNumber;
    return value && value[0] ? value : NULL;
}

const char *sillon_decoder_tag(const SillonDecoder *d, const char *key) {
    if (d->game) return game_tag(d, key);
    const AVDictionaryEntry *entry = av_dict_get(d->format->metadata, key, NULL, 0);
    if (!entry) entry = av_dict_get(d->format->streams[d->stream]->metadata, key, NULL, 0);
    return entry && entry->value[0] ? entry->value : NULL;
}

static void restart(SillonDecoder *d) {
    avcodec_flush_buffers(d->codec);
    /* Repartir d'un convertisseur vide : ce qu'il gardait vient de l'ancienne position. */
    swr_close(d->resampler);
    swr_init(d->resampler);
    d->pendingCount = d->pendingOffset = 0;
    d->draining = d->finished = 0;
}

/* Repart du début en rouvrant le fichier : après un simple retour en arrière, certains décodeurs (Opus) ne
   retirent plus le remplissage du début, et le son serait décalé de quelques millisecondes. */
static int rewind_to_start(SillonDecoder *d) {
    close_file(d);
    d->pendingCount = d->pendingOffset = 0;
    d->draining = d->finished = d->landing = 0;
    if (!open_file(d)) { d->failed = 1; return 0; }
    return 1;
}

int sillon_decoder_seek(SillonDecoder *d, int64_t frame) {
    if (frame < 0) frame = 0;
    if (d->game) {
        if (frame > d->length) frame = d->length;
        /* En arrière, l'émulation repart du début de la piste ; Game_Music_Emu compte en échantillons des deux canaux. */
        if (frame < d->position && !start_game(d)) { d->failed = 1; return 0; }
        if (gme_seek_samples(d->game, (int)(frame * 2))) { d->failed = 1; return 0; }
        d->position = frame;
        d->finished = 0;
        return 1;
    }
    if (!d->format && !rewind_to_start(d)) return 0;
    AVStream *stream = d->format->streams[d->stream];
    int64_t origin = stream->start_time == AV_NOPTS_VALUE ? 0 : stream->start_time;
    /* L'échantillon où en est le décodage (ce qui reste à jeter n'est pas encore passé). */
    int64_t decoded = d->position - d->toSkip;
    int wasLanding = d->landing;
    /* Une seconde avant la position voulue : le décodeur a besoin d'élan (Vorbis, Opus, Musepack), puis on jette le
       surplus. L'heure de la première trame décodée dira où FFmpeg est vraiment retombé (voir `fill`).
       Pas pour le WMA : ses heures sont en millièmes de seconde, et mesurées fausses de plusieurs dizaines. */
    int64_t lead = frame - d->outRate;
    int trusted = strcmp(d->format->iformat->name, "asf") != 0;
    d->target = frame;
    d->position = frame;
    if (trusted && lead > 0) {
        int64_t stamp = origin + av_rescale_q(lead, (AVRational){1, d->outRate}, stream->time_base);
        if (av_seek_frame(d->format, d->stream, stamp, AVSEEK_FLAG_BACKWARD) >= 0) {
            restart(d);
            d->landing = 1;
            d->toSkip = 0;
            return 1;
        }
        wasLanding = 1;
    }
    /* Plus loin que là où l'on est : on continue de décoder, en jetant ce qui sépare. */
    if (!wasLanding && !d->failed && frame >= decoded) {
        d->toSkip = frame - decoded;
        return 1;
    }
    /* Sinon on repart du début et on décode jusqu'à la position. Plus lent, toujours juste. */
    if (!rewind_to_start(d)) return 0;
    d->toSkip = frame;
    return 1;
}

static int fill(SillonDecoder *d);

/* Décode la trame suivante dans `pending`. Renvoie 0 quand il n'y a plus rien. */
static int fill(SillonDecoder *d) {
    while (1) {
        int status = avcodec_receive_frame(d->codec, d->frame);
        if (status == 0) break;
        if (status == AVERROR_EOF) {
            /* Ce que le convertisseur gardait encore (DSD). */
            if (d->finished) return 0;
            d->finished = 1;
            int rest = swr_get_out_samples(d->resampler, 0);
            if (rest <= 0) return 0;
            if (rest > d->pendingCapacity) {
                for (int c = 0; c < d->outChannels; c++) d->pending[c] = realloc(d->pending[c], sizeof(float) * rest);
                d->pendingCapacity = rest;
            }
            int got = swr_convert(d->resampler, (uint8_t **)d->pending, rest, NULL, 0);
            d->pendingOffset = 0;
            d->pendingCount = got > 0 ? got : 0;
            return d->pendingCount > 0;
        }
        if (status != AVERROR(EAGAIN)) { d->failed = 1; return 0; }
        if (d->draining) return 0;
        int read = av_read_frame(d->format, d->packet);
        if (read < 0) {
            d->draining = 1;
            avcodec_send_packet(d->codec, NULL);
            continue;
        }
        if (d->packet->stream_index == d->stream) {
            /* Un paquet abîmé est sauté ; le décodeur reprend au suivant. */
            avcodec_send_packet(d->codec, d->packet);
        }
        av_packet_unref(d->packet);
    }
    if (d->landing) {
        d->landing = 0;
        AVStream *stream = d->format->streams[d->stream];
        int64_t origin = stream->start_time == AV_NOPTS_VALUE ? 0 : stream->start_time;
        int64_t stamp = d->frame->best_effort_timestamp;
        int64_t landed = stamp == AV_NOPTS_VALUE ? -1 : av_rescale_q(stamp - origin, stream->time_base, (AVRational){1, d->outRate});
        if (landed < 0 || landed > d->target) {
            /* Pas d'heure fiable, ou retombé trop loin : on repart du début. Plus lent, toujours juste. */
            av_frame_unref(d->frame);
            if (!rewind_to_start(d)) { d->failed = 1; return 0; }
            d->toSkip = d->target;
            return fill(d);
        }
        d->toSkip = d->target - landed;
    }
    int capacity = swr_get_out_samples(d->resampler, d->frame->nb_samples);
    if (capacity > d->pendingCapacity) {
        for (int c = 0; c < d->outChannels; c++) d->pending[c] = realloc(d->pending[c], sizeof(float) * capacity);
        d->pendingCapacity = capacity;
    }
    int got = swr_convert(d->resampler, (uint8_t **)d->pending, capacity,
                          (const uint8_t **)d->frame->extended_data, d->frame->nb_samples);
    av_frame_unref(d->frame);
    if (got < 0) { d->failed = 1; return 0; }
    d->pendingOffset = 0;
    d->pendingCount = got;
    return 1;
}

static int64_t read_game(SillonDecoder *d, float *const *planes, int64_t frames) {
    if (d->failed) return -1;
    short block[2048];
    int64_t done = 0;
    if (frames > d->length - d->position) frames = d->length - d->position;
    /* Le silence d'après la fin (une musique courte dont le fichier ne dit pas la durée) n'est pas livré. */
    while (done < frames && !gme_track_ended(d->game)) {
        int count = frames - done < 1024 ? (int)(frames - done) : 1024;
        if (gme_play(d->game, count * 2, block)) { d->failed = 1; break; }
        for (int index = 0; index < count; index++) {
            planes[0][done + index] = block[index * 2] / 32768.0f;
            planes[1][done + index] = block[index * 2 + 1] / 32768.0f;
        }
        done += count;
    }
    d->position += done;
    return done == 0 && d->failed ? -1 : done;
}

int64_t sillon_decoder_read(SillonDecoder *d, float *const *planes, int64_t frames) {
    if (d->game) return read_game(d, planes, frames);
    if (!d->format) return -1;
    int64_t done = 0;
    while (done < frames) {
        if (d->pendingOffset >= d->pendingCount) {
            if (!fill(d)) break;
            continue;
        }
        int available = d->pendingCount - d->pendingOffset;
        if (d->toSkip > 0) {
            int skipped = d->toSkip < available ? (int)d->toSkip : available;
            d->pendingOffset += skipped;
            d->toSkip -= skipped;
            continue;
        }
        int count = frames - done < available ? (int)(frames - done) : available;
        for (int c = 0; c < d->outChannels; c++) {
            memcpy(planes[c] + done, d->pending[c] + d->pendingOffset, sizeof(float) * count);
        }
        d->pendingOffset += count;
        done += count;
    }
    d->position += done;
    if (done == 0 && d->failed) return -1;
    return done;
}

unsigned char *sillon_file_cover(const char *path, unsigned int *length) {
    av_log_set_level(AV_LOG_QUIET);
    AVFormatContext *format = NULL;
    unsigned char *cover = NULL;
    if (avformat_open_input(&format, path, NULL, NULL) < 0) return NULL;
    /* FFmpeg présente une pochette comme une image jointe au fichier. */
    for (unsigned int index = 0; index < format->nb_streams && !cover; index++) {
        const AVStream *stream = format->streams[index];
        if (!(stream->disposition & AV_DISPOSITION_ATTACHED_PIC) || stream->attached_pic.size <= 0) continue;
        cover = malloc(stream->attached_pic.size);
        if (cover) {
            memcpy(cover, stream->attached_pic.data, stream->attached_pic.size);
            *length = (unsigned int)stream->attached_pic.size;
        }
    }
    avformat_close_input(&format);
    return cover;
}
