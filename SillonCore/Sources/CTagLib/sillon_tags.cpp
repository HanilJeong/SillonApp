#include "ctaglib.h"

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>

#include "aifffile.h"
#include "apefile.h"
#include "apetag.h"
#include "asffile.h"
#include "asftag.h"
#include "commentsframe.h"
#include "dsffile.h"
#include "tpropertymap.h"
#include "tvariant.h"
#include "flacfile.h"
#include "id3v1tag.h"
#include "id3v2tag.h"
#include "infotag.h"
#include "mp4atom.h"
#include "mp4file.h"
#include "mp4itemfactory.h"
#include "mpcfile.h"
#include "mpegfile.h"
#include "opusfile.h"
#include "popularimeterframe.h"
#include "textidentificationframe.h"
#include "unsynchronizedlyricsframe.h"
#include "vorbisfile.h"
#include "wavfile.h"
#include "wavpackfile.h"
#include "xiphcomment.h"

using namespace TagLib;

namespace {

bool filled(const char *text) { return text && *text; }

/// Un texte UTF-8 ; vide s'il n'y en a pas (ce qui retire le tag).
String text(const char *s) { return filled(s) ? String(s, String::UTF8) : String(); }

String number(int n) { return n > 0 ? String(std::to_string(n)) : String(); }

/// « 3/12 », ou « 3 » sans total ; vide sans numéro.
String numberAndTotal(int n, int total) {
    if (n <= 0) return String();
    return String(std::to_string(n) + (total > 0 ? "/" + std::to_string(total) : ""));
}

/// Le BPM en entier, comme l'attendent les logiciels DJ (vide s'il n'y en a pas).
String bpmText(double bpm) { return bpm > 0 ? String(std::to_string(static_cast<int>(std::lround(bpm)))) : String(); }

/// Faux si le fichier porte déjà cette année : sa date, parfois plus précise, n'est alors pas touchée.
bool yearChanged(const Tag *tag, const SillonTags &t) {
    return tag->year() != static_cast<unsigned int>(t.year > 0 ? t.year : 0);
}

/// Remplace un cadre ID3 de texte, en UTF-16 : le seul encodage sûr en ID3v2.3.
void setFrame(ID3v2::Tag *tag, const char *id, const String &value) {
    tag->removeFrames(id);
    if (value.isEmpty()) return;
    auto *frame = new ID3v2::TextIdentificationFrame(id, String::UTF16);
    frame->setText(value);
    tag->addFrame(frame);
}

/// Retire les cadres « personnalisés » (TXXX) qui portent un de ces deux noms : notre lecteur
/// les prend pour le groupement ou la compilation.
void removeCustomFrames(ID3v2::Tag *tag, const char *name, const char *otherName) {
    const auto custom = tag->frameList("TXXX");
    for (auto *frame : custom) {
        auto *user = dynamic_cast<ID3v2::UserTextIdentificationFrame *>(frame);
        const String description = user ? user->description().upper() : String();
        if (description == name || description == otherName) tag->removeFrame(frame);
    }
}

/// Remplace le cadre personnalisé (TXXX) `name`, quelle que soit sa casse ; une valeur vide le retire.
void setCustomFrame(ID3v2::Tag *tag, const String &name, const String &value) {
    const String upper = name.upper();
    const auto custom = tag->frameList("TXXX");
    for (auto *frame : custom) {
        auto *user = dynamic_cast<ID3v2::UserTextIdentificationFrame *>(frame);
        if (user && user->description().upper() == upper) tag->removeFrame(frame);
    }
    if (value.isEmpty()) return;
    auto *frame = new ID3v2::UserTextIdentificationFrame(String::UTF16);
    frame->setDescription(name);
    frame->setText(value);
    tag->addFrame(frame);
}

/// Les infos DJ et les champs de la 1.2, communs à tous les fichiers à tags ID3.
void writeID3v2Extras(ID3v2::Tag *tag, const SillonTags &t) {
    if (t.fields & SILLON_BPM) setFrame(tag, "TBPM", bpmText(t.bpm));
    if (t.fields & SILLON_KEY) setFrame(tag, "TKEY", text(t.key));
    if (t.fields & SILLON_REMIXER) setFrame(tag, "TPE4", text(t.remixer));
    if (t.fields & SILLON_MIX_NAME) setFrame(tag, "TIT3", text(t.mixName));
    if (t.fields & SILLON_FEATURING) setCustomFrame(tag, "FEATURING", text(t.featuring));
    if (t.fields & SILLON_LOVED) setCustomFrame(tag, "LOVED", t.isLoved ? String("1") : String());
    if (t.fields & SILLON_RATING) {
        // La note de Sillon est le cadre POPM sans adresse (0, 51… 255 pour 0 à 5) ; ceux des autres logiciels restent.
        ID3v2::PopularimeterFrame *ours = nullptr;
        for (auto *frame : tag->frameList("POPM")) {
            auto *popm = dynamic_cast<ID3v2::PopularimeterFrame *>(frame);
            if (popm && popm->email().isEmpty()) { ours = popm; break; }
        }
        const int rating = t.rating < 0 ? 0 : (t.rating > 5 ? 5 : t.rating);
        if (rating == 0) {
            if (ours) tag->removeFrame(ours);
        } else {
            if (!ours) { ours = new ID3v2::PopularimeterFrame(); tag->addFrame(ours); }
            ours->setRating(rating * 51);
        }
    }
    if (t.fields & SILLON_LYRICS) {
        // Les paroles sont le premier cadre USLT sans description, celui que Sillon lit : il garde sa langue.
        // Les autres (une traduction, des paroles d'un autre logiciel) restent.
        ID3v2::UnsynchronizedLyricsFrame *ours = nullptr;
        for (auto *frame : tag->frameList("USLT")) {
            auto *uslt = dynamic_cast<ID3v2::UnsynchronizedLyricsFrame *>(frame);
            if (uslt && uslt->description().isEmpty()) { ours = uslt; break; }
        }
        if (!filled(t.lyrics)) {
            if (ours) tag->removeFrame(ours);
        } else {
            if (!ours) {
                ours = new ID3v2::UnsynchronizedLyricsFrame(String::UTF16);
                ours->setLanguage("eng");
                tag->addFrame(ours);
            }
            ours->setTextEncoding(String::UTF16);
            ours->setText(text(t.lyrics));
        }
    }
    if (t.fields & SILLON_CUSTOM) {
        for (int i = 0; i < t.customCount; i++) {
            if (filled(t.customNames[i])) setCustomFrame(tag, text(t.customNames[i]), text(t.customValues[i]));
        }
    }
}

void writeID3v2(ID3v2::Tag *tag, const SillonTags &t) {
    writeID3v2Extras(tag, t);
    if (t.fields & SILLON_TITLE) setFrame(tag, "TIT2", text(t.title));
    if (t.fields & SILLON_ARTIST) setFrame(tag, "TPE1", text(t.artist));
    if (t.fields & SILLON_ALBUM_ARTIST) setFrame(tag, "TPE2", text(t.albumArtist));
    if (t.fields & SILLON_ALBUM) setFrame(tag, "TALB", text(t.album));
    if (t.fields & SILLON_COMPOSER) setFrame(tag, "TCOM", text(t.composer));
    if (t.fields & SILLON_GENRE) setFrame(tag, "TCON", text(t.genre));
    if (t.fields & SILLON_GROUPING) {
        // Le groupement a plusieurs noms selon le logiciel : on n'en garde qu'un.
        tag->removeFrames("GRP1");
        removeCustomFrames(tag, "GROUPING", "GROUPING");
        setFrame(tag, "TIT1", text(t.grouping));
    }
    // Une date complète (2016-05-03) reste telle quelle tant que l'année ne change pas.
    // TagLib convertit TDRC en TYER à l'enregistrement en ID3v2.3.
    if ((t.fields & SILLON_YEAR) && yearChanged(tag, t)) {
        tag->removeFrames("TYER");
        setFrame(tag, "TDRC", number(t.year));
    }
    if (t.fields & SILLON_TRACK) setFrame(tag, "TRCK", numberAndTotal(t.trackNumber, t.trackCount));
    if (t.fields & SILLON_DISC) setFrame(tag, "TPOS", numberAndTotal(t.discNumber, t.discCount));
    if (t.fields & SILLON_COMPILATION) {
        removeCustomFrames(tag, "COMPILATION", "TCMP");
        setFrame(tag, "TCMP", t.isCompilation ? String("1") : String());
    }

    if (t.fields & SILLON_LABEL) setFrame(tag, "TPUB", text(t.label));
    if (t.fields & SILLON_CATALOG) {
        // Pas de cadre officiel pour le numéro de catalogue : le cadre personnalisé que tous les logiciels lisent.
        removeCustomFrames(tag, "CATALOGNUMBER", "CATALOG #");
        if (filled(t.catalogNumber)) {
            auto *frame = new ID3v2::UserTextIdentificationFrame(String::UTF16);
            frame->setDescription("CATALOGNUMBER");
            frame->setText(text(t.catalogNumber));
            tag->addFrame(frame);
        }
    }

    if (t.fields & SILLON_COMMENTS) {
        // Le commentaire est le cadre COMM sans description : les autres (iTunNORM…) restent.
        const auto comments = tag->frameList("COMM");
        for (auto *frame : comments) {
            auto *comment = dynamic_cast<ID3v2::CommentsFrame *>(frame);
            if (comment && comment->description().isEmpty()) tag->removeFrame(frame);
        }
        if (filled(t.comments)) {
            auto *frame = new ID3v2::CommentsFrame(String::UTF16);
            frame->setLanguage("eng");
            frame->setText(text(t.comments));
            tag->addFrame(frame);
        }
    }
}

/// Les champs que partagent les vieux tags ID3v1 et le bloc INFO des WAV.
void writeBasic(Tag *tag, const SillonTags &t) {
    if (t.fields & SILLON_TITLE) tag->setTitle(text(t.title));
    if (t.fields & SILLON_ARTIST) tag->setArtist(text(t.artist));
    if (t.fields & SILLON_ALBUM) tag->setAlbum(text(t.album));
    if (t.fields & SILLON_COMMENTS) tag->setComment(text(t.comments));
    if (t.fields & SILLON_GENRE) tag->setGenre(text(t.genre));
    if (t.fields & SILLON_YEAR) tag->setYear(t.year > 0 ? t.year : 0);
    if (t.fields & SILLON_TRACK) tag->setTrack(t.trackNumber > 0 ? t.trackNumber : 0);
}

/// Les fichiers qui ne sont pas du son (ou trop abîmés) n'ont pas de fréquence d'échantillonnage.
bool isAudio(const File &file) {
    return file.isValid() && file.audioProperties() && file.audioProperties()->sampleRate() > 0;
}

bool writeMP3(const char *path, const SillonTags &t) {
    MPEG::File file(path);
    if (!isAudio(file)) return false;
    writeID3v2(file.ID3v2Tag(true), t);
    // Un tag ID3v1 présent dans le fichier est tenu à jour ; on n'en crée pas.
    int tags = MPEG::File::ID3v2;
    if (file.hasID3v1Tag()) {
        writeBasic(file.ID3v1Tag(), t);
        tags |= MPEG::File::ID3v1;
    }
    return file.save(tags, MPEG::File::StripNone, ID3v2::v3, MPEG::File::DoNotDuplicate);
}

bool writeAIFF(const char *path, const SillonTags &t) {
    RIFF::AIFF::File file(path);
    if (!isAudio(file)) return false;
    writeID3v2(file.tag(), t);
    return file.save(ID3v2::v3);
}

bool writeWAV(const char *path, const SillonTags &t) {
    RIFF::WAV::File file(path);
    if (!isAudio(file)) return false;
    // Un WAV qui n'a qu'un bloc INFO reçoit un bloc ID3, que les logiciels lisent en premier : il part des infos du
    // bloc INFO, sinon le titre et l'album disparaîtraient pour eux.
    if (!file.hasID3v2Tag() && file.hasInfoTag()) file.ID3v2Tag()->setProperties(file.InfoTag()->properties());
    writeID3v2(file.ID3v2Tag(), t);
    // Le bloc INFO, que rekordbox lit seul, est écrit ensuite par Sillon lui-même (`WAVInfo`, en Swift) : TagLib
    // abîmerait les données que Traktor y range (« NITR »).
    const int tags = RIFF::WAV::File::ID3v2;
    return file.save(static_cast<RIFF::WAV::File::TagTypes>(tags), RIFF::WAV::File::StripNone, ID3v2::v3);
}

/// Recopie tels quels, à l'octet près, tous les atomes d'un M4A que Sillon ne modifie pas.
/// TagLib seul en perdrait certains à l'enregistrement : ceux qu'il ne sait pas relire (données
/// de Traktor, atomes inconnus), ceux qu'il ne sait pas réécrire, et les doublons.
class KeepingItemFactory : public MP4::ItemFactory {
public:
    std::pair<String, MP4::Item> parseItem(const MP4::Atom *atom, const ByteVector &data) const override {
        auto parsed = MP4::ItemFactory::parseItem(atom, data);
        if (atom->name() == "stem") return parsed;
        const ByteVector bytes = ByteVector::fromUInt(data.size() + 8) + atom->name() + data;
        if (parsed.second.isValid() && !raw.contains(parsed.first)) {
            raw[parsed.first] = bytes;
            return parsed;
        }
        // Illisible ou en double : l'atome est gardé sous un nom à part.
        const String name = String(keptName, String::UTF8) + String::number(static_cast<int>(raw.size()));
        raw[name] = bytes;
        ByteVectorList list;
        list.append(bytes);
        return {name, MP4::Item(list)};
    }

