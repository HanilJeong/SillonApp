#ifndef CTAGLIB_H
#define CTAGLIB_H

#ifdef __cplusplus
extern "C" {
#endif

/* Les infos qu'on peut écrire ; `SILLON_TRACK` et `SILLON_DISC` couvrent le numéro et son total. */
enum {
    SILLON_TITLE = 1 << 0, SILLON_ARTIST = 1 << 1, SILLON_ALBUM_ARTIST = 1 << 2, SILLON_ALBUM = 1 << 3,
    SILLON_COMPOSER = 1 << 4, SILLON_GENRE = 1 << 5, SILLON_GROUPING = 1 << 6, SILLON_COMMENTS = 1 << 7,
    SILLON_YEAR = 1 << 8, SILLON_TRACK = 1 << 9, SILLON_DISC = 1 << 10, SILLON_COMPILATION = 1 << 11,
    SILLON_LABEL = 1 << 12, SILLON_CATALOG = 1 << 13
};

/* Les infos à écrire. Un texte NULL ou vide, un nombre à 0 : le tag est retiré.
   Seules les infos nommées dans `fields` sont écrites ; les autres restent comme dans le fichier. */
typedef struct {
    const char *title, *artist, *albumArtist, *album, *composer, *genre, *grouping, *comments, *label, *catalogNumber;
    int year, trackNumber, trackCount, discNumber, discCount;
    int isCompilation;
    unsigned int fields;
} SillonTags;

typedef enum {
    SILLON_MP3, SILLON_AIFF, SILLON_WAV, SILLON_M4A, SILLON_FLAC,
    SILLON_OGG, SILLON_OPUS, SILLON_WMA, SILLON_APE, SILLON_WAVPACK, SILLON_MUSEPACK, SILLON_DSF
} SillonFormat;

/* Écrit les tags dans le fichier, en place. Renvoie 1 si tout s'est bien passé, 0 sinon
   (fichier illisible, qui n'est pas du son, ou enregistrement raté). */
int sillon_write_tags(const char *path, SillonFormat format, const SillonTags *tags);

/* Recopie toutes les infos de `from`, un fichier du format `fromFormat` (titre, BPM, tonalité, pochettes…),
   dans `to`, un fichier du format `toFormat`, en ID3v2.3 pour les formats qui en portent.
   Renvoie 1 si tout s'est bien passé, 0 sinon. */
int sillon_copy_tags(const char *from, SillonFormat fromFormat, const char *to, SillonFormat toFormat);

/* Remplace les pochettes du fichier par une seule, la pochette de face, en JPEG.
   Tout le reste du fichier est gardé. Renvoie 1 si tout s'est bien passé, 0 sinon. */
int sillon_set_cover(const char *path, SillonFormat format, const unsigned char *jpeg, unsigned int length);

/* La première pochette du fichier : renvoie ses octets (à libérer avec free) et pose leur nombre
   dans `length`, ou NULL s'il n'y en a pas. */
unsigned char *sillon_read_cover(const char *path, SillonFormat format, unsigned int *length);

/* 1 si le fichier porte une pochette, sans la copier ni lire les propriétés audio. */
int sillon_has_cover(const char *path, SillonFormat format);

#ifdef __cplusplus
}
#endif

#endif
