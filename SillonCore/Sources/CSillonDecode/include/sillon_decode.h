#ifndef SILLON_DECODE_H
#define SILLON_DECODE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Décode, par FFmpeg, les formats que macOS ne lit pas (WMA, Monkey's Audio, WavPack, Musepack, DSD, Shorten…), et
   rejoue, par Game_Music_Emu, les musiques de jeux (SPC, VGM, NSF, GBS…) : 44,1 kHz, stéréo.
   Le son sort toujours en nombres à virgule (32 bits), un tableau par canal, en mono ou en stéréo. */
/* Compteurs partagés entre le fil du son et le fil principal, sans verrou (macOS 14 n'a pas `Atomic` en Swift). */
static inline int64_t sillon_atomic_load(const int64_t *value) { return __atomic_load_n(value, __ATOMIC_SEQ_CST); }
static inline void sillon_atomic_store(int64_t *value, int64_t newValue) { __atomic_store_n(value, newValue, __ATOMIC_SEQ_CST); }
static inline void sillon_atomic_add(int64_t *value, int64_t delta) { __atomic_fetch_add(value, delta, __ATOMIC_SEQ_CST); }

typedef struct SillonDecoder SillonDecoder;

typedef struct {
    /* Fréquence et canaux du son livré. Le DSD est ramené à 88,2 kHz, plus de deux canaux à la stéréo. */
    double sampleRate;
    int channels;
    /* Longueur en échantillons du son livré ; pour certains formats, une estimation. */
    int64_t length;
    int isLossless;
    /* Bits par échantillon d'un format sans perte ; 0 pour un format avec perte. */
    int bitDepth;
    /* Le nom du codage pour FFmpeg : « wmav2 », « ape », « wavpack », « mpc7 »… */
    const char *codec;
} SillonDecoderInfo;

/* Ouvre le fichier ; NULL s'il ne contient pas de son que FFmpeg sait décoder.
   Une musique de jeu dont le nom finit par « #03 » joue sa troisième piste ; sans numéro, la première. */
SillonDecoder *sillon_decoder_open(const char *path);
void sillon_decoder_close(SillonDecoder *decoder);
SillonDecoderInfo sillon_decoder_info(const SillonDecoder *decoder);

/* La position de lecture, en échantillons du son livré. */
int64_t sillon_decoder_position(const SillonDecoder *decoder);
/* Place la lecture à cet échantillon, exactement. Renvoie 1 si c'est fait, 0 sinon. */
int sillon_decoder_seek(SillonDecoder *decoder, int64_t frame);
/* Remplit `planes` (un tableau par canal) d'au plus `frames` échantillons. Renvoie le nombre lu,
   0 à la fin du fichier, un nombre négatif si le fichier est abîmé. */
int64_t sillon_decoder_read(SillonDecoder *decoder, float *const *planes, int64_t frames);

/* Un tag du fichier (« title », « artist », « album_artist »…), sans tenir compte de la casse ; NULL s'il manque.
   Le texte appartient au décodeur. */
const char *sillon_decoder_tag(const SillonDecoder *decoder, const char *key);

/* Le nombre de musiques d'un fichier de musiques de jeux (un NSF ou un GBS en contient souvent plusieurs) ;
   0 si ce n'en est pas un. */
int sillon_game_track_count(const char *path);

/* La pochette rangée dans le fichier, telle quelle (JPEG ou PNG) : renvoie ses octets (à libérer avec free) et pose
   leur nombre dans `length`, ou NULL s'il n'y en a pas. */
unsigned char *sillon_file_cover(const char *path, unsigned int *length);

/* Exécute `block` ; renvoie 0 s'il a levé une exception Objective-C (macOS en lève une, au lieu d'une erreur, quand
   il n'arrive pas à se placer dans un fichier audio abîmé : sans ce garde-fou, l'app s'arrêterait net). */
int sillon_try(void (__attribute__((noescape)) ^block)(void));

#ifdef __cplusplus
}
#endif

#endif