    ByteVector renderItem(const String &name, const MP4::Item &item) const override {
        if (raw.contains(name) && !changed.contains(name)) return raw[name];
        return MP4::ItemFactory::renderItem(name, item);
    }

    /// À appeler pour chaque atome que Sillon écrit ou retire.
    void willChange(const char *name) { changed[name] = true; }

private:
    /// Un nom qu'aucun atome ne peut porter, et qui range ces atomes après tous les autres :
    /// certains lecteurs s'arrêtent au premier atome qu'ils ne comprennent pas.
    static constexpr const char *keptName = "\xEF\xBF\xBDsillon:";
    mutable Map<String, ByteVector> raw;
    Map<String, bool> changed;
};

bool writeM4A(const char *path, const SillonTags &t) {
    KeepingItemFactory factory;
    MP4::File file(path, true, AudioProperties::Average, &factory);
    if (!isAudio(file)) return false;
    MP4::Tag *tag = file.tag();
    auto set = [tag, &t, &factory](unsigned int field, const char *key, const MP4::Item &item) {
        if (!(t.fields & field)) return;
        factory.willChange(key);
        if (item.isValid()) tag->setItem(key, item);
        else tag->removeItem(key);
    };
    auto textItem = [](const String &value) { return value.isEmpty() ? MP4::Item() : MP4::Item(StringList(value)); };
    auto pairItem = [](int number, int total) { return number > 0 ? MP4::Item(number, total > 0 ? total : 0) : MP4::Item(); };
    set(SILLON_TITLE, "\251nam", textItem(text(t.title)));
    set(SILLON_ARTIST, "\251ART", textItem(text(t.artist)));
    set(SILLON_ALBUM_ARTIST, "aART", textItem(text(t.albumArtist)));
    set(SILLON_ALBUM, "\251alb", textItem(text(t.album)));
    set(SILLON_COMPOSER, "\251wrt", textItem(text(t.composer)));
    set(SILLON_GENRE, "\251gen", textItem(text(t.genre)));
    // Le genre numérique des vieux fichiers iTunes cède la place à celui en texte.
    set(SILLON_GENRE, "gnre", MP4::Item());
    set(SILLON_GROUPING, "\251grp", textItem(text(t.grouping)));
    set(SILLON_COMMENTS, "\251cmt", textItem(text(t.comments)));
    if (yearChanged(tag, t)) set(SILLON_YEAR, "\251day", textItem(number(t.year)));
    set(SILLON_TRACK, "trkn", pairItem(t.trackNumber, t.trackCount));
    set(SILLON_DISC, "disk", pairItem(t.discNumber, t.discCount));
    set(SILLON_COMPILATION, "cpil", t.isCompilation ? MP4::Item(true) : MP4::Item());
    set(SILLON_LABEL, "----:com.apple.iTunes:LABEL", textItem(text(t.label)));
    set(SILLON_CATALOG, "----:com.apple.iTunes:CATALOGNUMBER", textItem(text(t.catalogNumber)));
    set(SILLON_BPM, "tmpo", t.bpm > 0 ? MP4::Item(static_cast<int>(std::lround(t.bpm))) : MP4::Item());
    set(SILLON_KEY, "----:com.apple.iTunes:initialkey", textItem(text(t.key)));
    set(SILLON_REMIXER, "----:com.apple.iTunes:REMIXER", textItem(text(t.remixer)));
    set(SILLON_MIX_NAME, "----:com.apple.iTunes:SUBTITLE", textItem(text(t.mixName)));
    set(SILLON_FEATURING, "----:com.apple.iTunes:FEATURING", textItem(text(t.featuring)));
    set(SILLON_LYRICS, "\251lyr", textItem(text(t.lyrics)));
    set(SILLON_RATING, "----:com.apple.iTunes:RATING", textItem(t.rating > 0 ? number(t.rating * 20) : String()));
    set(SILLON_LOVED, "----:com.apple.iTunes:LOVED", textItem(t.isLoved ? String("1") : String()));
    if (t.fields & SILLON_CUSTOM) {
        for (int i = 0; i < t.customCount; i++) {
            if (!filled(t.customNames[i])) continue;
            const String key = "----:com.apple.iTunes:" + text(t.customNames[i]);
            factory.willChange(key.toCString(true));
            const String value = text(t.customValues[i]);
            if (value.isEmpty()) tag->removeItem(key); else tag->setItem(key, MP4::Item(StringList(value)));
        }
    }
    return file.save();
}

/// Les commentaires Vorbis : ceux des FLAC, des Ogg Vorbis et des Opus.
void writeXiph(Ogg::XiphComment *tag, const SillonTags &t) {
    auto set = [tag, &t](unsigned int field, const char *key, const String &value) {
        if (!(t.fields & field)) return;
        tag->removeFields(key);
        if (!value.isEmpty()) tag->addField(key, value, true);
    };
    set(SILLON_TITLE, "TITLE", text(t.title));
    set(SILLON_ARTIST, "ARTIST", text(t.artist));
    set(SILLON_ALBUM_ARTIST, "ALBUMARTIST", text(t.albumArtist));
    set(SILLON_ALBUM, "ALBUM", text(t.album));
    set(SILLON_COMPOSER, "COMPOSER", text(t.composer));
    set(SILLON_GENRE, "GENRE", text(t.genre));
    set(SILLON_GROUPING, "GROUPING", text(t.grouping));
    // Le commentaire s'écrit sous un seul nom, pour que les deux ne se contredisent pas.
    set(SILLON_COMMENTS, "DESCRIPTION", String());
    set(SILLON_COMMENTS, "COMMENT", text(t.comments));
    if (yearChanged(tag, t)) {
        set(SILLON_YEAR, "DATE", number(t.year));
        set(SILLON_YEAR, "YEAR", String());
    }
    // Le total s'écrit sous un seul nom (TRACKTOTAL), pas sous sa variante TOTALTRACKS.
    set(SILLON_TRACK, "TRACKNUMBER", number(t.trackNumber));
    set(SILLON_TRACK, "TRACKTOTAL", t.trackNumber > 0 ? number(t.trackCount) : String());
    set(SILLON_TRACK, "TOTALTRACKS", String());
    set(SILLON_DISC, "DISCNUMBER", number(t.discNumber));
    set(SILLON_DISC, "DISCTOTAL", t.discNumber > 0 ? number(t.discCount) : String());
    set(SILLON_DISC, "TOTALDISCS", String());
    set(SILLON_COMPILATION, "COMPILATION", t.isCompilation ? String("1") : String());
    set(SILLON_LABEL, "LABEL", text(t.label));
    set(SILLON_CATALOG, "CATALOGNUMBER", text(t.catalogNumber));
    set(SILLON_BPM, "BPM", bpmText(t.bpm));
    set(SILLON_KEY, "INITIALKEY", text(t.key));
    set(SILLON_REMIXER, "REMIXER", text(t.remixer));
    set(SILLON_MIX_NAME, "SUBTITLE", text(t.mixName));
    set(SILLON_FEATURING, "FEATURING", text(t.featuring));
    set(SILLON_LYRICS, "LYRICS", text(t.lyrics));
    set(SILLON_RATING, "RATING", t.rating > 0 ? number(t.rating * 20) : String());
    set(SILLON_LOVED, "LOVED", t.isLoved ? String("1") : String());
    if (t.fields & SILLON_CUSTOM) {
        for (int i = 0; i < t.customCount; i++) {
            if (!filled(t.customNames[i])) continue;
            const String key = text(t.customNames[i]).upper();
            tag->removeFields(key);
            const String value = text(t.customValues[i]);
            if (!value.isEmpty()) tag->addField(key, value, true);
        }
    }
}

bool writeFLAC(const char *path, const SillonTags &t) {
    FLAC::File file(path);
    if (!isAudio(file)) return false;
    writeXiph(file.xiphComment(true), t);
    return file.save();
}

/// Ogg Vorbis et Opus.
template <typename F>
bool writeOgg(const char *path, const SillonTags &t) {
    F file(path);
    if (!isAudio(file)) return false;
    writeXiph(file.tag(), t);
    return file.save();
}

bool writeDSF(const char *path, const SillonTags &t) {
    DSF::File file(path);
    if (!isAudio(file)) return false;
    writeID3v2(file.tag(), t);
    return file.save();
}

/// Le tag APE des Monkey's Audio, WavPack et Musepack. Ses autres éléments (pochette, gain…) ne bougent pas.
template <typename F>
bool writeAPE(const char *path, const SillonTags &t) {
    F file(path);
    if (!isAudio(file)) return false;
    APE::Tag *tag = file.APETag(true);
    auto set = [tag, &t](unsigned int field, const char *key, const String &value) {
        if (!(t.fields & field)) return;
        tag->removeItem(key);
        if (!value.isEmpty()) tag->addValue(key, value, true);
    };
    set(SILLON_TITLE, "Title", text(t.title));
    set(SILLON_ARTIST, "Artist", text(t.artist));
    // Un même champ a plusieurs noms selon le logiciel : on n'en garde qu'un, sinon l'ancien contredirait le nouveau.
    set(SILLON_ALBUM_ARTIST, "album_artist", String());
    set(SILLON_ALBUM_ARTIST, "AlbumArtist", String());
    set(SILLON_ALBUM_ARTIST, "Album Artist", text(t.albumArtist));
    set(SILLON_ALBUM, "Album", text(t.album));
    set(SILLON_COMPOSER, "Composer", text(t.composer));
    set(SILLON_GENRE, "Genre", text(t.genre));
    set(SILLON_GROUPING, "Grouping", text(t.grouping));
    set(SILLON_COMMENTS, "Comment", text(t.comments));
    // L'année peut aussi être rangée sous « Date », que TagLib ne regarde pas.
    const bool hasDate = tag->itemListMap().contains("DATE");
    if (yearChanged(tag, t) || (hasDate && tag->itemListMap()["DATE"].toString().substr(0, 4).toInt() != (t.year > 0 ? t.year : 0))) {
        set(SILLON_YEAR, "Date", String());
        set(SILLON_YEAR, "Year", number(t.year));
    }
    set(SILLON_TRACK, "Track", numberAndTotal(t.trackNumber, t.trackCount));
    set(SILLON_DISC, "Disc", numberAndTotal(t.discNumber, t.discCount));
    set(SILLON_COMPILATION, "Compilation", t.isCompilation ? String("1") : String());
    set(SILLON_LABEL, "Label", text(t.label));
    set(SILLON_CATALOG, "CatalogNumber", text(t.catalogNumber));
    set(SILLON_BPM, "BPM", bpmText(t.bpm));
    set(SILLON_KEY, "INITIALKEY", text(t.key));
    set(SILLON_REMIXER, "REMIXER", text(t.remixer));
    set(SILLON_MIX_NAME, "SUBTITLE", text(t.mixName));
    set(SILLON_FEATURING, "FEATURING", text(t.featuring));
    set(SILLON_LYRICS, "LYRICS", text(t.lyrics));
    set(SILLON_RATING, "RATING", t.rating > 0 ? number(t.rating * 20) : String());
    set(SILLON_LOVED, "LOVED", t.isLoved ? String("1") : String());
    if (t.fields & SILLON_CUSTOM) {
        for (int i = 0; i < t.customCount; i++) {
            if (!filled(t.customNames[i])) continue;
            const String key = text(t.customNames[i]);
            tag->removeItem(key);
            if (filled(t.customValues[i])) tag->addValue(key, text(t.customValues[i]), true);
        }
    }
    return file.save();
}

bool writeWMA(const char *path, const SillonTags &t) {
    ASF::File file(path);
    if (!isAudio(file)) return false;
    ASF::Tag *tag = file.tag();
    auto set = [tag, &t](unsigned int field, const char *key, const String &value) {
        if (!(t.fields & field)) return;
        tag->removeItem(key);
        if (!value.isEmpty()) tag->setAttribute(key, ASF::Attribute(value));
    };
    // Titre, artiste et commentaire ont leur place à part dans un WMA.
    if (t.fields & SILLON_TITLE) tag->setTitle(text(t.title));
    if (t.fields & SILLON_ARTIST) tag->setArtist(text(t.artist));
    if (t.fields & SILLON_COMMENTS) tag->setComment(text(t.comments));
    // Certains logiciels (FFmpeg) les rangent aussi parmi les autres infos, sous ces noms : ces doubles sont retirés,
    // sinon l'ancienne valeur contredirait la nouvelle.
    for (const char *key : {"title", "Title"}) set(SILLON_TITLE, key, String());
    for (const char *key : {"Author", "artist"}) set(SILLON_ARTIST, key, String());
    for (const char *key : {"Description", "comment"}) set(SILLON_COMMENTS, key, String());
    set(SILLON_ALBUM_ARTIST, "WM/AlbumArtist", text(t.albumArtist));
    set(SILLON_ALBUM, "WM/AlbumTitle", text(t.album));
    set(SILLON_COMPOSER, "WM/Composer", text(t.composer));
    set(SILLON_GENRE, "WM/Genre", text(t.genre));
    set(SILLON_GROUPING, "WM/ContentGroupDescription", text(t.grouping));
    // L'année peut aussi être rangée sous « date », que TagLib ne regarde pas.
    int otherYear = -1;
    for (const char *key : {"date", "year"}) {
        if (tag->contains(key) && !tag->attribute(key).isEmpty()) otherYear = tag->attribute(key).front().toString().substr(0, 4).toInt();
    }
    if (yearChanged(tag, t) || (otherYear >= 0 && otherYear != (t.year > 0 ? t.year : 0))) {
        for (const char *key : {"date", "year"}) set(SILLON_YEAR, key, String());
        set(SILLON_YEAR, "WM/Year", number(t.year));
    }
    // Windows attend un simple numéro de piste : le total va à part.
    set(SILLON_TRACK, "WM/TrackNumber", number(t.trackNumber));
    set(SILLON_TRACK, "TotalTracks", t.trackNumber > 0 ? number(t.trackCount) : String());
    set(SILLON_DISC, "WM/PartOfSet", numberAndTotal(t.discNumber, t.discCount));
    set(SILLON_COMPILATION, "WM/IsCompilation", t.isCompilation ? String("1") : String());
    set(SILLON_LABEL, "WM/Publisher", text(t.label));
    set(SILLON_CATALOG, "WM/CatalogNo", text(t.catalogNumber));
    // Les noms que Windows et TagLib connaissent. La note, le cœur, les invités et les champs à soi n'en ont pas :
    // ils restent dans le catalogue.
    set(SILLON_BPM, "WM/BeatsPerMinute", bpmText(t.bpm));
    set(SILLON_KEY, "WM/InitialKey", text(t.key));
    set(SILLON_REMIXER, "WM/ModifiedBy", text(t.remixer));
    set(SILLON_MIX_NAME, "WM/SubTitle", text(t.mixName));
    set(SILLON_LYRICS, "WM/Lyrics", text(t.lyrics));
    return file.save();
}

/// Pose les infos et les pochettes lues ailleurs dans `file`. Faux si `file` n'est pas du son.
template <typename F>
bool fill(F &file, const PropertyMap &properties, const List<VariantMap> &pictures) {
    if (!isAudio(file)) return false;
    file.setProperties(properties);
    if (!pictures.isEmpty()) file.setComplexProperties("PICTURE", pictures);
    return true;
}

/// Lit les infos et les pochettes d'un fichier. Faux s'il n'est pas du son.
template <typename F>
bool read(const char *path, PropertyMap &properties, List<VariantMap> &pictures) {
    F file(path);
    if (!isAudio(file)) return false;
    properties = file.properties();
    pictures = file.complexProperties("PICTURE");
    return true;
}

}  // namespace

extern "C" int sillon_copy_tags(const char *from, SillonFormat fromFormat, const char *to, SillonFormat toFormat) {
    PropertyMap properties;
    List<VariantMap> pictures;
    bool readable = false;
    switch (fromFormat) {
        case SILLON_MP3: readable = read<MPEG::File>(from, properties, pictures); break;
        case SILLON_AIFF: readable = read<RIFF::AIFF::File>(from, properties, pictures); break;
        case SILLON_WAV: readable = read<RIFF::WAV::File>(from, properties, pictures); break;
        case SILLON_M4A: readable = read<MP4::File>(from, properties, pictures); break;
        case SILLON_FLAC: readable = read<FLAC::File>(from, properties, pictures); break;
        case SILLON_OGG: readable = read<Ogg::Vorbis::File>(from, properties, pictures); break;
        case SILLON_OPUS: readable = read<Ogg::Opus::File>(from, properties, pictures); break;
        case SILLON_WMA: readable = read<ASF::File>(from, properties, pictures); break;
        case SILLON_APE: readable = read<APE::File>(from, properties, pictures); break;
        case SILLON_WAVPACK: readable = read<WavPack::File>(from, properties, pictures); break;
        case SILLON_MUSEPACK: readable = read<MPC::File>(from, properties, pictures); break;
        case SILLON_DSF: readable = read<DSF::File>(from, properties, pictures); break;
    }
    if (!readable) return 0;
    switch (toFormat) {
        case SILLON_MP3: {
            MPEG::File file(to);
            return fill(file, properties, pictures)
                && file.save(MPEG::File::ID3v2, MPEG::File::StripOthers, ID3v2::v3, MPEG::File::DoNotDuplicate);
        }
        case SILLON_AIFF: {
            RIFF::AIFF::File file(to);
            return fill(file, properties, pictures) && file.save(ID3v2::v3);
        }
        case SILLON_WAV: {
            RIFF::WAV::File file(to);
            return fill(file, properties, pictures)
                && file.save(RIFF::WAV::File::ID3v2, RIFF::WAV::File::StripOthers, ID3v2::v3);
        }
        case SILLON_M4A: {
            MP4::File file(to);
            return fill(file, properties, pictures) && file.save();
        }
        case SILLON_FLAC: {
            FLAC::File file(to);
            return fill(file, properties, pictures) && file.save();
        }
        // Le convertisseur n'écrit aucun de ces formats.
        default: return 0;
    }
    return 0;
}

namespace {

/// Pose `cover` comme seule pochette de `file`. Faux si `file` n'est pas du son.
template <typename F>
bool setCover(F &file, const ByteVector &cover) {
    if (!isAudio(file)) return false;
    VariantMap picture;
    picture["data"] = cover;
    picture["mimeType"] = String("image/jpeg");
    picture["pictureType"] = String("Front Cover");
    picture["description"] = String();
    List<VariantMap> pictures;
    pictures.append(picture);
    file.setComplexProperties("PICTURE", pictures);
    return true;
}

}  // namespace

extern "C" int sillon_set_cover(const char *path, SillonFormat format, const unsigned char *jpeg, unsigned int length) {
    const ByteVector cover(reinterpret_cast<const char *>(jpeg), length);
    switch (format) {
        case SILLON_MP3: {
            MPEG::File file(path);
            // Seul le bloc ID3v2 est réécrit : un ID3v1 (qui ne porte pas d'image) reste tel quel.
            return setCover(file, cover) && file.save(MPEG::File::ID3v2, MPEG::File::StripNone, ID3v2::v3, MPEG::File::DoNotDuplicate);
        }
        case SILLON_AIFF: {
            RIFF::AIFF::File file(path);
            return setCover(file, cover) && file.save(ID3v2::v3);
        }
        case SILLON_WAV: {
            RIFF::WAV::File file(path);
            // Un fichier qui n'a que des infos INFO : elles passent aussi dans le bloc ID3 qu'on crée,
            // sinon les logiciels qui lisent l'ID3 en premier ne verraient plus que la pochette.
            // Le bloc INFO (qui ne porte pas d'image) reste tel quel, à l'octet près.
            if (file.hasInfoTag() && !file.hasID3v2Tag()) file.ID3v2Tag()->setProperties(file.InfoTag()->properties());
            return setCover(file, cover) && file.save(RIFF::WAV::File::ID3v2, RIFF::WAV::File::StripNone, ID3v2::v3);
        }
        case SILLON_M4A: {
            MP4::File file(path);
            return setCover(file, cover) && file.save();
        }
        case SILLON_FLAC: {
            FLAC::File file(path);
            return setCover(file, cover) && file.save();
        }
        case SILLON_OGG: {
            Ogg::Vorbis::File file(path);
            return setCover(file, cover) && file.save();
        }
        case SILLON_OPUS: {
            Ogg::Opus::File file(path);
            return setCover(file, cover) && file.save();
        }
        case SILLON_WMA: {
            ASF::File file(path);
            return setCover(file, cover) && file.save();
        }
        case SILLON_APE: {
            APE::File file(path);
            file.APETag(true);
            return setCover(file, cover) && file.save();
        }
        case SILLON_WAVPACK: {
            WavPack::File file(path);
            file.APETag(true);
            return setCover(file, cover) && file.save();
        }
        case SILLON_MUSEPACK: {
            MPC::File file(path);
            file.APETag(true);
            return setCover(file, cover) && file.save();
        }
        case SILLON_DSF: {
            DSF::File file(path);
            return setCover(file, cover) && file.save();
        }
    }
    return 0;
}

namespace {

template <typename F>
unsigned char *readCover(const char *path, unsigned int *length) {
    F file(path);
    if (!isAudio(file)) return nullptr;
    const List<VariantMap> pictures = file.complexProperties("PICTURE");
    if (pictures.isEmpty()) return nullptr;
    const ByteVector data = pictures.front().value("data").toByteVector();
    if (data.isEmpty()) return nullptr;
    auto *bytes = static_cast<unsigned char *>(malloc(data.size()));
    if (!bytes) return nullptr;
    memcpy(bytes, data.data(), data.size());
    *length = data.size();
    return bytes;
}

}  // namespace

namespace {

/// Sans lire les propriétés audio ni copier l'image : on ne regarde que si le fichier en porte une.
template <typename F>
int hasCover(const char *path) {
    F file(path, false);
    return file.isValid() && file.complexPropertyKeys().contains("PICTURE");
}

}  // namespace

extern "C" int sillon_has_cover(const char *path, SillonFormat format) {
    switch (format) {
        case SILLON_MP3: return hasCover<MPEG::File>(path);
        case SILLON_AIFF: return hasCover<RIFF::AIFF::File>(path);
        case SILLON_WAV: return hasCover<RIFF::WAV::File>(path);
        case SILLON_M4A: return hasCover<MP4::File>(path);
        case SILLON_FLAC: return hasCover<FLAC::File>(path);
        case SILLON_OGG: return hasCover<Ogg::Vorbis::File>(path);
        case SILLON_OPUS: return hasCover<Ogg::Opus::File>(path);
        case SILLON_WMA: return hasCover<ASF::File>(path);
        case SILLON_APE: return hasCover<APE::File>(path);
        case SILLON_WAVPACK: return hasCover<WavPack::File>(path);
        case SILLON_MUSEPACK: return hasCover<MPC::File>(path);
        case SILLON_DSF: return hasCover<DSF::File>(path);
    }
    return 0;
}

extern "C" unsigned char *sillon_read_cover(const char *path, SillonFormat format, unsigned int *length) {
    switch (format) {
        case SILLON_MP3: return readCover<MPEG::File>(path, length);
        case SILLON_AIFF: return readCover<RIFF::AIFF::File>(path, length);
        case SILLON_WAV: return readCover<RIFF::WAV::File>(path, length);
        case SILLON_M4A: return readCover<MP4::File>(path, length);
        case SILLON_FLAC: return readCover<FLAC::File>(path, length);
        case SILLON_OGG: return readCover<Ogg::Vorbis::File>(path, length);
        case SILLON_OPUS: return readCover<Ogg::Opus::File>(path, length);
        case SILLON_WMA: return readCover<ASF::File>(path, length);
        case SILLON_APE: return readCover<APE::File>(path, length);
        case SILLON_WAVPACK: return readCover<WavPack::File>(path, length);
        case SILLON_MUSEPACK: return readCover<MPC::File>(path, length);
        case SILLON_DSF: return readCover<DSF::File>(path, length);
    }
    return nullptr;
}

namespace {

/// La note du cadre POPM de Sillon (sans adresse), ou à défaut du premier : 0 à 255, -1 s'il n'y en a pas.
int popmRating(ID3v2::Tag *tag) {
    if (!tag) return -1;
    int first = -1;
    for (auto *frame : tag->frameList("POPM")) {
        auto *popm = dynamic_cast<ID3v2::PopularimeterFrame *>(frame);
        if (!popm) continue;
        if (popm->email().isEmpty()) return popm->rating();
        if (first < 0) first = popm->rating();
    }
    return first;
}

template <typename F>
bool readProperties(F &file, PropertyMap &properties) {
    if (!file.isValid()) return false;
    properties = file.properties();
    return true;
}

}  // namespace

extern "C" char *sillon_read_properties(const char *path, SillonFormat format) {
    PropertyMap properties;
    int popm = -1;
    bool readable = false;
    switch (format) {
        case SILLON_MP3: { MPEG::File f(path); readable = readProperties(f, properties); if (readable) popm = popmRating(f.ID3v2Tag()); break; }
        case SILLON_AIFF: { RIFF::AIFF::File f(path); readable = readProperties(f, properties); if (readable) popm = popmRating(f.tag()); break; }
        case SILLON_WAV: { RIFF::WAV::File f(path); readable = readProperties(f, properties); if (readable && f.hasID3v2Tag()) popm = popmRating(f.ID3v2Tag()); break; }
        case SILLON_DSF: { DSF::File f(path); readable = readProperties(f, properties); if (readable) popm = popmRating(f.tag()); break; }
        case SILLON_M4A: { MP4::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_FLAC: { FLAC::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_OGG: { Ogg::Vorbis::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_OPUS: { Ogg::Opus::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_WMA: { ASF::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_APE: { APE::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_WAVPACK: { WavPack::File f(path); readable = readProperties(f, properties); break; }
        case SILLON_MUSEPACK: { MPC::File f(path); readable = readProperties(f, properties); break; }
    }
    if (!readable) return nullptr;
    std::string out;
    for (const auto &[key, values] : properties) {
        if (values.isEmpty()) continue;
        out += key.to8Bit(true) + "\x1F" + values.front().to8Bit(true) + "\x1E";
    }
    if (popm >= 0) out += "POPM\x1F" + std::to_string(popm) + "\x1E";
    char *result = static_cast<char *>(std::malloc(out.size() + 1));
    if (result) std::memcpy(result, out.c_str(), out.size() + 1);
    return result;
}

extern "C" int sillon_write_tags(const char *path, SillonFormat format, const SillonTags *tags) {
    switch (format) {
        case SILLON_MP3: return writeMP3(path, *tags);
        case SILLON_AIFF: return writeAIFF(path, *tags);
        case SILLON_WAV: return writeWAV(path, *tags);
        case SILLON_M4A: return writeM4A(path, *tags);
        case SILLON_FLAC: return writeFLAC(path, *tags);
        case SILLON_OGG: return writeOgg<Ogg::Vorbis::File>(path, *tags);
        case SILLON_OPUS: return writeOgg<Ogg::Opus::File>(path, *tags);
        case SILLON_WMA: return writeWMA(path, *tags);
        case SILLON_APE: return writeAPE<APE::File>(path, *tags);
        case SILLON_WAVPACK: return writeAPE<WavPack::File>(path, *tags);
        case SILLON_MUSEPACK: return writeAPE<MPC::File>(path, *tags);
        case SILLON_DSF: return writeDSF(path, *tags);
    }
    return 0;
}
