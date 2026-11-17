#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "FFPlayer.h"
#import "FormatProbe.h"
#import "HelpWindow.h"

#include <audioproperties.h>
#include <fileref.h>
#include <tag.h>
#include <tbytevector.h>
#include <tvariant.h>

#include <tpropertymap.h>
#include <tstringlist.h>

#include <copyfile.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <random>
#include <vector>

namespace {

NSString* const kAudioPasteboardType = @"org.tianwang.mplayer.audio-files";
NSString* const kDefaultsRawRate = @"RawSampleRate";
NSString* const kDefaultsRawChannels = @"RawChannels";
NSString* const kDefaultsRawBits = @"RawBits";
NSString* const kDefaultsVolume = @"Volume";
NSString* const kDefaultsMode = @"PlaybackMode";
NSString* const kDefaultsMSapPath = @"MSapPath";
NSString* const kDefaultsSelectedPlaylist = @"SelectedPlaylist";
NSString* const kDefaultsLastPlaylist = @"LastPlayedPlaylist";
NSString* const kDefaultsLastTrack = @"LastPlayedTrack";
NSString* const kDefaultsPlaylistMemory = @"PlaylistMemory";
const NSUInteger kMaxPlaylistMemory = 200;
NSString* const kDefaultsPlaylistOrder = @"PlaylistOrder";
NSString* const kDefaultsTheme = @"Theme";
NSString* const kDefaultsAccent = @"Accent";
NSString* const kDefaultsInfoExpanded = @"InfoExpanded";
NSString* const kDefaultsShowLyrics = @"ShowLyrics";
NSString* const kDefaultsNetEaseLyrics = @"NetEaseLyrics";
NSString* const kDefaultsInfoPanelHeight = @"InfoPanelHeight";

NSArray<NSString*>* themeNames()
{
    return @[@"System", @"Light", @"Dark"];
}

NSArray<NSString*>* accentNames()
{
    return @[@"Blue", @"Green", @"Red", @"Purple", @"Grey"];
}

NSColor* accentColor()
{
    NSString* scheme = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsAccent];
    NSUInteger index = [accentNames() indexOfObject:scheme];
    if (index == NSNotFound) index = 0;
    return @[NSColor.systemBlueColor, NSColor.systemGreenColor, NSColor.systemRedColor,
             NSColor.systemPurpleColor, NSColor.systemGrayColor][index];
}

// Tests point this at a scratch folder so they never touch ~/.mplayer.
NSString* gLibraryDirectoryOverride = nil;

NSString* libraryDirectory()
{
    NSString* home = NSHomeDirectory();
    NSString* path = gLibraryDirectoryOverride ?: [home stringByAppendingPathComponent:@".mplayer"];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:nil];
    return path;
}

// WPlayer's Help Topics with MPlayer's menus, keys and folders.
NSString* helpMarkup()
{
    return [NSString stringWithFormat:
        @"# MPlayer Help\n"
        @"MPlayer plays your audio files from playlists. Playlists, settings and remembered positions are kept "
        @"in the library folder, %@, and saved as you go. **File ▸ Open Library Folder** shows it in the Finder.\n"
        @"## The window\n"
        @"- **Playlists** (left): **+** creates a playlist. Control-click or right-click a playlist, or use the "
        @"**…** button, to rename, move or delete it. Drag a playlist name to reorder the list.\n"
        @"- **Files** (upper right): **+**, or dragging files in from the Finder, adds files; the pencil edits "
        @"file properties and the refresh icon fetches properties online. The number column is the playing "
        @"order. Drag rows to reorder them.\n"
        @"- **Information** (lower right): title, artist and album, format, path, cover art and lyrics. The "
        @"chevron beside the playing file name folds it away; click that name to jump to the playing file. "
        @"**View ▸ Show File Information** brings it back.\n"
        @"- **Controls** (bottom): previous and next track, five seconds back or forward, stop, play and pause, "
        @"volume and mute, and the position bar for seeking.\n"
        @"Both dividers can be dragged. Each playlist remembers its own selected file and position, so "
        @"switching away and back returns to where you were.\n"
        @"## Playing\n"
        @"Double-click a file to play it. The playback mode decides what happens at the end of a track:\n"
        @"One file only\tPlay the current file once, then stop\n"
        @"In order\tNext file; stop at the end of the list\n"
        @"List loop\tNext file; start again at the end of the list\n"
        @"Shuffle\tEvery file once per cycle, then reshuffle\n"
        @"Random\tA fresh random choice each time; files can repeat\n"
        @"One file loop\tRepeat the current file\n"
        @"Browsing another playlist does not change what is playing.\n"
        @"WAV, MP3, AAC, M4A, AIFF, FLAC and headerless RAW/PCM play through macOS; Ogg, Opus, WMA, MKA and the "
        @"other formats macOS lacks play through the built-in FFmpeg. **MPlayer ▸ Detect Supported Formats** "
        @"lists them all. The RAW sample rate, channels and bits are set in **MPlayer ▸ Settings** (⌘,).\n"
        @"## Files and properties\n"
        @"Control-click or right-click a file, or use the **Track** menu, for **Play**, **Open in MSap**, "
        @"**Reveal in Finder**, **Edit File Properties**, **Fetch Property**, **Move Up**, **Move Down** and "
        @"**Remove from Playlist**. Removing takes the entry off the playlist; the audio file is not deleted.\n"
        @"**Edit File Properties** changes the file name, title, artist and album of one file, or the artist "
        @"and album of several. Only checked fields are written, without re-encoding the audio.\n"
        @"## Lyrics and online lookup\n"
        @"Lyrics come from a .lrc file with the same name as the audio file, or from lyrics embedded in the "
        @"file's tags. Timed lyrics follow the music with the current line in bold. **View ▸ Show Lyrics** "
        @"hides them.\n"
        @"- **Fetch Property** looks up one file: pick a match, choose the fields to write, and preview and "
        @"save a lyrics version.\n"
        @"- The **refresh icon** fetches confident matches for the whole playlist, without renaming files or "
        @"replacing existing lyrics and pictures.\n"
        @"Lookups use LRCLIB for properties and lyrics, and MusicBrainz with the Cover Art Archive for "
        @"pictures. NetEase Cloud Music lyrics can be turned on in **Settings**. Only titles, artists and "
        @"albums are sent; nothing is fetched unless you ask.\n"
        @"## Appearance and MSap\n"
        @"**Settings** chooses Follow system, Light or Dark, and a Blue, Green, Red, Purple or Grey colour "
        @"scheme. **Open in MSap** opens the original file in MSap, found in /Applications or chosen "
        @"in Settings.\n"
        @"## Shortcut keys\n"
        @"### Playing\n"
        @"⌘Space\tPlay or pause (when Spotlight does not use ⌘Space)\n"
        @"⌘.\tStop\n"
        @"⌘[\tPrevious track\n"
        @"⌘]\tNext track\n"
        @"Double-click a file\tPlay that file\n"
        @"### Playlists and files\n"
        @"⌘N\tNew playlist\n"
        @"⌘O\tAdd files\n"
        @"⌘⌫\tRemove the selected files from the playlist\n"
        @"⌘M\tOpen in MSap\n"
        @"⌘R\tReveal in Finder\n"
        @"⌘E\tEdit file properties\n"
        @"⌘F\tFetch property\n"
        @"↑ / ↓\tMove in the playlist or file list; Shift extends the selection\n"
        @"Control-click\tFile or playlist menu\n"
        @"### Application\n"
        @"⌘,\tSettings\n"
        @"⌘?\tThis page\n"
        @"Esc or ⌘W\tClose this page\n"
        @"⌘Q\tQuit MPlayer\n",
        [libraryDirectory() stringByAbbreviatingWithTildeInPath]];
}

BOOL isRawPath(NSString* path)
{
    NSString* extension = path.pathExtension.lowercaseString;
    return [extension isEqualToString:@"raw"] || [extension isEqualToString:@"pcm"];
}

// The detected formats (".mp3"); until startup loads them the built-in list applies.
NSArray<NSString*>* gAudioExtensions = nil;
// Detected formats AVFoundation does not list but the bundled FFmpeg plays; playback routes them to FFmpeg.
NSArray<NSString*>* gFFmpegExtensions = nil;

NSString* dottedExtension(NSString* path)
{
    return [@"." stringByAppendingString:path.pathExtension.lowercaseString ?: @""];
}

// Gates adding files (open panel, drop, Open With, command line).
BOOL isSupportedPath(NSString* path)
{
    return [(gAudioExtensions ?: formatProbeStaticExtensions()) containsObject:dottedExtension(path)];
}

// Saved playlists, lyrics and edits accept every format the probe can report, so tracks stay in the library
// even when their format is no longer detected (playback then reports the error).
BOOL isKnownAudioPath(NSString* path)
{
    static NSSet<NSString*>* extensions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        extensions = [NSSet setWithArray:formatProbeCandidateExtensions()];
    });
    return [extensions containsObject:dottedExtension(path)];
}

// Formats AVFoundation cannot decode; FFmpeg plays them (and anything else AVAudioPlayer rejects).
BOOL needsFFmpeg(NSString* path)
{
    static NSSet<NSString*>* extensions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        extensions = [NSSet setWithArray:@[@"wma", @"ogg", @"oga", @"opus", @"ape", @"wv", @"mpc"]];
    });
    return [extensions containsObject:path.pathExtension.lowercaseString] ||
        [gFFmpegExtensions containsObject:dottedExtension(path)];
}

NSString* nsString(const TagLib::String& value)
{
    return [[NSString alloc] initWithUTF8String:value.toCString(true)] ?: @"";
}

TagLib::String tagString(NSString* value)
{
    return TagLib::String(value.UTF8String ?: "", TagLib::String::UTF8);
}

NSData* frontArtwork(TagLib::FileRef& file)
{
    TagLib::List<TagLib::VariantMap> pictures = file.complexProperties("PICTURE");
    const TagLib::VariantMap* selected = nullptr;
    for (const TagLib::VariantMap& picture : pictures) {
        if (picture.value("pictureType").toString() == "Front Cover") {
            selected = &picture;
            break;
        }
        if (selected == nullptr) selected = &picture;
    }
    if (selected == nullptr) return nil;
    TagLib::ByteVector bytes = selected->value("data").toByteVector();
    return bytes.isEmpty() ? nil : [NSData dataWithBytes:bytes.data() length:bytes.size()];
}

BOOL writeTags(NSString* path, NSString* title, NSString* artist, NSString* album,
               NSData* artwork, NSError** error)
{
    TagLib::FileRef file(path.fileSystemRepresentation, true, TagLib::AudioProperties::Fast);
    if (file.isNull() || file.tag() == nullptr) {
        if (error != nullptr) {
            *error = [NSError errorWithDomain:@"MPlayerMetadata" code:1
                userInfo:@{NSLocalizedDescriptionKey:
                    @"This audio format does not expose writable metadata."}];
        }
        return NO;
    }
    if (title != nil) file.tag()->setTitle(tagString(title));
    if (artist != nil) file.tag()->setArtist(tagString(artist));
    if (album != nil) file.tag()->setAlbum(tagString(album));
    if (artwork != nil) {
        TagLib::ByteVector data(static_cast<const char*>(artwork.bytes), artwork.length);
        const uint8_t* bytes = static_cast<const uint8_t*>(artwork.bytes);
        NSString* mime = artwork.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 &&
            bytes[2] == 0x4e && bytes[3] == 0x47 ? @"image/png" : @"image/jpeg";
        TagLib::List<TagLib::VariantMap> pictures;
        pictures.append({
            {"data", data},
            {"description", TagLib::String("MPlayer cover", TagLib::String::UTF8)},
            {"pictureType", TagLib::String("Front Cover", TagLib::String::UTF8)},
            {"mimeType", tagString(mime)}
        });
        for (const TagLib::VariantMap& picture : file.complexProperties("PICTURE")) {
            if (picture.value("pictureType").toString() != "Front Cover") pictures.append(picture);
        }
        if (!file.setComplexProperties("PICTURE", pictures)) {
            if (error != nullptr) {
                *error = [NSError errorWithDomain:@"MPlayerMetadata" code:3
                    userInfo:@{NSLocalizedDescriptionKey:
                        @"This audio format cannot store embedded cover art."}];
            }
            return NO;
        }
    }
    if (!file.save()) {
        if (error != nullptr) {
            *error = [NSError errorWithDomain:@"MPlayerMetadata" code:2
                userInfo:@{NSLocalizedDescriptionKey:@"The audio file metadata could not be saved."}];
        }
        return NO;
    }
    return YES;
}

NSString* formatTime(NSTimeInterval seconds)
{
    if (!std::isfinite(seconds) || seconds < 0) {
        seconds = 0;
    }
    NSInteger total = static_cast<NSInteger>(seconds);
    if (total >= 3600) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
                                          total / 3600, (total / 60) % 60, total % 60];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", total / 60, total % 60];
}

void putUInt16(NSMutableData* data, uint16_t value)
{
    uint8_t bytes[2] = {
        static_cast<uint8_t>(value & 0xff),
        static_cast<uint8_t>((value >> 8) & 0xff)
    };
    [data appendBytes:bytes length:2];
}

void putUInt32(NSMutableData* data, uint32_t value)
{
    uint8_t bytes[4] = {
        static_cast<uint8_t>(value & 0xff),
        static_cast<uint8_t>((value >> 8) & 0xff),
        static_cast<uint8_t>((value >> 16) & 0xff),
        static_cast<uint8_t>((value >> 24) & 0xff)
    };
    [data appendBytes:bytes length:4];
}

NSData* waveDataForRaw(NSString* path, NSInteger sampleRate, NSInteger channels,
                       NSInteger bits, NSError** error)
{
    NSData* pcm = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:error];
    if (pcm == nil) {
        return nil;
    }
    NSInteger blockAlign = channels * bits / 8;
    if (sampleRate <= 0 || channels < 1 || channels > 2 ||
        (bits != 8 && bits != 16 && bits != 24 && bits != 32) ||
        blockAlign <= 0 || pcm.length % static_cast<NSUInteger>(blockAlign) != 0 ||
        pcm.length > UINT32_MAX - 44) {
        if (error != nullptr) {
            *error = [NSError errorWithDomain:@"MPlayerRaw"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         @"The raw PCM settings do not match this file."}];
        }
        return nil;
    }

    NSMutableData* wave = [NSMutableData dataWithCapacity:44 + pcm.length];
    [wave appendBytes:"RIFF" length:4];
    putUInt32(wave, static_cast<uint32_t>(36 + pcm.length));
    [wave appendBytes:"WAVEfmt " length:8];
    putUInt32(wave, 16);
    putUInt16(wave, 1);
    putUInt16(wave, static_cast<uint16_t>(channels));
    putUInt32(wave, static_cast<uint32_t>(sampleRate));
    putUInt32(wave, static_cast<uint32_t>(sampleRate * blockAlign));
    putUInt16(wave, static_cast<uint16_t>(blockAlign));
    putUInt16(wave, static_cast<uint16_t>(bits));
    [wave appendBytes:"data" length:4];
    putUInt32(wave, static_cast<uint32_t>(pcm.length));
    [wave appendData:pcm];
    return wave;
}

NSTextField* label(NSString* text, CGFloat size, NSFontWeight weight)
{
    NSTextField* field = [NSTextField labelWithString:text ?: @""];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    return field;
}

NSButton* symbolButton(NSString* symbol, NSString* description, id target, SEL action)
{
    NSButton* button = [NSButton buttonWithImage:
        [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:description]
                                     target:target action:action];
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.toolTip = description;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    return button;
}

} // namespace

@interface MPlayerCancellation : NSObject
- (void)cancel;
- (BOOL)isCancelled;
@end

@implementation MPlayerCancellation {
    std::atomic<bool> _cancelled;
}

- (void)cancel
{
    _cancelled = true;
}

- (BOOL)isCancelled
{
    return _cancelled.load();
}

@end

@interface MPlayerSongQuery : NSObject
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* album;
@property(nonatomic) NSTimeInterval duration;
+ (instancetype)queryWithTitle:(NSString*)title artist:(NSString*)artist album:(NSString*)album
                      duration:(NSTimeInterval)duration;
@end

@implementation MPlayerSongQuery

+ (instancetype)queryWithTitle:(NSString*)title artist:(NSString*)artist album:(NSString*)album
                      duration:(NSTimeInterval)duration
{
    MPlayerSongQuery* query = [[MPlayerSongQuery alloc] init];
    query.title = title ?: @"";
    query.artist = artist ?: @"";
    query.album = album ?: @"";
    query.duration = duration;
    return query;
}

@end

@interface MPlayerSongCandidate : NSObject
@property(nonatomic) long long identifier;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* album;
@property(nonatomic) NSTimeInterval duration;
@property(nonatomic, copy) NSString* syncedLyrics;
@property(nonatomic, copy) NSString* plainLyrics;
@property(nonatomic) BOOL instrumental;
// Found through the optional NetEase Cloud Music search instead of LRCLIB.
@property(nonatomic) BOOL netEase;
@property(nonatomic, readonly) NSString* lyricsText;
@property(nonatomic, readonly) NSString* lyricsKind;
@end

@implementation MPlayerSongCandidate

- (instancetype)init
{
    self = [super init];
    if (self) {
        _title = @"";
        _artist = @"";
        _album = @"";
        _syncedLyrics = @"";
        _plainLyrics = @"";
    }
    return self;
}

- (NSString*)lyricsText
{
    return self.syncedLyrics.length > 0 ? self.syncedLyrics : self.plainLyrics;
}

- (NSString*)lyricsKind
{
    return self.syncedLyrics.length > 0 ? @"Timed lyrics" :
        self.plainLyrics.length > 0 ? @"Plain lyrics" : @"No lyrics";
}

@end

@interface MPlayerSongMatch : NSObject
@property(nonatomic, strong) MPlayerSongCandidate* song;
@property(nonatomic) double score;
@end

@implementation MPlayerSongMatch
@end

@protocol MPlayerSongLookup <NSObject>
// Both methods block; call them from a worker thread.
- (NSArray<MPlayerSongMatch*>*)searchSongs:(MPlayerSongQuery*)query
                              cancellation:(MPlayerCancellation*)cancellation
                                     error:(NSError**)error;
// Returns nil without an error when no confident release has a front cover.
- (NSData*)coverForSong:(MPlayerSongCandidate*)song
           cancellation:(MPlayerCancellation*)cancellation
                  error:(NSError**)error;
@optional
// The services that receive the song names, for the privacy notes; LRCLIB when not implemented.
- (NSString*)providers;
@end

@interface MPlayerMetadataEdit : NSObject
@property(nonatomic, copy) NSString* fileName;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* album;
@property(nonatomic, copy) NSString* lyrics;
@property(nonatomic, copy) NSData* artwork;
@property(nonatomic) BOOL replaceLyrics;
@property(nonatomic) BOOL replaceArtwork;
@property(nonatomic, readonly) BOOL hasTags;
@end

@implementation MPlayerMetadataEdit

- (BOOL)hasTags
{
    return self.title != nil || self.artist != nil || self.album != nil || self.artwork != nil;
}

@end

@interface MPlayerEditedFile : NSObject
@property(nonatomic, copy) NSString* originalPath;
@property(nonatomic, copy) NSString* filePath;
@property(nonatomic) unsigned long long size;
@end

@implementation MPlayerEditedFile
@end

namespace {

const NSUInteger kMaximumLyricsBytes = 2 * 1024 * 1024;
const NSUInteger kMaximumLyricLines = 10000;

NSError* mplayerError(NSString* domain, NSInteger code, NSString* message)
{
    return [NSError errorWithDomain:domain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Unknown error."}];
}

NSString* trimmed(NSString* value)
{
    return [value ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

std::u32string codePoints(NSString* value)
{
    std::u32string result;
    NSUInteger length = value.length;
    for (NSUInteger index = 0; index < length; ++index) {
        unichar high = [value characterAtIndex:index];
        if (CFStringIsSurrogateHighCharacter(high) && index + 1 < length) {
            unichar low = [value characterAtIndex:index + 1];
            if (CFStringIsSurrogateLowCharacter(low)) {
                result.push_back(static_cast<char32_t>(CFStringGetLongCharacterForSurrogatePair(high, low)));
                ++index;
                continue;
            }
        }
        result.push_back(high);
    }
    return result;
}

NSString* stringFromCodePoints(const std::u32string& value)
{
    if (value.empty()) return @"";
    return [[NSString alloc] initWithBytes:value.data() length:value.size() * sizeof(char32_t)
                                  encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}

// Matches .NET Rune.IsLetterOrDigit: letters (L*) and decimal digits (Nd), without combining marks.
NSCharacterSet* songTextCharacters()
{
    static NSCharacterSet* characters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet* set = [NSMutableCharacterSet letterCharacterSet];
        [set formIntersectionWithCharacterSet:NSCharacterSet.nonBaseCharacterSet.invertedSet];
        [set formUnionWithCharacterSet:NSCharacterSet.decimalDigitCharacterSet];
        characters = [set copy];
    });
    return characters;
}

NSString* normalizeSongText(NSString* value)
{
    NSString* folded = (value ?: @"").precomposedStringWithCompatibilityMapping.lowercaseString;
    std::u32string result;
    NSCharacterSet* characters = songTextCharacters();
    for (char32_t c : codePoints(folded)) {
        if ([characters longCharacterIsMember:static_cast<UTF32Char>(c)]) result.push_back(c);
    }
    return stringFromCodePoints(result);
}

NSString* normalizedArtists(NSString* value)
{
    NSCharacterSet* separators = [NSCharacterSet characterSetWithCharactersInString:@"、&;/,，；|"];
    NSMutableArray<NSString*>* parts = [NSMutableArray array];
    for (NSString* part in [value ?: @"" componentsSeparatedByCharactersInSet:separators]) {
        NSString* normalized = normalizeSongText(part);
        if (normalized.length > 0) [parts addObject:normalized];
    }
    [parts sortUsingSelector:@selector(compare:)];
    return [parts componentsJoinedByString:@"|"];
}

double songSimilarity(NSString* left, NSString* right)
{
    std::u32string a = codePoints(normalizeSongText(left));
    std::u32string b = codePoints(normalizeSongText(right));
    if (a == b) return 1;
    if (a.empty() || b.empty()) return 0;
    std::vector<std::size_t> row(b.size() + 1);
    for (std::size_t j = 0; j < row.size(); ++j) row[j] = j;
    for (std::size_t i = 1; i <= a.size(); ++i) {
        std::size_t previous = row[0];
        row[0] = i;
        for (std::size_t j = 1; j <= b.size(); ++j) {
            std::size_t old = row[j];
            row[j] = std::min({row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1)});
            previous = old;
        }
    }
    return 1 - static_cast<double>(row.back()) / static_cast<double>(std::max(a.size(), b.size()));
}

// Filename hints recognize "Artist - Title" and strip track-number prefixes when the title tag is empty.
MPlayerSongQuery* songQueryFor(NSString* path, NSString* title, NSString* artist, NSString* album,
                               NSTimeInterval duration)
{
    NSString* queryTitle = trimmed(title);
    NSString* queryArtist = trimmed(artist);
    if (queryTitle.length == 0) {
        static NSRegularExpression* prefix = [NSRegularExpression
            regularExpressionWithPattern:@"^\\s*(?:\\d{1,3}\\s*[._-]\\s*|0\\d{1,2}\\s+)" options:0 error:nil];
        NSString* stem = path.lastPathComponent.stringByDeletingPathExtension ?: @"";
        queryTitle = [prefix stringByReplacingMatchesInString:stem options:0
            range:NSMakeRange(0, stem.length) withTemplate:@""];
        NSRange split = [queryTitle rangeOfString:@" - "];
        if (split.location != NSNotFound && queryArtist.length == 0) {
            queryArtist = trimmed([queryTitle substringToIndex:split.location]);
            queryTitle = trimmed([queryTitle substringFromIndex:NSMaxRange(split)]);
        }
    }
    return [MPlayerSongQuery queryWithTitle:queryTitle artist:queryArtist album:trimmed(album)
                                   duration:duration];
}

NSArray<MPlayerSongMatch*>* rankSongs(MPlayerSongQuery* query, NSArray<MPlayerSongCandidate*>* candidates)
{
    NSMutableArray<MPlayerSongMatch*>* matches = [NSMutableArray arrayWithCapacity:candidates.count];
    for (MPlayerSongCandidate* song in candidates) {
        double weight = 0.65;
        double score = 0.65 * songSimilarity(query.title, song.title);
        if (query.artist.length > 0) {
            weight += 0.2;
            score += 0.2 * songSimilarity(normalizedArtists(query.artist), normalizedArtists(song.artist));
        }
        if (query.album.length > 0) {
            weight += 0.05;
            score += 0.05 * songSimilarity(query.album, song.album);
        }
        if (query.duration > 0 && song.duration > 0) {
            weight += 0.1;
            score += 0.1 * std::max(0.0, 1 - std::abs(query.duration - song.duration) / 10);
        }
        MPlayerSongMatch* match = [[MPlayerSongMatch alloc] init];
        match.song = song;
        match.score = score / weight;
        [matches addObject:match];
    }
    return [matches sortedArrayWithOptions:NSSortStable
        usingComparator:^NSComparisonResult(MPlayerSongMatch* left, MPlayerSongMatch* right) {
        if (left.score != right.score) return left.score > right.score ? NSOrderedAscending : NSOrderedDescending;
        BOOL leftTimed = left.song.syncedLyrics.length > 0;
        BOOL rightTimed = right.song.syncedLyrics.length > 0;
        if (leftTimed != rightTimed) return leftTimed ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
}

// Accepts only one unambiguous album group of exact normalized title/artist matches within 3 seconds.
MPlayerSongCandidate* automaticMatch(MPlayerSongQuery* query, NSArray<MPlayerSongMatch*>* matches)
{
    NSString* title = normalizeSongText(query.title);
    if (query.artist.length == 0 || query.duration <= 0 || codePoints(title).size() < 2) return nil;
    NSString* artist = normalizedArtists(query.artist);
    NSString* album = normalizeSongText(query.album);
    BOOL (^same)(MPlayerSongCandidate*) = ^BOOL(MPlayerSongCandidate* song) {
        return [normalizeSongText(song.title) isEqualToString:title] &&
            [normalizedArtists(song.artist) isEqualToString:artist] && song.duration > 0 &&
            std::abs(query.duration - song.duration) <= 3 &&
            (query.album.length == 0 || [album isEqualToString:normalizeSongText(song.album)]);
    };
    // LRCLIB decides when it has an exact match; NetEase albums are often
    // compilations, so they are only consulted when LRCLIB has none.
    for (BOOL netEase : {NO, YES}) {
        NSMutableDictionary<NSString*, NSMutableArray<MPlayerSongMatch*>*>* groups = [NSMutableDictionary dictionary];
        for (MPlayerSongMatch* match in matches) {
            MPlayerSongCandidate* song = match.song;
            if (song.netEase != netEase || !same(song)) continue;
            NSString* key = normalizeSongText(song.album);
            if (groups[key] == nil) groups[key] = [NSMutableArray array];
            [groups[key] addObject:match];
        }
        if (groups.count == 0) continue;
        if (groups.count != 1) return nil;
        MPlayerSongMatch* best = nil;
        for (MPlayerSongMatch* match in groups.allValues.firstObject) {
            if (best == nil) {
                best = match;
                continue;
            }
            double distance = std::abs(query.duration - match.song.duration);
            double bestDistance = std::abs(query.duration - best.song.duration);
            if (distance < bestDistance ||
                (distance == bestDistance && match.song.syncedLyrics.length > 0 && best.song.syncedLyrics.length == 0)) {
                best = match;
            }
        }
        MPlayerSongCandidate* chosen = best.song;
        if (chosen.lyricsText.length > 0 || chosen.instrumental) return chosen;
        // NetEase lyrics for another exact match of the same song: timed first, then the closest duration.
        MPlayerSongCandidate* donor = nil;
        for (MPlayerSongMatch* match in matches) {
            MPlayerSongCandidate* song = match.song;
            if (!song.netEase || !same(song) || song.lyricsText.length == 0) continue;
            BOOL timed = song.syncedLyrics.length > 0;
            if (donor == nil || (timed != (donor.syncedLyrics.length > 0) ? timed :
                                 std::abs(query.duration - song.duration) < std::abs(query.duration - donor.duration))) {
                donor = song;
            }
        }
        if (donor == nil) return chosen;
        MPlayerSongCandidate* merged = [[MPlayerSongCandidate alloc] init];
        merged.identifier = chosen.identifier;
        merged.title = chosen.title;
        merged.artist = chosen.artist;
        merged.album = chosen.album;
        merged.duration = chosen.duration;
        merged.instrumental = chosen.instrumental;
        merged.netEase = chosen.netEase;
        merged.syncedLyrics = donor.syncedLyrics;
        merged.plainLyrics = donor.plainLyrics;
        return merged;
    }
    return nil;
}

NSString* jsonText(NSDictionary* item, NSString* name)
{
    id value = item[name];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

BOOL jsonIsBoolean(id value)
{
    return value == (id)kCFBooleanTrue || value == (id)kCFBooleanFalse;
}

NSArray<MPlayerSongCandidate*>* parseLrclib(NSData* data, NSError** error)
{
    id document = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![document isKindOfClass:NSArray.class]) {
        if (error != nullptr) *error = mplayerError(@"MPlayerOnline", 10, @"LRCLIB returned an invalid search response.");
        return nil;
    }
    NSMutableArray<MPlayerSongCandidate*>* songs = [NSMutableArray array];
    NSMutableSet<NSNumber*>* identifiers = [NSMutableSet set];
    NSUInteger taken = 0;
    for (id item in (NSArray*)document) {
        if (taken++ == 50) break;
        if (![item isKindOfClass:NSDictionary.class]) {
            if (error != nullptr) *error = mplayerError(@"MPlayerOnline", 11, @"LRCLIB returned an invalid candidate.");
            return nil;
        }
        MPlayerSongCandidate* song = [[MPlayerSongCandidate alloc] init];
        song.title = jsonText(item, @"trackName");
        song.artist = jsonText(item, @"artistName");
        song.album = jsonText(item, @"albumName");
        song.syncedLyrics = jsonText(item, @"syncedLyrics");
        song.plainLyrics = jsonText(item, @"plainLyrics");
        id identifier = item[@"id"];
        if (song.title.length == 0 || song.title.length > 256 || song.artist.length > 256 ||
            song.album.length > 256 ||
            [song.syncedLyrics lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaximumLyricsBytes ||
            [song.plainLyrics lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaximumLyricsBytes ||
            ![identifier isKindOfClass:NSNumber.class] || jsonIsBoolean(identifier) ||
            CFNumberIsFloatType((__bridge CFNumberRef)identifier) || [identifier longLongValue] <= 0) continue;
        song.identifier = [identifier longLongValue];
        id duration = item[@"duration"];
        if ([duration isKindOfClass:NSNumber.class] && !jsonIsBoolean(duration)) {
            double value = [duration doubleValue];
            if (std::isfinite(value) && value >= 0) song.duration = value;
        }
        song.instrumental = item[@"instrumental"] == (id)kCFBooleanTrue;
        if ([identifiers containsObject:@(song.identifier)]) continue;
        [identifiers addObject:@(song.identifier)];
        [songs addObject:song];
    }
    if ([(NSArray*)document count] > 0 && songs.count == 0) {
        if (error != nullptr) *error = mplayerError(@"MPlayerOnline", 12, @"LRCLIB returned no valid candidates.");
        return nil;
    }
    return songs;
}

// NetEase's unofficial, undocumented web endpoints; they may change at any time.
NSString* netEaseLyricAddress(long long identifier)
{
    return [NSString stringWithFormat:@"https://music.163.com/api/song/lyric?id=%lld&lv=1", identifier];
}

NSDictionary* netEaseDocument(NSData* data)
{
    id document = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![document isKindOfClass:NSDictionary.class]) return nil;
    id code = document[@"code"];
    return [code isKindOfClass:NSNumber.class] && !jsonIsBoolean(code) && [code doubleValue] == 200 ? document : nil;
}

// {"code":200,"result":{"songs":[{"id","name","ar":[{"name"}],"al":{"name"},"dt":milliseconds}]}}.
// A missing song list means no results; lyrics are fetched separately.
NSArray<MPlayerSongCandidate*>* parseNetEaseSearch(NSData* data, NSError** error)
{
    NSDictionary* document = netEaseDocument(data);
    if (document == nil) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerOnline", 14, @"NetEase Cloud Music returned an invalid search response.");
        }
        return nil;
    }
    NSMutableArray<MPlayerSongCandidate*>* songs = [NSMutableArray array];
    id result = document[@"result"];
    id list = [result isKindOfClass:NSDictionary.class] ? result[@"songs"] : nil;
    if (![list isKindOfClass:NSArray.class]) return songs;
    NSMutableSet<NSNumber*>* identifiers = [NSMutableSet set];
    NSUInteger taken = 0;
    for (id item in (NSArray*)list) {
        if (taken++ == 20) break;
        if (![item isKindOfClass:NSDictionary.class]) continue;
        MPlayerSongCandidate* song = [[MPlayerSongCandidate alloc] init];
        song.netEase = YES;
        song.title = trimmed(jsonText(item, @"name"));
        NSMutableArray<NSString*>* names = [NSMutableArray array];
        id artists = item[@"ar"];
        if ([artists isKindOfClass:NSArray.class]) {
            for (id artist in (NSArray*)artists) {
                NSString* name = [artist isKindOfClass:NSDictionary.class] ? trimmed(jsonText(artist, @"name")) : @"";
                if (name.length > 0) [names addObject:name];
            }
        }
        song.artist = [names componentsJoinedByString:@" / "];
        id album = item[@"al"];
        if ([album isKindOfClass:NSDictionary.class]) song.album = trimmed(jsonText(album, @"name"));
        id identifier = item[@"id"];
        if (song.title.length == 0 || song.title.length > 256 || song.artist.length > 256 || song.album.length > 256 ||
            ![identifier isKindOfClass:NSNumber.class] || jsonIsBoolean(identifier) ||
            CFNumberIsFloatType((__bridge CFNumberRef)identifier) || [identifier longLongValue] <= 0) continue;
        song.identifier = [identifier longLongValue];
        id duration = item[@"dt"];
        if ([duration isKindOfClass:NSNumber.class] && !jsonIsBoolean(duration)) {
            double value = [duration doubleValue];
            if (std::isfinite(value) && value > 0) song.duration = value / 1000;
        }
        if ([identifiers containsObject:@(song.identifier)]) continue;
        [identifiers addObject:@(song.identifier)];
        [songs addObject:song];
    }
    return songs;
}

// {"code":200,"lrc":{"lyric":"..."},"nolyric":true?}. NetEase puts JSON credit lines
// ({"t":0,"c":[...]}) among the LRC lines; they are dropped. Text with at least one
// [mm:ss] line is timed, anything else is plain.
BOOL parseNetEaseLyric(NSData* data, MPlayerSongCandidate* song, NSError** error)
{
    NSDictionary* document = netEaseDocument(data);
    if (document == nil) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerOnline", 15, @"NetEase Cloud Music returned an invalid lyric response.");
        }
        return NO;
    }
    if (document[@"nolyric"] == (id)kCFBooleanTrue) {
        song.instrumental = YES;
        return YES;
    }
    id lrc = document[@"lrc"];
    NSString* raw = [lrc isKindOfClass:NSDictionary.class] ? jsonText(lrc, @"lyric") : @"";
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    for (NSString* part in [raw componentsSeparatedByString:@"\n"]) {
        NSString* line = [part hasSuffix:@"\r"] ? [part substringToIndex:part.length - 1] : part;
        if (![trimmed(line) hasPrefix:@"{"]) [lines addObject:line];
    }
    NSString* text = trimmed([lines componentsJoinedByString:@"\n"]);
    if (text.length == 0 || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaximumLyricsBytes) return YES;
    static NSRegularExpression* timed = [NSRegularExpression
        regularExpressionWithPattern:@"(^|\\n)\\s*\\[\\d{1,3}:\\d{1,2}(?:[.:]\\d{1,3})?\\]" options:0 error:nil];
    if ([timed firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil) song.syncedLyrics = text;
    else song.plainLyrics = text;
    return YES;
}

// Returns MusicBrainz release identifiers whose title and artist credit exactly match after normalization.
NSArray<NSString*>* parseMusicBrainzReleases(NSData* data, NSString* album, NSString* artist, NSError** error)
{
    id document = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray* releases = [document isKindOfClass:NSDictionary.class] ? document[@"releases"] : nil;
    if (![releases isKindOfClass:NSArray.class]) {
        if (error != nullptr) *error = mplayerError(@"MPlayerOnline", 13, @"MusicBrainz returned an invalid release response.");
        return nil;
    }
    static NSRegularExpression* guid = [NSRegularExpression regularExpressionWithPattern:
        @"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$" options:0 error:nil];
    NSString* expectedAlbum = normalizeSongText(album);
    NSString* expectedArtist = normalizeSongText(artist);
    NSMutableArray<NSString*>* identifiers = [NSMutableArray array];
    for (id release in releases) {
        if (![release isKindOfClass:NSDictionary.class] ||
            ![normalizeSongText(jsonText(release, @"title")) isEqualToString:expectedAlbum]) continue;
        NSString* identifier = jsonText(release, @"id");
        NSArray* credits = release[@"artist-credit"];
        if ([guid numberOfMatchesInString:identifier options:0 range:NSMakeRange(0, identifier.length)] != 1 ||
            ![credits isKindOfClass:NSArray.class]) continue;
        NSMutableArray<NSString*>* names = [NSMutableArray array];
        for (id credit in credits) {
            [names addObject:[credit isKindOfClass:NSDictionary.class] ? jsonText(credit, @"name") : @""];
        }
        if (![normalizeSongText([names componentsJoinedByString:@"; "]) isEqualToString:expectedArtist]) continue;
        [identifiers addObject:identifier.lowercaseString];
    }
    return identifiers;
}

BOOL validateArtwork(NSData* data, NSError** error)
{
    const uint8_t* bytes = static_cast<const uint8_t*>(data.bytes);
    BOOL jpeg = data.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff;
    BOOL png = data.length >= 8 && memcmp(bytes, "\x89PNG\r\n\x1a\n", 8) == 0;
    NSArray<NSImageRep*>* representations = jpeg || png ? [NSBitmapImageRep imageRepsWithData:data] : nil;
    NSImageRep* image = representations.firstObject;
    if (data.length == 0 || data.length > 8 * 1024 * 1024 || representations.count != 1 ||
        image.pixelsWide <= 0 || image.pixelsHigh <= 0 || image.pixelsWide > 4096 || image.pixelsHigh > 4096) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerMetadata", 4,
                @"Artwork must be a single JPEG or PNG image, at most 4096 by 4096 pixels and 8 MiB.");
        }
        return NO;
    }
    return YES;
}

NSString* decodeLyricsData(NSData* data, NSError** error)
{
    const uint8_t* bytes = static_cast<const uint8_t*>(data.bytes);
    NSString* text = nil;
    if (data.length > kMaximumLyricsBytes) {
        if (error != nullptr) *error = mplayerError(@"MPlayerLyrics", 1, @"The lyrics file exceeds the 2 MiB limit.");
        return nil;
    }
    if (data.length >= 2 && ((bytes[0] == 0xff && bytes[1] == 0xfe) || (bytes[0] == 0xfe && bytes[1] == 0xff))) {
        if (data.length % 2 == 0) {
            text = [[NSString alloc] initWithBytes:bytes + 2 length:data.length - 2
                encoding:bytes[0] == 0xff ? NSUTF16LittleEndianStringEncoding : NSUTF16BigEndianStringEncoding];
        }
    }
    else {
        NSUInteger skip = data.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf ? 3 : 0;
        text = data.length == skip ? @"" : [[NSString alloc] initWithBytes:bytes + skip length:data.length - skip
                                                                  encoding:NSUTF8StringEncoding];
    }
    if (text == nil && error != nullptr) {
        *error = mplayerError(@"MPlayerLyrics", 2, @"The lyrics file is not valid UTF-8 or UTF-16 text.");
    }
    return text;
}

// Parses LRC or plain lyrics into {time, text} (timed) or {text} (plain) dictionaries.
NSArray<NSDictionary*>* parseLyricsText(NSString* input, NSError** error)
{
    static NSRegularExpression* timeTag = [NSRegularExpression
        regularExpressionWithPattern:@"\\[([0-9]{1,5}):([0-5][0-9])(?:[.:]([0-9]{1,3}))?\\]" options:0 error:nil];
    static NSRegularExpression* metadataTag = [NSRegularExpression
        regularExpressionWithPattern:@"^\\[(?:ar|al|ti|au|by|re|ve|length|offset):.*\\]\\s*$"
                             options:NSRegularExpressionCaseInsensitive error:nil];
    static NSRegularExpression* wordTag = [NSRegularExpression
        regularExpressionWithPattern:@"<[0-9]{1,5}:[0-5][0-9](?:[.:][0-9]{1,3})?>" options:0 error:nil];
    static NSRegularExpression* integer = [NSRegularExpression
        regularExpressionWithPattern:@"^[+-]?[0-9]{1,9}$" options:0 error:nil];
    auto fail = [error](NSString* message) {
        if (error != nullptr) *error = mplayerError(@"MPlayerLyrics", 3, message);
    };
    if ([input lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaximumLyricsBytes) {
        fail(@"The lyrics exceed the text limit.");
        return nil;
    }
    NSString* text = [[input ?: @"" stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableCharacterSet* blank = [NSMutableCharacterSet whitespaceCharacterSet];
    [blank addCharactersInString:@"\uFEFF"];
    [blank addCharactersInRange:NSMakeRange(0, 1)];
    NSMutableArray<NSDictionary*>* timed = [NSMutableArray array];
    NSMutableArray<NSDictionary*>* plain = [NSMutableArray array];
    double offset = 0;
    for (NSString* raw in [text componentsSeparatedByString:@"\n"]) {
        NSString* line = [raw stringByTrimmingCharactersInSet:blank];
        if ([line.lowercaseString hasPrefix:@"[offset:"] && [line hasSuffix:@"]"]) {
            NSString* number = trimmed([line substringWithRange:NSMakeRange(8, line.length - 9)]);
            if ([integer numberOfMatchesInString:number options:0 range:NSMakeRange(0, number.length)] != 1) {
                fail(@"Invalid LRC timing offset.");
                return nil;
            }
            offset = number.doubleValue / 1000;
            continue;
        }
        NSUInteger cursor = 0;
        NSMutableArray<NSNumber*>* times = [NSMutableArray array];
        while (cursor < line.length) {
            NSTextCheckingResult* tag = [timeTag firstMatchInString:line options:NSMatchingAnchored
                range:NSMakeRange(cursor, line.length - cursor)];
            if (tag == nil) break;
            double start = [line substringWithRange:[tag rangeAtIndex:1]].integerValue * 60 +
                [line substringWithRange:[tag rangeAtIndex:2]].integerValue;
            if ([tag rangeAtIndex:3].location != NSNotFound) {
                NSString* digits = [line substringWithRange:[tag rangeAtIndex:3]];
                start += digits.doubleValue / std::pow(10.0, digits.length);
            }
            [times addObject:@(start)];
            cursor = NSMaxRange(tag.range);
        }
        if (times.count > 0) {
            NSString* rest = [line substringFromIndex:cursor];
            NSString* words = trimmed([wordTag stringByReplacingMatchesInString:rest options:0
                range:NSMakeRange(0, rest.length) withTemplate:@""]);
            for (NSNumber* time in times) [timed addObject:@{@"time": time, @"text": words}];
        }
        else if (line.length > 0 &&
                 [metadataTag numberOfMatchesInString:line options:0 range:NSMakeRange(0, line.length)] == 0) {
            if ([line hasPrefix:@"["] && line.length > 1 && [line characterAtIndex:1] >= '0' &&
                [line characterAtIndex:1] <= '9') {
                fail(@"Invalid LRC timestamp.");
                return nil;
            }
            [plain addObject:@{@"text": line}];
        }
        if (timed.count + plain.count > kMaximumLyricLines) {
            fail(@"The lyrics contain too many lines.");
            return nil;
        }
    }
    if (timed.count == 0) return plain;
    NSMutableArray<NSDictionary*>* shifted = [NSMutableArray arrayWithCapacity:timed.count];
    for (NSDictionary* line in timed) {
        [shifted addObject:@{@"time": @(std::max(0.0, [line[@"time"] doubleValue] - offset)), @"text": line[@"text"]}];
    }
    return [shifted sortedArrayWithOptions:NSSortStable
        usingComparator:^NSComparisonResult(NSDictionary* left, NSDictionary* right) {
        return [left[@"time"] compare:right[@"time"]];
    }];
}

NSString* lyricsSidecarPath(NSString* audioPath)
{
    return [audioPath.stringByDeletingPathExtension stringByAppendingPathExtension:@"lrc"];
}

// Reads ID3v2 USLT, MP4 ©lyr, Xiph LYRICS and ASF WM/Lyrics through TagLib's generic property map.
NSString* readEmbeddedLyrics(NSString* path)
{
    if (isRawPath(path)) return @"";
    TagLib::FileRef file(path.fileSystemRepresentation, false);
    if (file.isNull()) return @"";
    TagLib::PropertyMap properties = file.properties();
    for (const auto& property : properties) {
        TagLib::String key = property.first.upper();
        if (key != "LYRICS" && !key.startsWith("LYRICS:") && key != "UNSYNCEDLYRICS") continue;
        NSString* text = nsString(property.second.toString("\n"));
        if (trimmed(text).length > 0) return text;
    }
    return @"";
}

BOOL hasEmbeddedPicture(NSString* path)
{
    if (isRawPath(path)) return NO;
    TagLib::FileRef file(path.fileSystemRepresentation, false);
    return !file.isNull() && !file.complexProperties("PICTURE").isEmpty();
}

// Loads a UTF-8/UTF-16 sidecar, falling back to embedded lyrics; problems are returned as a warning.
NSArray<NSDictionary*>* loadLyricsForPath(NSString* path, NSString** warning)
{
    if (warning != nullptr) *warning = nil;
    if (path.length == 0 || !isKnownAudioPath(path)) return @[];
    NSString* sidecar = lyricsSidecarPath(path);
    BOOL directory = NO;
    NSError* error = nil;
    if ([NSFileManager.defaultManager fileExistsAtPath:sidecar isDirectory:&directory] && !directory) {
        NSDictionary* attributes = [NSFileManager.defaultManager attributesOfItemAtPath:sidecar error:&error];
        NSData* data = nil;
        if (attributes != nil && attributes.fileSize > kMaximumLyricsBytes) {
            error = mplayerError(@"MPlayerLyrics", 1, @"The lyrics file exceeds the 2 MiB limit.");
        }
        else if (attributes != nil) {
            data = [NSData dataWithContentsOfFile:sidecar options:0 error:&error];
        }
        NSString* text = data == nil ? nil : decodeLyricsData(data, &error);
        NSArray<NSDictionary*>* lines = text == nil ? nil : parseLyricsText(text, &error);
        if (lines == nil) {
            if (warning != nullptr) {
                *warning = [NSString stringWithFormat:@"Lyrics could not be loaded: %@",
                    error.localizedDescription ?: @"unknown error"];
            }
            return @[];
        }
        return lines;
    }
    NSString* embedded = readEmbeddedLyrics(path);
    if (trimmed(embedded).length == 0) return @[];
    NSArray<NSDictionary*>* lines = parseLyricsText(embedded, &error);
    if (lines == nil) {
        if (warning != nullptr) {
            *warning = [NSString stringWithFormat:@"Embedded lyrics could not be loaded: %@",
                error.localizedDescription];
        }
        return @[];
    }
    return lines;
}

BOOL allowedOnlineURL(NSURL* url, BOOL artwork)
{
    NSString* host = url.host.lowercaseString;
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || host.length == 0 ||
        (url.port != nil && url.port.integerValue != 443) || url.user != nil || url.password != nil) return NO;
    if ([host isEqualToString:@"lrclib.net"] || [host isEqualToString:@"www.lrclib.net"] ||
        [host isEqualToString:@"musicbrainz.org"]) return YES;
    if (!artwork && [host isEqualToString:@"music.163.com"]) return YES;
    return artwork && ([host isEqualToString:@"coverartarchive.org"] || [host isEqualToString:@"archive.org"] ||
                       [host hasSuffix:@".archive.org"]);
}

NSString* escapeQueryValue(NSString* value)
{
    NSCharacterSet* allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

// NetEase search; only the title and artist are sent, never the album.
NSString* netEaseSearchAddress(MPlayerSongQuery* query)
{
    NSString* keywords = trimmed(query.title);
    if (trimmed(query.artist).length > 0) keywords = [NSString stringWithFormat:@"%@ %@", keywords, trimmed(query.artist)];
    return [@"https://music.163.com/api/cloudsearch/pc?type=1&offset=0&limit=20&s="
        stringByAppendingString:escapeQueryValue(keywords)];
}

NSError* cancelledError()
{
    return mplayerError(@"MPlayerOnline", NSUserCancelledError, @"The online lookup was cancelled.");
}

BOOL sleepCancellable(NSTimeInterval seconds, MPlayerCancellation* cancellation)
{
    NSDate* end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0) {
        if (cancellation.isCancelled) return NO;
        [NSThread sleepForTimeInterval:std::min(0.05, std::max(0.0, end.timeIntervalSinceNow))];
    }
    return !cancellation.isCancelled;
}

} // namespace

@interface MPlayerDownload : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) NSUInteger maximum;
@property(nonatomic) BOOL artwork;
@property(nonatomic) NSInteger redirects;
@property(nonatomic, strong) NSMutableData* data;
@property(nonatomic, strong) NSHTTPURLResponse* response;
@property(nonatomic, strong) NSError* failure;
@property(nonatomic, strong) dispatch_semaphore_t done;
@end

@implementation MPlayerDownload

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task
    willPerformHTTPRedirection:(NSHTTPURLResponse*)response newRequest:(NSURLRequest*)request
    completionHandler:(void (^)(NSURLRequest*))completionHandler
{
    (void)session;
    (void)response;
    if (++self.redirects > 5) {
        self.failure = mplayerError(@"MPlayerOnline", 5, @"The online service returned too many redirects.");
    }
    else if (!allowedOnlineURL(request.URL, self.artwork)) {
        self.failure = mplayerError(@"MPlayerOnline", 6, @"The online service returned an untrusted download location.");
    }
    if (self.failure != nil) {
        completionHandler(nil);
        [task cancel];
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask
    didReceiveResponse:(NSURLResponse*)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    (void)session;
    (void)dataTask;
    self.response = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse*)response : nil;
    NSInteger status = self.response.statusCode;
    if (status >= 200 && status < 300 && response.expectedContentLength > static_cast<long long>(self.maximum)) {
        self.failure = mplayerError(@"MPlayerOnline", 3, @"The online response exceeds the download size limit.");
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data
{
    (void)session;
    if (self.data.length + data.length > self.maximum) {
        self.failure = mplayerError(@"MPlayerOnline", 3, @"The online response exceeds the download size limit.");
        [dataTask cancel];
        return;
    }
    [self.data appendData:data];
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error
{
    (void)session;
    (void)task;
    if (error != nil && self.failure == nil) {
        self.failure = mplayerError(@"MPlayerOnline", 7, [NSString stringWithFormat:
            @"The online service could not be reached: %@", error.localizedDescription]);
    }
    dispatch_semaphore_signal(self.done);
}

@end

namespace {

// Blocking HTTPS GET restricted to the lookup services; artwork 404 returns nil without an error.
NSData* onlineGet(NSURL* url, NSUInteger maximum, BOOL artwork, MPlayerCancellation* cancellation, NSError** error)
{
    if (error != nullptr) *error = nil;
    NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    NSInteger retries = 0;
    while (true) {
        if (cancellation.isCancelled) {
            if (error != nullptr) *error = cancelledError();
            return nil;
        }
        if (!allowedOnlineURL(url, artwork)) {
            if (error != nullptr) {
                *error = mplayerError(@"MPlayerOnline", 6, @"The online service returned an untrusted download location.");
            }
            return nil;
        }
        NSURLSessionConfiguration* configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForRequest = 20;
        configuration.timeoutIntervalForResource = 20;
        configuration.URLCache = nil;
        configuration.HTTPCookieStorage = nil;
        configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        configuration.HTTPAdditionalHeaders = @{
            @"User-Agent": @"MPlayer/1.0 (macOS; opt-in song metadata lookup)",
            @"Accept": @"application/json, image/*;q=0.9, */*;q=0.1"
        };
        MPlayerDownload* download = [[MPlayerDownload alloc] init];
        download.maximum = maximum;
        download.artwork = artwork;
        download.data = [NSMutableData data];
        download.done = dispatch_semaphore_create(0);
        NSOperationQueue* queue = [[NSOperationQueue alloc] init];
        queue.maxConcurrentOperationCount = 1;
        NSURLSession* session = [NSURLSession sessionWithConfiguration:configuration delegate:download
                                                         delegateQueue:queue];
        NSURLSessionDataTask* task = [session dataTaskWithURL:url];
        [task resume];
        BOOL cancelled = NO;
        BOOL timedOut = NO;
        while (dispatch_semaphore_wait(download.done, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC)) != 0) {
            if (!cancelled && !timedOut && cancellation.isCancelled) {
                cancelled = YES;
                [task cancel];
            }
            else if (!cancelled && !timedOut && deadline.timeIntervalSinceNow < 0) {
                timedOut = YES;
                [task cancel];
            }
        }
        [session invalidateAndCancel];
        if (cancelled) {
            if (error != nullptr) *error = cancelledError();
            return nil;
        }
        if (timedOut) {
            if (error != nullptr) *error = mplayerError(@"MPlayerOnline", 4, @"The online service did not respond in time.");
            return nil;
        }
        if (download.failure != nil) {
            if (error != nullptr) *error = download.failure;
            return nil;
        }
        NSInteger status = download.response.statusCode;
        if ((status == 429 || status == 503) && retries < 2) {
            NSTimeInterval delay = 1.1 * ++retries;
            NSString* retry = [download.response valueForHTTPHeaderField:@"Retry-After"];
            if (retry.length > 0 && retry.length < 6 &&
                [retry rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) {
                delay = std::max(delay, retry.doubleValue);
            }
            if (delay > 8 || [NSDate dateWithTimeIntervalSinceNow:delay].timeIntervalSince1970 >
                deadline.timeIntervalSince1970) {
                if (error != nullptr) {
                    *error = mplayerError(@"MPlayerOnline", status, [NSString stringWithFormat:
                        @"The online service is busy (HTTP %ld). Please try again later.", status]);
                }
                return nil;
            }
            if (!sleepCancellable(delay, cancellation)) {
                if (error != nullptr) *error = cancelledError();
                return nil;
            }
            continue;
        }
        if (artwork && status == 404) return nil;
        if (status < 200 || status > 299) {
            if (error != nullptr) {
                *error = mplayerError(@"MPlayerOnline", status, [NSString stringWithFormat:
                    @"The online service returned HTTP %ld.", status]);
            }
            return nil;
        }
        return [download.data copy];
    }
}

NSError* posixError(NSString* action, NSString* path, int code)
{
    return mplayerError(NSPOSIXErrorDomain, code, [NSString stringWithFormat:@"%@ %@: %s",
        action, path, strerror(code)]);
}

BOOL pathPresent(NSString* path)
{
    struct stat information;
    return path.length > 0 && lstat(path.fileSystemRepresentation, &information) == 0;
}

BOOL renameNoReplace(NSString* from, NSString* to, NSError** error)
{
    if (renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
    int code = errno;
    if (code == ENOTSUP || code == EINVAL) {
        if (pathPresent(to)) code = EEXIST;
        else if (rename(from.fileSystemRepresentation, to.fileSystemRepresentation) == 0) return YES;
        else code = errno;
    }
    if (error != nullptr) *error = posixError(@"Could not rename to", to, code);
    return NO;
}

BOOL renameOver(NSString* from, NSString* to, NSError** error)
{
    if (rename(from.fileSystemRepresentation, to.fileSystemRepresentation) == 0) return YES;
    if (error != nullptr) *error = posixError(@"Could not replace", to, errno);
    return NO;
}

// Moves temporary over destination, keeping the original as backup.
BOOL replaceKeepingBackup(NSString* temporary, NSString* destination, NSString* backup, NSError** error)
{
    if (link(destination.fileSystemRepresentation, backup.fileSystemRepresentation) == 0) {
        if (rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
            int code = errno;
            unlink(backup.fileSystemRepresentation);
            if (error != nullptr) *error = posixError(@"Could not replace", destination, code);
            return NO;
        }
        return YES;
    }
    if (!renameNoReplace(destination, backup, error)) return NO;
    if (rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
        int code = errno;
        rename(backup.fileSystemRepresentation, destination.fileSystemRepresentation);
        if (error != nullptr) *error = posixError(@"Could not replace", destination, code);
        return NO;
    }
    return YES;
}

BOOL writeNewFile(NSString* path, NSData* data, mode_t mode, NSError** error)
{
    int descriptor = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode);
    if (descriptor < 0) {
        if (error != nullptr) *error = posixError(@"Could not create", path, errno);
        return NO;
    }
    const char* bytes = static_cast<const char*>(data.bytes);
    NSUInteger written = 0;
    while (written < data.length) {
        ssize_t count = write(descriptor, bytes + written, data.length - written);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            int code = errno;
            close(descriptor);
            if (error != nullptr) *error = posixError(@"Could not write", path, code);
            return NO;
        }
        written += static_cast<NSUInteger>(count);
    }
    fchmod(descriptor, mode);
    if (fsync(descriptor) != 0 || close(descriptor) != 0) {
        if (error != nullptr) *error = posixError(@"Could not write", path, errno);
        return NO;
    }
    return YES;
}

NSString* hiddenSibling(NSString* path, NSString* suffix)
{
    return [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
        [NSString stringWithFormat:@".mplayer-%@%@", NSUUID.UUID.UUIDString, suffix]];
}

struct EditEntry {
    NSString* source = nil;
    NSString* target = nil;
    NSString* temporary = nil;
    NSString* backup = nil;
    NSString* lyricsSource = nil;
    NSString* lyricsTarget = nil;
    NSString* lyricsTemporary = nil;
    NSString* lyricsBackup = nil;
    NSString* lyricsText = nil;
    bool staged = false;
    bool replaced = false;
    bool renamed = false;
    bool lyricsReplaced = false;
    bool copiedLyrics = false;
    bool lyricsExisted = false;
    off_t length = 0;
    off_t lyricsLength = 0;
    struct timespec writeTime {};
    struct timespec lyricsWriteTime {};
};

bool sameTime(const struct timespec& left, const struct timespec& right)
{
    return left.tv_sec == right.tv_sec && left.tv_nsec == right.tv_nsec;
}

BOOL validFileName(NSString* name)
{
    if (name.length == 0 || ![name isEqualToString:trimmed(name)] || [name hasSuffix:@"."] ||
        [name isEqualToString:@"."] || [name isEqualToString:@".."] ||
        [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 240) return NO;
    NSCharacterSet* invalid = [NSCharacterSet characterSetWithCharactersInString:
        [NSString stringWithFormat:@"/:%C", static_cast<unichar>(0)]];
    return [name rangeOfCharacterFromSet:invalid].location == NSNotFound &&
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

BOOL planEdit(NSArray<NSString*>* paths, MPlayerMetadataEdit* edit, std::vector<EditEntry>& entries,
              NSError** error)
{
    auto fail = [&](NSString* message) {
        if (error != nullptr) *error = mplayerError(@"MPlayerMetadata", 10, message);
        return NO;
    };
    NSMutableArray<NSString*>* sources = [NSMutableArray array];
    for (NSString* path in paths) {
        NSString* full = path.stringByStandardizingPath;
        if (![sources containsObject:full]) [sources addObject:full];
    }
    if (sources.count == 0 || (edit.fileName == nil && edit.title == nil && edit.artist == nil &&
                               edit.album == nil && edit.lyrics == nil && edit.artwork == nil)) {
        return fail(@"Select files and at least one field to change.");
    }
    if (sources.count > 1 && (edit.fileName != nil || edit.title != nil)) {
        return fail(@"File name and Title can only be edited for a single file.");
    }
    if (sources.count > 1 && (edit.lyrics != nil || edit.artwork != nil)) {
        return fail(@"Downloaded lyrics and artwork must be applied to one file at a time.");
    }
    if (edit.lyrics != nil) {
        NSError* invalid = nil;
        if (trimmed(edit.lyrics).length == 0 ||
            [edit.lyrics lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaximumLyricsBytes) {
            return fail(@"Lyrics must be nonempty and no larger than 2 MiB.");
        }
        if (parseLyricsText(edit.lyrics, &invalid) == nil) return fail(invalid.localizedDescription);
    }
    if (edit.artwork != nil && !validateArtwork(edit.artwork, error)) return NO;
    if (edit.fileName != nil && !validFileName(edit.fileName)) {
        return fail(@"Enter a valid file name without its extension or folder path.");
    }
    for (NSString* source in sources) {
        if (!isKnownAudioPath(source)) return fail([@"Unsupported audio file: " stringByAppendingString:source]);
        if (edit.hasTags && isRawPath(source)) {
            return fail(@"RAW/PCM files have no embedded Title, Artist, Album or picture storage. "
                        @"Only their file name and lyrics can be edited.");
        }
        struct stat information;
        if (stat(source.fileSystemRepresentation, &information) != 0 || !S_ISREG(information.st_mode)) {
            return fail([@"File not found: " stringByAppendingString:source]);
        }
        if (access(source.fileSystemRepresentation, W_OK) != 0) {
            return fail([@"The file is read-only: " stringByAppendingString:source]);
        }
        NSString* folder = source.stringByDeletingLastPathComponent;
        if (access(folder.fileSystemRepresentation, W_OK | X_OK) != 0) {
            return fail([@"The folder is read-only: " stringByAppendingString:folder]);
        }
        NSString* target = edit.fileName == nil ? source :
            [[folder stringByAppendingPathComponent:edit.fileName] stringByAppendingPathExtension:source.pathExtension];
        if (![target isEqualToString:source] && pathPresent(target)) {
            return fail([@"The name is already in use. No files were changed:\n" stringByAppendingString:target]);
        }
        EditEntry entry;
        entry.source = source;
        entry.target = target;
        entry.temporary = hiddenSibling(source, [@"." stringByAppendingString:source.pathExtension]);
        entry.backup = [source stringByAppendingFormat:@".mplayer-%@.bak", NSUUID.UUID.UUIDString];
        entry.length = information.st_size;
        entry.writeTime = information.st_mtimespec;
        NSString* sidecar = lyricsSidecarPath(source);
        if (edit.lyrics != nil) {
            entry.lyricsText = edit.lyrics;
            entry.lyricsTarget = lyricsSidecarPath(target);
            if (pathPresent(entry.lyricsTarget) && !edit.replaceLyrics) {
                return fail(@"Lyrics already exist. Select explicit replacement to overwrite the .lrc file.");
            }
        }
        else if (![target isEqualToString:source] && pathPresent(sidecar) &&
                 ![sidecar isEqualToString:lyricsSidecarPath(target)]) {
            entry.lyricsSource = sidecar;
            entry.lyricsTarget = lyricsSidecarPath(target);
            if (pathPresent(entry.lyricsTarget)) {
                return fail([@"A lyrics file already uses the new name. No files were changed:\n"
                    stringByAppendingString:entry.lyricsTarget]);
            }
        }
        if (entry.lyricsTarget != nil) {
            entry.lyricsTemporary = [entry.lyricsTarget stringByAppendingFormat:@".mplayer-%@.tmp", NSUUID.UUID.UUIDString];
            entry.lyricsBackup = [entry.lyricsTarget stringByAppendingFormat:@".mplayer-%@.bak", NSUUID.UUID.UUIDString];
            struct stat lyrics;
            entry.lyricsExisted = lstat(entry.lyricsTarget.fileSystemRepresentation, &lyrics) == 0;
            if (entry.lyricsExisted) {
                entry.lyricsLength = lyrics.st_size;
                entry.lyricsWriteTime = lyrics.st_mtimespec;
            }
        }
        entries.push_back(entry);
    }
    return YES;
}

BOOL stageEdit(EditEntry& entry, MPlayerMetadataEdit* edit, NSError** error)
{
    if (entry.lyricsTarget != nil) {
        NSData* data = nil;
        if (entry.lyricsText != nil) data = [entry.lyricsText dataUsingEncoding:NSUTF8StringEncoding];
        else data = [NSData dataWithContentsOfFile:entry.lyricsSource options:0 error:error];
        if (data == nil) return NO;
        struct stat model;
        NSString* modelPath = entry.lyricsExisted ? entry.lyricsTarget : entry.lyricsSource;
        mode_t mode = modelPath != nil && stat(modelPath.fileSystemRepresentation, &model) == 0
            ? (model.st_mode & 07777) : 0644;
        if (!writeNewFile(entry.lyricsTemporary, data, mode, error)) return NO;
    }
    if (!edit.hasTags) return YES;
    if (copyfile(entry.source.fileSystemRepresentation, entry.temporary.fileSystemRepresentation, nullptr,
                 COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_CLONE) != 0) {
        if (error != nullptr) *error = posixError(@"Could not create a working copy of", entry.source, errno);
        return NO;
    }
    entry.staged = true;
    if (edit.artwork != nil && !edit.replaceArtwork && hasEmbeddedPicture(entry.temporary)) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerMetadata", 11, @"Artwork already exists. Select explicit replacement to overwrite it.");
        }
        return NO;
    }
    if (!writeTags(entry.temporary, edit.title, edit.artist, edit.album, edit.artwork, error)) return NO;
    TagLib::FileRef check(entry.temporary.fileSystemRepresentation, false);
    BOOL verified = !check.isNull() && check.tag() != nullptr &&
        (edit.title == nil || [nsString(check.tag()->title()) isEqualToString:edit.title]) &&
        (edit.artist == nil || [nsString(check.tag()->artist()) isEqualToString:edit.artist]) &&
        (edit.album == nil || [nsString(check.tag()->album()) isEqualToString:edit.album]);
    if (verified && edit.artwork != nil) {
        verified = NO;
        for (const TagLib::VariantMap& picture : check.complexProperties("PICTURE")) {
            TagLib::ByteVector bytes = picture.value("data").toByteVector();
            if (bytes.size() == edit.artwork.length && memcmp(bytes.data(), edit.artwork.bytes, bytes.size()) == 0) {
                verified = YES;
                break;
            }
        }
    }
    if (!verified) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerMetadata", 12, [@"The requested tags could not be verified: "
                stringByAppendingString:entry.source]);
        }
        return NO;
    }
    return YES;
}

BOOL checkUnchanged(const EditEntry& entry, NSError** error)
{
    struct stat information;
    if (stat(entry.source.fileSystemRepresentation, &information) != 0 || information.st_size != entry.length ||
        !sameTime(information.st_mtimespec, entry.writeTime)) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerMetadata", 13, [@"The file changed while its edits were being prepared. "
                @"Please try again:\n" stringByAppendingString:entry.source]);
        }
        return NO;
    }
    if (entry.lyricsTarget != nil) {
        struct stat lyrics;
        bool exists = lstat(entry.lyricsTarget.fileSystemRepresentation, &lyrics) == 0;
        if (exists != entry.lyricsExisted || (exists && (lyrics.st_size != entry.lyricsLength ||
                                                         !sameTime(lyrics.st_mtimespec, entry.lyricsWriteTime)))) {
            if (error != nullptr) {
                *error = mplayerError(@"MPlayerMetadata", 14,
                    @"The destination lyrics changed while preparing the edit. Please try again.");
            }
            return NO;
        }
    }
    return YES;
}

BOOL commitEdit(EditEntry& entry, NSError** error)
{
    if (entry.staged) {
        if (!replaceKeepingBackup(entry.temporary, entry.source, entry.backup, error)) return NO;
        entry.replaced = true;
    }
    if (![entry.source isEqualToString:entry.target]) {
        if (!renameNoReplace(entry.source, entry.target, error)) return NO;
        entry.renamed = true;
    }
    if (entry.lyricsTarget != nil) {
        if (entry.lyricsExisted) {
            if (!replaceKeepingBackup(entry.lyricsTemporary, entry.lyricsTarget, entry.lyricsBackup, error)) return NO;
            entry.lyricsReplaced = true;
        }
        else {
            if (!renameNoReplace(entry.lyricsTemporary, entry.lyricsTarget, error)) return NO;
            entry.copiedLyrics = true;
        }
    }
    return YES;
}

BOOL rollbackEdit(EditEntry& entry, NSError** error)
{
    NSMutableArray<NSString*>* errors = [NSMutableArray array];
    NSError* failure = nil;
    if (entry.copiedLyrics) {
        if (unlink(entry.lyricsTarget.fileSystemRepresentation) == 0 || errno == ENOENT) entry.copiedLyrics = false;
        else [errors addObject:posixError(@"Could not remove", entry.lyricsTarget, errno).localizedDescription];
    }
    if (entry.lyricsReplaced) {
        if (renameOver(entry.lyricsBackup, entry.lyricsTarget, &failure)) entry.lyricsReplaced = false;
        else [errors addObject:failure.localizedDescription];
    }
    if (entry.renamed) {
        if (renameNoReplace(entry.target, entry.source, &failure)) entry.renamed = false;
        else [errors addObject:failure.localizedDescription];
    }
    if (entry.replaced && !entry.renamed) {
        if (renameOver(entry.backup, entry.source, &failure)) entry.replaced = false;
        else [errors addObject:failure.localizedDescription];
    }
    if (errors.count == 0) return YES;
    if (error != nullptr) *error = mplayerError(@"MPlayerMetadata", 15, [errors componentsJoinedByString:@"\n"]);
    return NO;
}

NSArray<NSString*>* cleanupEdits(const std::vector<EditEntry>& entries, bool committed)
{
    NSMutableArray<NSString*>* warnings = [NSMutableArray array];
    for (const EditEntry& entry : entries) {
        NSMutableArray<NSString*>* paths = [NSMutableArray array];
        if (entry.lyricsTemporary != nil) [paths addObject:entry.lyricsTemporary];
        if (entry.staged) [paths addObject:entry.temporary];
        if (committed || !entry.replaced) [paths addObject:entry.backup];
        if (entry.lyricsBackup != nil && (committed || !entry.lyricsReplaced)) [paths addObject:entry.lyricsBackup];
        for (NSString* path in paths) {
            if (unlink(path.fileSystemRepresentation) != 0 && errno != ENOENT) {
                [warnings addObject:[NSString stringWithFormat:@"Could not remove temporary file %@: %s",
                    path, strerror(errno)]];
            }
        }
    }
    return warnings;
}

// Stages edits on hidden copies beside the originals, commits them together, then lets the caller save
// references. Any failure rolls back every committed file and copied/replaced lyrics sidecar.
NSArray<MPlayerEditedFile*>* applyFileEdit(NSArray<NSString*>* paths, MPlayerMetadataEdit* edit,
    BOOL (^saveReferences)(NSArray<MPlayerEditedFile*>* files, NSError** error),
    NSArray<NSString*>** warnings, NSError** error)
{
    if (warnings != nullptr) *warnings = @[];
    std::vector<EditEntry> entries;
    if (!planEdit(paths, edit, entries, error)) return nil;
    NSError* failure = nil;
    BOOL ok = YES;
    for (EditEntry& entry : entries) {
        if (!(ok = stageEdit(entry, edit, &failure))) break;
    }
    if (ok) {
        for (const EditEntry& entry : entries) {
            if (!(ok = checkUnchanged(entry, &failure))) break;
        }
    }
    if (ok) {
        for (EditEntry& entry : entries) {
            if (!(ok = commitEdit(entry, &failure))) break;
        }
    }
    NSMutableArray<MPlayerEditedFile*>* files = [NSMutableArray array];
    if (ok) {
        for (const EditEntry& entry : entries) {
            MPlayerEditedFile* file = [[MPlayerEditedFile alloc] init];
            file.originalPath = entry.source;
            file.filePath = entry.target;
            struct stat information;
            file.size = stat(entry.target.fileSystemRepresentation, &information) == 0 ? information.st_size : 0;
            [files addObject:file];
        }
        if (saveReferences != nil) ok = saveReferences(files, &failure);
    }
    if (ok) {
        NSArray<NSString*>* cleanup = cleanupEdits(entries, true);
        if (warnings != nullptr) *warnings = cleanup;
        return files;
    }
    NSMutableArray<NSString*>* errors = [NSMutableArray array];
    for (auto entry = entries.rbegin(); entry != entries.rend(); ++entry) {
        NSError* restore = nil;
        if (!rollbackEdit(*entry, &restore)) {
            [errors addObject:[NSString stringWithFormat:@"Could not restore %@: %@. Keep recovery backups, if present: %@%@",
                entry->source, restore.localizedDescription, entry->backup,
                entry->lyricsBackup == nil ? @"" : [@"; " stringByAppendingString:entry->lyricsBackup]]];
        }
    }
    [errors addObjectsFromArray:cleanupEdits(entries, false)];
    NSString* message = failure.localizedDescription ?: @"Unknown error.";
    if (error != nullptr) {
        *error = errors.count > 0
            ? mplayerError(@"MPlayerMetadata", 16, [NSString stringWithFormat:@"Editing failed: %@\n\n%@",
                message, [errors componentsJoinedByString:@"\n"]])
            : mplayerError(@"MPlayerMetadata", 17, [@"No file edits were kept. " stringByAppendingString:message]);
    }
    return nil;
}

} // namespace

@interface MPlayerOnlineSongLookup : NSObject <MPlayerSongLookup>
// Also search NetEase Cloud Music for lyrics, alongside LRCLIB.
@property(atomic) BOOL netEase;
@end

@implementation MPlayerOnlineSongLookup

- (NSString*)providers
{
    return self.netEase ? @"LRCLIB and NetEase Cloud Music" : @"LRCLIB";
}

- (NSArray<MPlayerSongMatch*>*)searchSongs:(MPlayerSongQuery*)query
                              cancellation:(MPlayerCancellation*)cancellation
                                     error:(NSError**)error
{
    if (trimmed(query.title).length == 0 || query.title.length > 256 || query.artist.length > 256 ||
        query.album.length > 256) {
        if (error != nullptr) {
            *error = mplayerError(@"MPlayerOnline", 1, @"Enter a song title; search fields must be at most 256 characters.");
        }
        return nil;
    }
    NSMutableString* address = [NSMutableString stringWithFormat:@"https://lrclib.net/api/search?track_name=%@",
        escapeQueryValue(query.title)];
    if (query.artist.length > 0) [address appendFormat:@"&artist_name=%@", escapeQueryValue(query.artist)];
    if (query.album.length > 0) [address appendFormat:@"&album_name=%@", escapeQueryValue(query.album)];
    if (!self.netEase) {
        NSData* data = onlineGet([NSURL URLWithString:address], 6 * 1024 * 1024, NO, cancellation, error);
        if (data == nil) return nil;
        NSArray<MPlayerSongCandidate*>* songs = parseLrclib(data, error);
        return songs == nil ? nil : rankSongs(query, songs);
    }

    // Both services in parallel; either one failing still leaves the other's results.
    __block NSArray<MPlayerSongCandidate*>* other = nil;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        other = [self searchNetEase:query cancellation:cancellation error:nullptr];
    });
    NSError* failure = nil;
    NSData* data = onlineGet([NSURL URLWithString:address], 6 * 1024 * 1024, NO, cancellation, &failure);
    NSArray<MPlayerSongCandidate*>* songs = data == nil ? nil : parseLrclib(data, &failure);
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    if (cancellation.isCancelled) {
        if (error != nullptr) *error = cancelledError();
        return nil;
    }
    // LRCLIB's error is reported when NetEase failed too or found nothing.
    if (songs == nil && other.count == 0) {
        if (error != nullptr) *error = failure;
        return nil;
    }
    return rankSongs(query, [(songs ?: @[]) arrayByAddingObjectsFromArray:other ?: @[]]);
}

// Lyrics are a request per song, so only the five best-ranked candidates get them,
// fetched in parallel. A missing lyric leaves the candidate without lyrics.
- (NSArray<MPlayerSongCandidate*>*)searchNetEase:(MPlayerSongQuery*)query
                                    cancellation:(MPlayerCancellation*)cancellation
                                           error:(NSError**)error
{
    NSData* data = onlineGet([NSURL URLWithString:netEaseSearchAddress(query)], 4 * 1024 * 1024, NO, cancellation, error);
    NSArray<MPlayerSongCandidate*>* songs = data == nil ? nil : parseNetEaseSearch(data, error);
    if (songs == nil) return nil;
    NSMutableArray<MPlayerSongCandidate*>* wanted = [NSMutableArray array];
    for (MPlayerSongMatch* match in rankSongs(query, songs)) {
        if (wanted.count == 5 || match.score < 0.5) break;
        [wanted addObject:match.song];
    }
    dispatch_apply(wanted.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t index) {
        MPlayerSongCandidate* song = wanted[index];
        NSData* lyric = onlineGet([NSURL URLWithString:netEaseLyricAddress(song.identifier)],
                                  2 * 1024 * 1024 + 65536, NO, cancellation, nullptr);
        if (lyric != nil) parseNetEaseLyric(lyric, song, nullptr);
    });
    if (cancellation.isCancelled) {
        if (error != nullptr) *error = cancelledError();
        return nil;
    }
    return songs;
}

- (NSData*)coverForSong:(MPlayerSongCandidate*)song
           cancellation:(MPlayerCancellation*)cancellation
                  error:(NSError**)error
{
    if (error != nullptr) *error = nil;
    if (song.artist.length == 0 || song.album.length == 0) return nil;
    NSString* (^quote)(NSString*) = ^NSString*(NSString* value) {
        NSString* escaped = [[value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
            stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
        return [NSString stringWithFormat:@"\"%@\"", escaped];
    };
    NSString* search = [NSString stringWithFormat:@"release:%@ AND artist:%@", quote(song.album), quote(song.artist)];
    NSURL* url = [NSURL URLWithString:[@"https://musicbrainz.org/ws/2/release/?fmt=json&limit=5&query="
        stringByAppendingString:escapeQueryValue(search)]];
    static NSLock* gate = [[NSLock alloc] init];
    static NSTimeInterval nextRequest = 0;
    [gate lock];
    NSTimeInterval wait = nextRequest - NSDate.timeIntervalSinceReferenceDate;
    NSData* data = nil;
    if (wait > 0 && !sleepCancellable(wait, cancellation)) {
        if (error != nullptr) *error = cancelledError();
    }
    else {
        data = onlineGet(url, 1024 * 1024, NO, cancellation, error);
    }
    // MusicBrainz asks clients to keep at least one second between requests.
    nextRequest = NSDate.timeIntervalSinceReferenceDate + 1.1;
    [gate unlock];
    if (data == nil) return nil;
    NSArray<NSString*>* releases = parseMusicBrainzReleases(data, song.album, song.artist, error);
    for (NSString* release in releases) {
        NSURL* cover = [NSURL URLWithString:[NSString stringWithFormat:
            @"https://coverartarchive.org/release/%@/front-250", release]];
        NSError* failure = nil;
        NSData* image = onlineGet(cover, 8 * 1024 * 1024, YES, cancellation, &failure);
        if (failure != nil) {
            if (error != nullptr) *error = failure;
            return nil;
        }
        if (image != nil) return validateArtwork(image, error) ? image : nil;
    }
    return nil;
}

@end

namespace {

NSString* lookupProviders(id<MPlayerSongLookup> lookup)
{
    return [lookup respondsToSelector:@selector(providers)] ? [lookup providers] : @"LRCLIB";
}

// The services named in the privacy notes; NetEase never receives the album.
NSString* lookupSentTo(id<MPlayerSongLookup> lookup)
{
    return [lookupProviders(lookup) isEqualToString:@"LRCLIB"]
        ? @"LRCLIB" : @"LRCLIB (title and artist also to NetEase Cloud Music)";
}

} // namespace

@interface MPlayerTableRowView : NSTableRowView
@end

@implementation MPlayerTableRowView

- (void)drawSelectionInRect:(NSRect)dirtyRect
{
    if (!self.emphasized) {
        [super drawSelectionInRect:dirtyRect];
        return;
    }
    [accentColor() setFill];
    NSRectFill(self.bounds);
}

- (NSBackgroundStyle)interiorBackgroundStyle
{
    return self.selected && self.emphasized ? NSBackgroundStyleEmphasized : NSBackgroundStyleNormal;
}

@end

@interface MPlayerTrackCellView : NSTableCellView
@property(nonatomic) BOOL playing;
@end

@implementation MPlayerTrackCellView

- (void)updateTextColor
{
    self.textField.textColor = self.backgroundStyle == NSBackgroundStyleEmphasized
        ? NSColor.alternateSelectedControlTextColor
        : self.playing ? accentColor() : NSColor.labelColor;
}

- (void)setPlaying:(BOOL)playing
{
    _playing = playing;
    [self updateTextColor];
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle
{
    [super setBackgroundStyle:backgroundStyle];
    [self updateTextColor];
}

@end

@interface MPlayerSliderCell : NSSliderCell
@end

@implementation MPlayerSliderCell

- (void)drawBarInside:(NSRect)rect flipped:(BOOL)flipped
{
    (void)flipped;
    rect.size.height = 4;
    rect.origin.y = NSMidY(self.controlView.bounds) - 2;
    NSBezierPath* track = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:2 yRadius:2];
    [NSColor.quaternaryLabelColor setFill];
    [track fill];
    CGFloat fraction = self.maxValue > self.minValue
        ? (self.doubleValue - self.minValue) / (self.maxValue - self.minValue) : 0;
    rect.size.width *= std::clamp<CGFloat>(fraction, 0, 1);
    [accentColor() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:2 yRadius:2] fill];
}

@end

@interface MPlayerVolumeSlider : NSSlider
@end

@implementation MPlayerVolumeSlider

+ (Class)cellClass
{
    return MPlayerSliderCell.class;
}

- (BOOL)adjustByPercent:(NSInteger)change
{
    if (!self.enabled) return NO;
    NSInteger percent = static_cast<NSInteger>(std::lround(self.doubleValue * 100));
    self.doubleValue = std::clamp<NSInteger>(percent + change, 0, 100) / 100.0;
    [self sendAction:self.action to:self.target];
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
    return YES;
}

- (void)keyDown:(NSEvent*)event
{
    NSString* characters = event.charactersIgnoringModifiers;
    unichar key = characters.length > 0 ? [characters characterAtIndex:0] : 0;
    if (key == NSRightArrowFunctionKey || key == NSUpArrowFunctionKey) {
        [self adjustByPercent:1];
    }
    else if (key == NSLeftArrowFunctionKey || key == NSDownArrowFunctionKey) {
        [self adjustByPercent:-1];
    }
    else {
        [super keyDown:event];
    }
}

- (void)scrollWheel:(NSEvent*)event
{
    CGFloat delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX;
    if (delta != 0) [self adjustByPercent:delta > 0 ? 1 : -1];
}

- (BOOL)accessibilityPerformIncrement
{
    return [self adjustByPercent:1];
}

- (BOOL)accessibilityPerformDecrement
{
    return [self adjustByPercent:-1];
}

- (NSString*)accessibilityValueDescription
{
    return [NSString stringWithFormat:@"%ld%%", std::lround(self.doubleValue * 100)];
}

@end

@interface MPlayerTrack : NSObject
@property(nonatomic, copy) NSString* identifier;
@property(nonatomic, copy) NSString* filePath;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* album;
@property(nonatomic) NSTimeInterval duration;
@property(nonatomic) NSInteger sampleRate;
@property(nonatomic) NSInteger channels;
@property(nonatomic) NSInteger bits;
@property(nonatomic) unsigned long long size;
@property(nonatomic, copy) NSString* issue;
@property(nonatomic, strong) NSImage* artwork;
@property(nonatomic) BOOL metadataLoaded;
- (instancetype)initWithPath:(NSString*)path;
- (NSDictionary*)dictionary;
+ (instancetype)fromDictionary:(NSDictionary*)dictionary;
@end

@implementation MPlayerTrack

- (instancetype)initWithPath:(NSString*)path
{
    self = [super init];
    if (self) {
        _identifier = NSUUID.UUID.UUIDString;
        _filePath = path.stringByStandardizingPath;
        _title = @"";
        _artist = @"";
        _album = @"";
        _issue = @"";
    }
    return self;
}

- (NSDictionary*)dictionary
{
    return @{
        @"id": self.identifier,
        @"filePath": self.filePath,
        @"title": self.title,
        @"artist": self.artist,
        @"album": self.album,
        @"duration": @(self.duration),
        @"sampleRate": @(self.sampleRate),
        @"channels": @(self.channels),
        @"bits": @(self.bits),
        @"size": @(self.size)
    };
}

+ (instancetype)fromDictionary:(NSDictionary*)dictionary
{
    NSString* path = [dictionary[@"filePath"] isKindOfClass:NSString.class]
        ? dictionary[@"filePath"] : nil;
    if (path.length == 0 || !path.isAbsolutePath || !isKnownAudioPath(path)) {
        return nil;
    }
    MPlayerTrack* track = [[MPlayerTrack alloc] initWithPath:path];
    NSString* identifier = [dictionary[@"id"] isKindOfClass:NSString.class]
        ? dictionary[@"id"] : nil;
    if (identifier.length > 0) track.identifier = identifier;
    if ([dictionary[@"title"] isKindOfClass:NSString.class]) track.title = dictionary[@"title"];
    if ([dictionary[@"artist"] isKindOfClass:NSString.class]) track.artist = dictionary[@"artist"];
    if ([dictionary[@"album"] isKindOfClass:NSString.class]) track.album = dictionary[@"album"];
    track.duration = [dictionary[@"duration"] doubleValue];
    track.sampleRate = [dictionary[@"sampleRate"] integerValue];
    track.channels = [dictionary[@"channels"] integerValue];
    track.bits = [dictionary[@"bits"] integerValue];
    track.size = [dictionary[@"size"] unsignedLongLongValue];
    return track;
}

@end

@interface MPlayerPlaylist : NSObject
@property(nonatomic, copy) NSString* identifier;
@property(nonatomic, copy) NSString* name;
@property(nonatomic, strong) NSMutableArray<MPlayerTrack*>* tracks;
- (NSDictionary*)dictionary;
+ (instancetype)fromDictionary:(NSDictionary*)dictionary;
@end

@implementation MPlayerPlaylist

- (instancetype)init
{
    self = [super init];
    if (self) {
        _identifier = NSUUID.UUID.UUIDString;
        _name = @"New playlist";
        _tracks = [NSMutableArray array];
    }
    return self;
}

- (NSDictionary*)dictionary
{
    NSMutableArray* tracks = [NSMutableArray arrayWithCapacity:self.tracks.count];
    for (MPlayerTrack* track in self.tracks) {
        [tracks addObject:track.dictionary];
    }
    return @{@"id": self.identifier, @"name": self.name, @"tracks": tracks};
}

+ (instancetype)fromDictionary:(NSDictionary*)dictionary
{
    NSString* identifier = [dictionary[@"id"] isKindOfClass:NSString.class]
        ? dictionary[@"id"] : nil;
    NSString* name = [dictionary[@"name"] isKindOfClass:NSString.class]
        ? dictionary[@"name"] : nil;
    NSArray* sourceTracks = [dictionary[@"tracks"] isKindOfClass:NSArray.class]
        ? dictionary[@"tracks"] : nil;
    if (identifier.length == 0 || name.length == 0 || sourceTracks == nil) {
        return nil;
    }
    MPlayerPlaylist* playlist = [[MPlayerPlaylist alloc] init];
    playlist.identifier = identifier;
    playlist.name = name;
    for (id value in sourceTracks) {
        if (![value isKindOfClass:NSDictionary.class]) continue;
        MPlayerTrack* track = [MPlayerTrack fromDictionary:value];
        if (track != nil) [playlist.tracks addObject:track];
    }
    return playlist;
}

@end

namespace {

NSTextField* dialogLabel(NSView* parent, NSString* text, NSRect frame)
{
    NSTextField* field = [NSTextField wrappingLabelWithString:text ?: @""];
    field.frame = frame;
    field.font = [NSFont systemFontOfSize:12];
    field.selectable = NO;
    [parent addSubview:field];
    return field;
}

NSButton* dialogButton(NSView* parent, NSString* title, id target, SEL action, NSRect frame)
{
    NSButton* button = [NSButton buttonWithTitle:title target:target action:action];
    button.frame = frame;
    [parent addSubview:button];
    return button;
}

NSTableView* dialogTable(NSView* parent, NSArray<NSArray*>* columns, id owner, NSRect frame)
{
    NSTableView* table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];
    for (NSArray* definition in columns) {
        NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:definition[0]];
        column.title = definition[1];
        column.width = [definition[2] doubleValue];
        [table addTableColumn:column];
    }
    table.dataSource = owner;
    table.delegate = owner;
    table.usesAlternatingRowBackgroundColors = YES;
    table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:frame];
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    [parent addSubview:scroll];
    return table;
}

NSString* commonTrackValue(NSArray<MPlayerTrack*>* tracks, NSString* key)
{
    NSString* first = [tracks.firstObject valueForKey:key] ?: @"";
    for (MPlayerTrack* track in tracks) {
        if (![([track valueForKey:key] ?: @"") isEqualToString:first]) return @"";
    }
    return first;
}

NSString* scoreText(double score)
{
    return [NSString stringWithFormat:@"%ld%%", std::lround(score * 100)];
}

} // namespace

// Modal window base: Cancel/close while busy cancels the work and closes once it finishes.
@interface MPlayerDialog : NSObject <NSWindowDelegate>
@property(nonatomic, strong) NSWindow* window;
@property(nonatomic, strong) NSTextField* statusLabel;
@property(nonatomic, strong) NSButton* cancelButton;
@property(nonatomic, strong) MPlayerCancellation* cancellation;
@property(nonatomic) BOOL busy;
@property(nonatomic) BOOL closeRequested;
- (instancetype)initWithTitle:(NSString*)title size:(NSSize)size;
- (NSModalResponse)runModal;
- (void)finish:(NSModalResponse)response;
- (void)requestClose:(id)sender;
- (void)finishWork;
- (void)updateControls;
@end

@implementation MPlayerDialog

- (instancetype)initWithTitle:(NSString*)title size:(NSSize)size
{
    self = [super init];
    if (self) {
        _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
              backing:NSBackingStoreBuffered defer:NO];
        _window.releasedWhenClosed = NO;
        _window.title = title;
        _window.delegate = self;
        _cancellation = [[MPlayerCancellation alloc] init];
    }
    return self;
}

- (NSModalResponse)runModal
{
    [self.window center];
    NSModalResponse response = [NSApp runModalForWindow:self.window];
    [self.window orderOut:nil];
    return response;
}

- (void)finish:(NSModalResponse)response
{
    if (NSApp.modalWindow != self.window) {
        [self.window orderOut:nil];
        return;
    }
    [NSApp stopModalWithCode:response];
    // stopModal only takes effect after the modal loop processes another event.
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
        modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}

- (BOOL)windowShouldClose:(NSWindow*)sender
{
    (void)sender;
    [self requestClose:nil];
    return NO;
}

- (void)requestClose:(id)sender
{
    (void)sender;
    [self.cancellation cancel];
    if (self.busy) {
        self.closeRequested = YES;
        self.statusLabel.stringValue = @"Cancelling; finishing any file commit already in progress...";
        return;
    }
    [self finish:NSModalResponseCancel];
}

- (void)setBusy:(BOOL)busy
{
    _busy = busy;
    [self updateControls];
}

- (void)finishWork
{
    self.busy = NO;
    if (self.closeRequested) [self finish:NSModalResponseCancel];
}

- (void)updateControls
{
}

@end

@interface MPlayerFilePropertiesDialog : MPlayerDialog
@property(nonatomic, strong) NSArray<NSButton*>* checks;
@property(nonatomic, strong) NSArray<NSTextField*>* fields;
@property(nonatomic, strong) NSButton* saveButton;
@property(nonatomic, copy) NSArray<NSNumber*>* available;
@property(nonatomic, copy) BOOL (^apply)(MPlayerMetadataEdit* edit, NSError** error);
- (instancetype)initWithTracks:(NSArray<MPlayerTrack*>*)tracks playingAffected:(BOOL)playing
                         apply:(BOOL (^)(MPlayerMetadataEdit* edit, NSError** error))apply;
@end

@implementation MPlayerFilePropertiesDialog

- (instancetype)initWithTracks:(NSArray<MPlayerTrack*>*)tracks playingAffected:(BOOL)playing
                         apply:(BOOL (^)(MPlayerMetadataEdit* edit, NSError** error))apply
{
    BOOL single = tracks.count == 1;
    self = [super initWithTitle:single ? @"Edit file properties" :
        [NSString stringWithFormat:@"Edit %lu files", tracks.count] size:NSMakeSize(580, 380)];
    if (!self) return nil;
    self.apply = apply;
    NSView* content = self.window.contentView;
    BOOL raw = NO;
    for (MPlayerTrack* track in tracks) raw = raw || isRawPath(track.filePath);
    dialogLabel(content, single
        ? @"Check only the fields to change. Title, Artist and Album are written into the audio file. "
          @"A new file name keeps the extension and copies a matching .lrc file."
        : [NSString stringWithFormat:@"Editing %lu files. File name and Title can only be changed for one file; "
          @"checked Artist and Album values are written to every selected file.", tracks.count],
        NSMakeRect(20, 318, 540, 46));
    NSArray<NSString*>* names = @[@"File name (without extension)", @"Title", @"Artist", @"Album"];
    MPlayerTrack* first = tracks.firstObject;
    NSArray<NSString*>* values = @[
        single ? first.filePath.lastPathComponent.stringByDeletingPathExtension : @"",
        single ? first.title ?: @"" : @"",
        commonTrackValue(tracks, @"artist"),
        commonTrackValue(tracks, @"album")
    ];
    self.available = @[@(single), @(single && !raw), @(!raw), @(!raw)];
    NSMutableArray<NSButton*>* checks = [NSMutableArray array];
    NSMutableArray<NSTextField*>* fields = [NSMutableArray array];
    for (NSUInteger row = 0; row < 4; ++row) {
        CGFloat y = 280 - 32 * row;
        NSButton* check = [NSButton checkboxWithTitle:names[row] target:self action:@selector(checkChanged:)];
        check.frame = NSMakeRect(20, y, 210, 24);
        NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(235, y, 325, 24)];
        field.stringValue = values[row];
        field.placeholderString = row == 0 && single ? [@"." stringByAppendingString:first.filePath.pathExtension] : @"";
        field.accessibilityLabel = names[row];
        [content addSubview:check];
        [content addSubview:field];
        [checks addObject:check];
        [fields addObject:field];
    }
    self.checks = checks;
    self.fields = fields;
    NSMutableArray<NSString*>* notes = [NSMutableArray array];
    if (!single) [notes addObject:@"File name and Title are disabled for multiple files."];
    if (raw) {
        [notes addObject:@"RAW/PCM files have no embedded Title, Artist, Album or picture storage; "
                         @"only the file name of a single file can be changed."];
    }
    [notes addObject:@"A checked empty field clears that tag. Existing files are never overwritten."];
    if (playing) [notes addObject:@"Saving these edits stops and closes the currently open track."];
    dialogLabel(content, [notes componentsJoinedByString:@"\n"], NSMakeRect(20, 92, 540, 64));
    self.statusLabel = dialogLabel(content, @"", NSMakeRect(20, 50, 540, 38));
    self.statusLabel.textColor = NSColor.systemRedColor;
    self.cancelButton = dialogButton(content, @"Cancel", self, @selector(requestClose:), NSMakeRect(380, 12, 90, 30));
    self.cancelButton.keyEquivalent = @"\033";
    self.saveButton = dialogButton(content, @"Save", self, @selector(save:), NSMakeRect(475, 12, 90, 30));
    self.saveButton.keyEquivalent = @"\r";
    [self updateControls];
    return self;
}

- (void)checkChanged:(id)sender
{
    (void)sender;
    [self updateControls];
}

- (void)updateControls
{
    BOOL any = NO;
    for (NSUInteger row = 0; row < self.checks.count; ++row) {
        BOOL available = self.available[row].boolValue;
        if (!available) self.checks[row].state = NSControlStateValueOff;
        BOOL on = self.checks[row].state == NSControlStateValueOn;
        self.checks[row].enabled = available && !self.busy;
        self.fields[row].enabled = available && on && !self.busy;
        any = any || on;
    }
    self.saveButton.enabled = any && !self.busy;
}

- (void)save:(id)sender
{
    (void)sender;
    if (self.busy || !self.saveButton.enabled) return;
    [self.window makeFirstResponder:nil];
    MPlayerMetadataEdit* edit = [[MPlayerMetadataEdit alloc] init];
    NSArray<NSString*>* values = @[self.fields[0].stringValue, self.fields[1].stringValue,
                                   self.fields[2].stringValue, self.fields[3].stringValue];
    if (self.checks[0].state == NSControlStateValueOn) edit.fileName = trimmed(values[0]);
    if (self.checks[1].state == NSControlStateValueOn) edit.title = values[1];
    if (self.checks[2].state == NSControlStateValueOn) edit.artist = values[2];
    if (self.checks[3].state == NSControlStateValueOn) edit.album = values[3];
    self.busy = YES;
    self.statusLabel.stringValue = @"";
    NSError* error = nil;
    BOOL saved = self.apply(edit, &error);
    self.busy = NO;
    if (saved) [self finish:NSModalResponseOK];
    else self.statusLabel.stringValue = error.localizedDescription ?: @"The files could not be edited.";
}

@end

@interface MPlayerFetchPropertiesDialog : MPlayerDialog <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
@property(nonatomic, strong) id<MPlayerSongLookup> lookup;
@property(nonatomic, copy) BOOL (^apply)(MPlayerMetadataEdit* edit, NSError** error);
@property(nonatomic, copy) NSString* filePath;
@property(nonatomic) NSTimeInterval duration;
@property(nonatomic) BOOL raw;
@property(nonatomic) BOOL selecting;
@property(nonatomic, copy) NSArray<MPlayerSongMatch*>* matches;
@property(nonatomic, copy) NSArray<MPlayerSongMatch*>* lyricMatches;
@property(nonatomic, strong) NSArray<NSButton*>* checks;
@property(nonatomic, strong) NSArray<NSTextField*>* fields;
@property(nonatomic, strong) NSTableView* candidatesTable;
@property(nonatomic, strong) NSTableView* lyricsTable;
@property(nonatomic, strong) NSTextView* previewView;
@property(nonatomic, strong) NSButton* lyricsCheck;
@property(nonatomic, strong) NSButton* coverCheck;
@property(nonatomic, strong) NSButton* searchButton;
@property(nonatomic, strong) NSButton* saveButton;
- (instancetype)initWithTrack:(MPlayerTrack*)track lookup:(id<MPlayerSongLookup>)lookup
                        apply:(BOOL (^)(MPlayerMetadataEdit* edit, NSError** error))apply;
- (void)search:(id)sender;
@end

@implementation MPlayerFetchPropertiesDialog

- (instancetype)initWithTrack:(MPlayerTrack*)track lookup:(id<MPlayerSongLookup>)lookup
                        apply:(BOOL (^)(MPlayerMetadataEdit* edit, NSError** error))apply
{
    self = [super initWithTitle:@"Fetch property" size:NSMakeSize(880, 780)];
    if (!self) return nil;
    self.lookup = lookup;
    self.apply = apply;
    self.filePath = track.filePath;
    self.duration = track.duration;
    self.raw = isRawPath(track.filePath);
    self.matches = @[];
    self.lyricMatches = @[];
    NSView* content = self.window.contentView;
    dialogLabel(content, [NSString stringWithFormat:@"Online lookup is only run on request. Song title, artist and album "
        @"are sent to %@; duration is compared locally. picture lookup uses MusicBrainz / Cover Art Archive. "
        @"No audio or full paths are uploaded.", lookupSentTo(lookup)], NSMakeRect(20, 734, 840, 34));
    dialogLabel(content, @"Choose a possible match, review the values, and check only what to save. Scores are "
        @"name/duration similarity, not a guarantee. Saving stops playback if this file is currently open.",
        NSMakeRect(20, 696, 840, 34));
    MPlayerSongQuery* query = songQueryFor(track.filePath, track.title, track.artist, track.album, track.duration);
    NSArray<NSString*>* names = @[@"File name (without extension)", @"Title", @"Artist", @"Album"];
    NSArray<NSString*>* values = @[track.filePath.lastPathComponent.stringByDeletingPathExtension,
                                   query.title, query.artist, query.album];
    NSMutableArray<NSButton*>* checks = [NSMutableArray array];
    NSMutableArray<NSTextField*>* fields = [NSMutableArray array];
    for (NSUInteger row = 0; row < 4; ++row) {
        CGFloat y = 660 - 30 * row;
        NSButton* check = [NSButton checkboxWithTitle:names[row] target:self action:@selector(checkChanged:)];
        check.frame = NSMakeRect(20, y, 220, 24);
        check.state = row > 0 && !self.raw ? NSControlStateValueOn : NSControlStateValueOff;
        NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(245, y, 615, 24)];
        field.stringValue = values[row];
        field.accessibilityLabel = names[row];
        if (row > 0) field.delegate = self;
        [content addSubview:check];
        [content addSubview:field];
        [checks addObject:check];
        [fields addObject:field];
    }
    self.checks = checks;
    self.fields = fields;
    self.searchButton = dialogButton(content, @"Refresh lyrics list", self, @selector(search:),
                                     NSMakeRect(20, 534, 180, 30));
    if (self.raw) {
        dialogLabel(content, @"RAW/PCM can save its file name and an .lrc sidecar, but has no embedded tags or "
            @"picture storage.", NSMakeRect(210, 534, 650, 30));
    }
    dialogLabel(content, [NSString stringWithFormat:@"Possible properties (%@)", lookupProviders(lookup)],
                NSMakeRect(20, 508, 840, 18));
    self.candidatesTable = dialogTable(content, @[
        @[@"score", @"Score", @55], @[@"title", @"Title", @190], @[@"artist", @"Artist", @160],
        @[@"album", @"Album", @170], @[@"length", @"Length", @60], @[@"lyrics", @"Lyrics", @140]
    ], self, NSMakeRect(20, 368, 840, 136));
    dialogLabel(content, @"Possible lyrics - select a version to preview", NSMakeRect(20, 342, 840, 18));
    self.lyricsTable = dialogTable(content, @[
        @[@"score", @"Score", @55], @[@"title", @"Title", @130], @[@"artist", @"Artist", @110],
        @[@"lyrics", @"Lyrics", @100]
    ], self, NSMakeRect(20, 158, 420, 180));
    NSScrollView* previewScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(450, 158, 410, 180)];
    previewScroll.hasVerticalScroller = YES;
    previewScroll.borderType = NSBezelBorder;
    self.previewView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 395, 180)];
    self.previewView.editable = NO;
    self.previewView.autoresizingMask = NSViewWidthSizable;
    self.previewView.accessibilityLabel = @"Lyrics preview";
    previewScroll.documentView = self.previewView;
    [content addSubview:previewScroll];
    self.lyricsCheck = [NSButton checkboxWithTitle:@"Save selected lyrics as .lrc (replaces existing sidecar)"
                                            target:nil action:nil];
    self.lyricsCheck.frame = NSMakeRect(20, 126, 840, 22);
    self.lyricsCheck.state = NSControlStateValueOn;
    [content addSubview:self.lyricsCheck];
    self.coverCheck = [NSButton checkboxWithTitle:@"Fetch and save album picture (replaces existing front cover)"
                                           target:nil action:nil];
    self.coverCheck.frame = NSMakeRect(20, 102, 840, 22);
    [content addSubview:self.coverCheck];
    self.statusLabel = dialogLabel(content, @"", NSMakeRect(20, 52, 840, 42));
    self.cancelButton = dialogButton(content, @"Cancel", self, @selector(requestClose:), NSMakeRect(675, 12, 90, 30));
    self.cancelButton.keyEquivalent = @"\033";
    self.saveButton = dialogButton(content, @"Save", self, @selector(save:), NSMakeRect(770, 12, 90, 30));
    [self updateControls];
    return self;
}

- (NSModalResponse)runModal
{
    [self search:nil];
    return [super runModal];
}

- (MPlayerSongQuery*)currentQuery
{
    return [MPlayerSongQuery queryWithTitle:trimmed(self.fields[1].stringValue)
        artist:trimmed(self.fields[2].stringValue) album:trimmed(self.fields[3].stringValue) duration:self.duration];
}

- (void)checkChanged:(id)sender
{
    (void)sender;
    [self updateControls];
}

- (void)updateControls
{
    for (NSUInteger row = 0; row < self.checks.count; ++row) {
        BOOL available = row == 0 || !self.raw;
        if (!available) self.checks[row].state = NSControlStateValueOff;
        self.checks[row].enabled = available && !self.busy;
        self.fields[row].enabled = !self.busy && (row == 0 ? self.checks[0].state == NSControlStateValueOn : YES);
    }
    if (self.raw) self.coverCheck.state = NSControlStateValueOff;
    self.coverCheck.enabled = !self.raw && !self.busy;
    self.lyricsCheck.enabled = !self.busy;
    self.searchButton.enabled = !self.busy;
    self.saveButton.enabled = !self.busy;
    self.candidatesTable.enabled = !self.busy;
    self.lyricsTable.enabled = !self.busy;
}

- (void)reloadLists
{
    [self.candidatesTable reloadData];
    [self.lyricsTable reloadData];
    [self updatePreview];
}

- (void)updatePreview
{
    NSInteger row = self.lyricsTable.selectedRow;
    self.previewView.string = row >= 0 && row < static_cast<NSInteger>(self.lyricMatches.count)
        ? self.lyricMatches[row].song.lyricsText : @"";
}

- (void)search:(id)sender
{
    (void)sender;
    if (self.busy) return;
    MPlayerSongQuery* query = [self currentQuery];
    self.matches = @[];
    self.lyricMatches = @[];
    [self.candidatesTable deselectAll:nil];
    [self.lyricsTable deselectAll:nil];
    [self reloadLists];
    if (query.title.length == 0) {
        self.statusLabel.stringValue = @"Enter a song title, then refresh the lyrics list.";
        return;
    }
    self.busy = YES;
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Searching %@...", lookupProviders(self.lookup)];
    id<MPlayerSongLookup> lookup = self.lookup;
    MPlayerCancellation* cancellation = self.cancellation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError* error = nil;
        NSArray<MPlayerSongMatch*>* found = [lookup searchSongs:query cancellation:cancellation error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (found != nil) {
                self.matches = found;
                self.lyricMatches = [found filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
                    ^BOOL(MPlayerSongMatch* match, NSDictionary* bindings) {
                    (void)bindings;
                    return match.song.lyricsText.length > 0;
                }]];
                [self reloadLists];
                self.statusLabel.stringValue = found.count == 0
                    ? @"No candidates found. Adjust the title/artist and refresh."
                    : [NSString stringWithFormat:@"%lu candidate(s). Select a match to fill its properties; "
                        @"nothing is saved yet.", found.count];
            }
            else {
                self.statusLabel.stringValue = cancellation.isCancelled ? @"Cancelled." :
                    [@"Lookup failed: " stringByAppendingString:error.localizedDescription ?: @"unknown error"];
            }
            [self finishWork];
        });
    });
}

- (void)save:(id)sender
{
    (void)sender;
    if (self.busy) return;
    [self.window makeFirstResponder:nil];
    MPlayerMetadataEdit* edit = [[MPlayerMetadataEdit alloc] init];
    if (self.checks[0].state == NSControlStateValueOn) edit.fileName = trimmed(self.fields[0].stringValue);
    if (self.checks[1].state == NSControlStateValueOn) edit.title = self.fields[1].stringValue;
    if (self.checks[2].state == NSControlStateValueOn) edit.artist = self.fields[2].stringValue;
    if (self.checks[3].state == NSControlStateValueOn) edit.album = self.fields[3].stringValue;
    NSInteger lyricRow = self.lyricsTable.selectedRow;
    if (self.lyricsCheck.state == NSControlStateValueOn && lyricRow >= 0 &&
        lyricRow < static_cast<NSInteger>(self.lyricMatches.count)) {
        edit.lyrics = self.lyricMatches[lyricRow].song.lyricsText;
        edit.replaceLyrics = YES;
    }
    BOOL cover = self.coverCheck.state == NSControlStateValueOn && !self.raw;
    self.busy = YES;
    self.statusLabel.stringValue = @"Preparing the selected changes...";
    void (^commit)(NSData*) = ^(NSData* artwork) {
        edit.artwork = artwork;
        edit.replaceArtwork = artwork != nil;
        NSError* error = nil;
        if (self.apply(edit, &error)) {
            self.busy = NO;
            self.closeRequested = NO;
            [self finish:NSModalResponseOK];
            return;
        }
        self.statusLabel.stringValue = [@"Save failed: " stringByAppendingString:
            error.localizedDescription ?: @"unknown error"];
        [self finishWork];
    };
    if (!cover) {
        commit(nil);
        return;
    }
    MPlayerSongQuery* query = [self currentQuery];
    MPlayerSongCandidate* song = [[MPlayerSongCandidate alloc] init];
    song.title = query.title;
    song.artist = query.artist;
    song.album = query.album;
    song.duration = query.duration;
    id<MPlayerSongLookup> lookup = self.lookup;
    MPlayerCancellation* cancellation = self.cancellation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError* error = nil;
        NSData* artwork = [lookup coverForSong:song cancellation:cancellation error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (cancellation.isCancelled) {
                self.statusLabel.stringValue = @"Cancelled.";
                [self finishWork];
                return;
            }
            if (artwork == nil) {
                self.statusLabel.stringValue = [@"Save failed: " stringByAppendingString:error != nil
                    ? error.localizedDescription
                    : @"No exact album/artist cover was found. Uncheck the picture option to save other changes."];
                [self finishWork];
                return;
            }
            commit(artwork);
        });
    });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView
{
    return static_cast<NSInteger>(tableView == self.candidatesTable ? self.matches.count : self.lyricMatches.count);
}

- (id)tableView:(NSTableView*)tableView objectValueForTableColumn:(NSTableColumn*)column row:(NSInteger)row
{
    NSArray<MPlayerSongMatch*>* source = tableView == self.candidatesTable ? self.matches : self.lyricMatches;
    if (row < 0 || row >= static_cast<NSInteger>(source.count)) return @"";
    MPlayerSongMatch* match = source[row];
    NSString* identifier = column.identifier;
    if ([identifier isEqualToString:@"score"]) return scoreText(match.score);
    if ([identifier isEqualToString:@"title"]) return match.song.title;
    if ([identifier isEqualToString:@"artist"]) return match.song.artist;
    if ([identifier isEqualToString:@"album"]) return match.song.album;
    if ([identifier isEqualToString:@"length"]) return match.song.duration > 0 ? formatTime(match.song.duration) : @"";
    NSString* kind = match.song.instrumental && match.song.lyricsText.length == 0 ? @"Instrumental" : match.song.lyricsKind;
    return match.song.netEase ? [kind stringByAppendingString:@", NetEase"] : kind;
}

- (BOOL)tableView:(NSTableView*)tableView shouldEditTableColumn:(NSTableColumn*)column row:(NSInteger)row
{
    (void)tableView;
    (void)column;
    (void)row;
    return NO;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification
{
    if (notification.object == self.lyricsTable) {
        [self updatePreview];
        return;
    }
    NSInteger row = self.candidatesTable.selectedRow;
    if (row < 0 || row >= static_cast<NSInteger>(self.matches.count)) return;
    MPlayerSongMatch* match = self.matches[row];
    self.selecting = YES;
    self.fields[1].stringValue = match.song.title;
    self.fields[2].stringValue = match.song.artist;
    self.fields[3].stringValue = match.song.album;
    self.selecting = NO;
    self.lyricMatches = [self.matches filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(MPlayerSongMatch* candidate, NSDictionary* bindings) {
        (void)bindings;
        return candidate.song.lyricsText.length > 0;
    }]];
    [self.lyricsTable reloadData];
    NSUInteger lyricRow = [self.lyricMatches indexOfObjectIdenticalTo:match];
    if (lyricRow != NSNotFound) {
        [self.lyricsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:lyricRow] byExtendingSelection:NO];
        [self.lyricsTable scrollRowToVisible:static_cast<NSInteger>(lyricRow)];
    }
    else {
        [self.lyricsTable deselectAll:nil];
    }
    [self updatePreview];
}

- (void)controlTextDidChange:(NSNotification*)notification
{
    if (self.selecting || ![self.fields containsObject:notification.object] ||
        notification.object == self.fields.firstObject) return;
    [self.candidatesTable deselectAll:nil];
    self.lyricMatches = @[];
    [self.lyricsTable reloadData];
    [self updatePreview];
    self.statusLabel.stringValue = @"Properties changed. Refresh lyrics list to search with these values.";
}

@end

@interface MPlayerPlaylistFetchDialog : MPlayerDialog <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, strong) id<MPlayerSongLookup> lookup;
@property(nonatomic, copy) BOOL (^apply)(NSString* path, MPlayerMetadataEdit* edit, NSError** error);
@property(nonatomic, copy) NSArray<NSDictionary*>* entries;
@property(nonatomic, strong) NSMutableArray<NSString*>* results;
@property(nonatomic, strong) NSTableView* resultsTable;
@property(nonatomic, strong) NSButton* startButton;
@property(nonatomic) NSTimeInterval delay;
@property(nonatomic) BOOL started;
- (instancetype)initWithTracks:(NSArray<MPlayerTrack*>*)tracks lookup:(id<MPlayerSongLookup>)lookup
                         apply:(BOOL (^)(NSString* path, MPlayerMetadataEdit* edit, NSError** error))apply;
@end

@implementation MPlayerPlaylistFetchDialog

- (instancetype)initWithTracks:(NSArray<MPlayerTrack*>*)tracks lookup:(id<MPlayerSongLookup>)lookup
                         apply:(BOOL (^)(NSString* path, MPlayerMetadataEdit* edit, NSError** error))apply
{
    self = [super initWithTitle:@"Fetch playlist properties" size:NSMakeSize(780, 470)];
    if (!self) return nil;
    self.lookup = lookup;
    self.apply = apply;
    self.delay = 0.25;
    self.results = [NSMutableArray array];
    NSMutableArray<NSDictionary*>* entries = [NSMutableArray array];
    for (MPlayerTrack* track in tracks) {
        [entries addObject:@{@"path": track.filePath, @"title": track.title ?: @"", @"artist": track.artist ?: @"",
                             @"album": track.album ?: @"", @"duration": @(track.duration)}];
    }
    self.entries = entries;
    NSView* content = self.window.contentView;
    dialogLabel(content, [NSString stringWithFormat:@"Look up %lu file(s) in this playlist? This sends song names, "
        @"artists and albums to %@, with MusicBrainz / Cover Art Archive used for missing pictures; duration is "
        @"compared locally. Audio and full paths are never uploaded.\n\nOnly an unambiguous exact title/artist match "
        @"within 3 seconds is saved. Known albums must also match. Unknown artists and ambiguous results need "
        @"individual review. File names, existing lyrics and artwork are preserved. Saving the currently open file "
        @"stops playback. Cancellation keeps completed files.", tracks.count, lookupSentTo(lookup)], NSMakeRect(20, 334, 740, 120));
    self.statusLabel = dialogLabel(content, @"", NSMakeRect(20, 292, 740, 36));
    self.resultsTable = dialogTable(content, @[@[@"result", @"Results", @720]], self, NSMakeRect(20, 56, 740, 230));
    self.resultsTable.headerView = nil;
    self.cancelButton = dialogButton(content, @"Close", self, @selector(requestClose:), NSMakeRect(470, 12, 100, 30));
    self.cancelButton.keyEquivalent = @"\033";
    self.startButton = dialogButton(content, @"Fetch confident matches", self, @selector(start:),
                                    NSMakeRect(575, 12, 190, 30));
    self.startButton.keyEquivalent = @"\r";
    return self;
}

- (void)updateControls
{
    self.startButton.enabled = !self.busy && !self.started;
    self.cancelButton.title = self.busy ? @"Cancel" : @"Close";
}

- (void)post:(dispatch_block_t)block
{
    dispatch_async(dispatch_get_main_queue(), block);
}

- (void)addResult:(NSString*)result
{
    [self.results addObject:result];
    [self.resultsTable reloadData];
    [self.resultsTable scrollRowToVisible:static_cast<NSInteger>(self.results.count) - 1];
}

- (void)start:(id)sender
{
    (void)sender;
    if (self.busy || self.started) return;
    self.started = YES;
    self.busy = YES;
    [self.results removeAllObjects];
    [self.resultsTable reloadData];
    NSArray<NSDictionary*>* entries = self.entries;
    id<MPlayerSongLookup> lookup = self.lookup;
    MPlayerCancellation* cancellation = self.cancellation;
    BOOL (^apply)(NSString*, MPlayerMetadataEdit*, NSError**) = self.apply;
    NSTimeInterval delay = self.delay;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger updated = 0, skipped = 0, failed = 0, pictureWarnings = 0;
        BOOL cancelled = NO;
        NSMutableSet<NSString*>* seen = [NSMutableSet set];
        for (NSDictionary* entry in entries) {
            if (cancellation.isCancelled) {
                cancelled = YES;
                break;
            }
            NSString* path = entry[@"path"];
            if ([seen containsObject:path.lowercaseString]) continue;
            [seen addObject:path.lowercaseString];
            NSString* name = path.lastPathComponent;
            [self post:^{
                self.statusLabel.stringValue = [NSString stringWithFormat:@"Looking up %@...", name];
            }];
            NSString* result = nil;
            MPlayerSongQuery* query = songQueryFor(path, entry[@"title"], entry[@"artist"], entry[@"album"],
                                                   [entry[@"duration"] doubleValue]);
            NSError* error = nil;
            NSArray<MPlayerSongMatch*>* matches = query.title.length == 0 ? @[] :
                [lookup searchSongs:query cancellation:cancellation error:&error];
            MPlayerSongCandidate* song = matches == nil ? nil : automaticMatch(query, matches);
            NSString* warning = nil;
            if (song != nil) (void)loadLyricsForPath(path, &warning);
            if (cancellation.isCancelled) {
                cancelled = YES;
                break;
            }
            if (matches == nil) {
                ++failed;
                result = [NSString stringWithFormat:@"%@: failed - %@", name, error.localizedDescription];
            }
            else if (song == nil) {
                ++skipped;
                result = [name stringByAppendingString:
                    @": skipped - no confident, unambiguous match. Use Fetch property to review."];
            }
            else if (warning != nil) {
                ++failed;
                result = [NSString stringWithFormat:@"%@: failed - %@", name, warning];
            }
            else {
                BOOL raw = isRawPath(path);
                BOOL hasLyrics = pathPresent(lyricsSidecarPath(path)) || trimmed(readEmbeddedLyrics(path)).length > 0;
                NSString* lyrics = !hasLyrics && song.lyricsText.length > 0 ? song.lyricsText : nil;
                NSData* artwork = nil;
                NSString* pictureNote = @"";
                if (!raw && !hasEmbeddedPicture(path)) {
                    NSError* coverError = nil;
                    artwork = [lookup coverForSong:song cancellation:cancellation error:&coverError];
                    if (cancellation.isCancelled) {
                        cancelled = YES;
                        break;
                    }
                    if (artwork == nil) {
                        pictureNote = coverError != nil
                            ? [@"; picture lookup failed: " stringByAppendingString:coverError.localizedDescription]
                            : @"; no exact cover available";
                    }
                }
                if (raw && lyrics == nil) {
                    ++skipped;
                    result = [name stringByAppendingString:@": skipped - RAW has no tags and no new lyrics were found."];
                }
                else {
                    MPlayerMetadataEdit* edit = [[MPlayerMetadataEdit alloc] init];
                    edit.lyrics = lyrics;
                    if (!raw) {
                        edit.title = song.title;
                        edit.artist = song.artist;
                        edit.album = song.album;
                        edit.artwork = artwork;
                    }
                    __block BOOL saved = NO;
                    __block NSString* failure = nil;
                    dispatch_sync(dispatch_get_main_queue(), ^{
                        NSError* applyError = nil;
                        saved = apply(path, edit, &applyError);
                        failure = applyError.localizedDescription;
                    });
                    if (saved) {
                        ++updated;
                        if (pictureNote.length > 0) ++pictureWarnings;
                        result = [NSString stringWithFormat:@"%@: updated%@", name, pictureNote];
                    }
                    else {
                        ++failed;
                        result = [NSString stringWithFormat:@"%@: failed - %@", name, failure ?: @"unknown error"];
                    }
                }
            }
            [self post:^{
                [self addResult:result];
            }];
            if (!sleepCancellable(delay, cancellation)) {
                cancelled = YES;
                break;
            }
        }
        NSString* summary = cancelled
            ? [NSString stringWithFormat:@"Cancelled: %ld completed file(s) kept, %ld skipped, %ld failed.",
                updated, skipped, failed]
            : [NSString stringWithFormat:@"%ld updated, %ld skipped, %ld failed; %ld picture warning(s). "
                @"No files were renamed.", updated, skipped, failed, pictureWarnings];
        [self post:^{
            self.statusLabel.stringValue = summary;
            [self finishWork];
        }];
    });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView
{
    (void)tableView;
    return static_cast<NSInteger>(self.results.count);
}

- (id)tableView:(NSTableView*)tableView objectValueForTableColumn:(NSTableColumn*)column row:(NSInteger)row
{
    (void)tableView;
    (void)column;
    return row >= 0 && row < static_cast<NSInteger>(self.results.count) ? self.results[row] : @"";
}

- (BOOL)tableView:(NSTableView*)tableView shouldEditTableColumn:(NSTableColumn*)column row:(NSInteger)row
{
    (void)tableView;
    (void)column;
    (void)row;
    return NO;
}

@end

// The playback surface shared by AVAudioPlayer (native formats and raw PCM) and FFPlayer (everything else).
@protocol MPlayerPlayback <NSObject>
@property(nonatomic, readonly, getter=isPlaying) BOOL playing;
@property(nonatomic, readonly) NSTimeInterval duration;
@property(nonatomic) NSTimeInterval currentTime;
@property(nonatomic) float volume;
- (BOOL)prepareToPlay;
- (BOOL)play;
- (void)pause;
- (void)stop;
@end

@interface AVAudioPlayer (MPlayerPlayback) <MPlayerPlayback>
@end
@implementation AVAudioPlayer (MPlayerPlayback)
@end

@interface FFPlayer (MPlayerPlayback) <MPlayerPlayback>
@end
@implementation FFPlayer (MPlayerPlayback)
@end

@interface MPlayerAppDelegate : NSObject
    <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
     AVAudioPlayerDelegate, NSMenuItemValidation, NSSplitViewDelegate>
@property(nonatomic, strong) NSWindow* window;
@property(nonatomic, strong) NSTableView* playlistTable;
@property(nonatomic, strong) NSTableView* trackTable;
@property(nonatomic, strong) NSTextField* playlistHeading;
@property(nonatomic, strong) NSTextField* playlistSummary;
@property(nonatomic, strong) NSTextField* infoTitle;
@property(nonatomic, strong) NSTextField* infoArtistAlbum;
@property(nonatomic, strong) NSTextField* infoFormat;
@property(nonatomic, strong) NSTextField* infoPath;
@property(nonatomic, strong) NSImageView* artworkView;
@property(nonatomic, strong) NSView* infoDetails;
@property(nonatomic, strong) NSView* playbackControls;
@property(nonatomic, strong) NSSplitView* infoSplitView;
@property(nonatomic, strong) NSButton* infoToggleButton;
@property(nonatomic, strong) NSMenuItem* showInfoMenuItem;
@property(nonatomic, strong) NSMenuItem* showLyricsMenuItem;
@property(nonatomic, strong) NSLayoutConstraint* artworkWidth;
@property(nonatomic, strong) NSLayoutConstraint* infoTextLeading;
@property(nonatomic, strong) NSLayoutConstraint* infoTextTrailingWithLyrics;
@property(nonatomic, strong) NSLayoutConstraint* infoTextTrailingWithoutLyrics;
@property(nonatomic, strong) NSLayoutConstraint* lyricsTop;
@property(nonatomic, strong) NSLayoutConstraint* lyricsBottom;
@property(nonatomic, strong) NSScrollView* lyricsScroll;
@property(nonatomic, strong) NSTextView* lyricsView;
@property(nonatomic, strong) NSButton* nowPlayingButton;
@property(nonatomic, strong) NSTextField* playbackStateLabel;
@property(nonatomic, strong) NSTextField* timeLabel;
@property(nonatomic, strong) NSTextField* statusLabel;
@property(nonatomic, strong) NSButton* rawStatusButton;
@property(nonatomic, strong) NSSlider* positionSlider;
@property(nonatomic, strong) NSSlider* volumeSlider;
@property(nonatomic, strong) NSTextField* volumeLabel;
@property(nonatomic, strong) NSButton* playButton;
@property(nonatomic, strong) NSButton* muteButton;
@property(nonatomic, strong) NSPopUpButton* modePopup;
@property(nonatomic, strong) NSMutableArray<MPlayerPlaylist*>* playlists;
@property(nonatomic, strong) MPlayerPlaylist* selectedPlaylist;
@property(nonatomic, strong) MPlayerPlaylist* playingPlaylist;
@property(nonatomic, strong) MPlayerTrack* selectedTrack;
@property(nonatomic, strong) MPlayerTrack* playingTrack;
@property(nonatomic, strong) id<MPlayerPlayback> player;
@property(nonatomic, strong) NSTimer* positionTimer;
@property(nonatomic, strong) NSArray<NSDictionary*>* lyricLines;
@property(nonatomic) NSInteger currentLyric;
@property(nonatomic) float unmutedVolume;
@property(nonatomic) BOOL draggingPosition;
@property(nonatomic, strong) NSMutableArray<NSString*>* playbackHistory;
@property(nonatomic, strong) id<MPlayerSongLookup> songLookup;
@property(nonatomic, strong) MPlayerDialog* activeDialog;
@property(nonatomic) BOOL editingFiles;
// Most recently used first: @{Playlist, Track, Position}, at most kMaxPlaylistMemory entries.
@property(nonatomic, strong) NSMutableArray<NSDictionary*>* playlistMemory;
@property(nonatomic) BOOL restoringSelection;
@end

@implementation MPlayerAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification*)notification
{
    (void)notification;
    self.playlists = [NSMutableArray array];
    self.playbackHistory = [NSMutableArray array];
    self.currentLyric = -1;
    [self registerDefaults];
    NSArray<NSString*>* ffmpegRouted = nil;
    gAudioExtensions = formatProbeLoad(NSUserDefaults.standardUserDefaults, @MPLAYER_VERSION, NO, &ffmpegRouted);
    gFFmpegExtensions = ffmpegRouted;
    [self applyAppearance];
    [self loadLibrary];
    [self buildMenus];
    [self buildWindow];
    [self restoreSelection];
    NSMutableArray<NSString*>* startupPaths = [NSMutableArray array];
    NSArray<NSString*>* arguments = NSProcessInfo.processInfo.arguments;
    for (NSUInteger index = 1; index < arguments.count; ++index) {
        NSString* path = arguments[index].stringByStandardizingPath;
        if (path.isAbsolutePath && [[NSFileManager defaultManager] fileExistsAtPath:path] &&
            isSupportedPath(path)) {
            [startupPaths addObject:path];
        }
    }
    if (startupPaths.count > 0) {
        if (self.selectedPlaylist == nil) [self createPlaylistNamed:@"Opened files"];
        [self addPaths:startupPaths];
    }
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender
{
    (void)sender;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification*)notification
{
    (void)notification;
    [self saveSettings];
    [self.player stop];
}

- (void)application:(NSApplication*)application openURLs:(NSArray<NSURL*>*)urls
{
    (void)application;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSURL* url in urls) {
        if (url.isFileURL) [paths addObject:url.path];
    }
    if (paths.count == 0) return;
    if (self.selectedPlaylist == nil) {
        [self createPlaylistNamed:@"Opened files"];
    }
    [self addPaths:paths];
}

- (void)registerDefaults
{
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        kDefaultsRawRate: @16000,
        kDefaultsRawChannels: @1,
        kDefaultsRawBits: @16,
        kDefaultsVolume: @0.75,
        kDefaultsMode: @0,
        kDefaultsTheme: @"System",
        kDefaultsAccent: @"Blue",
        kDefaultsInfoExpanded: @YES,
        kDefaultsShowLyrics: @YES,
        kDefaultsNetEaseLyrics: @NO,
        kDefaultsInfoPanelHeight: @270
    }];
}

- (void)refreshAppearanceInView:(NSView*)view
{
    if ([view isKindOfClass:NSButton.class]) {
        NSButton* button = (NSButton*)view;
        button.contentTintColor = accentColor();
        button.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPaletteColors:@[accentColor()]];
    }
    view.needsDisplay = YES;
    for (NSView* child in view.subviews) [self refreshAppearanceInView:child];
}

- (void)applyAppearance
{
    NSString* theme = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsTheme];
    if ([theme isEqualToString:@"Light"]) {
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    }
    else if ([theme isEqualToString:@"Dark"]) {
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    }
    else {
        NSApp.appearance = nil;
    }
    [self refreshAppearanceInView:self.window.contentView];
    [self.window.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.artworkView.layer.backgroundColor = NSColor.quaternaryLabelColor.CGColor;
    }];
    [self.playlistTable reloadData];
    [self.trackTable reloadData];
    self.currentLyric = -1;
    [self updateLyrics];
}

- (void)refreshRawStatus
{
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    self.rawStatusButton.title = [NSString stringWithFormat:@"Raw %ld Hz | %@ | %ld-bit",
        [defaults integerForKey:kDefaultsRawRate],
        [defaults integerForKey:kDefaultsRawChannels] == 2 ? @"Stereo" : @"Mono",
        [defaults integerForKey:kDefaultsRawBits]];
}

- (void)loadLibrary
{
    NSString* root = libraryDirectory();
    NSArray<NSString*>* files =
        [[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:nil];
    for (NSString* file in [files sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        if (![file hasSuffix:@".playlist.json"]) continue;
        NSString* path = [root stringByAppendingPathComponent:file];
        NSData* data = [NSData dataWithContentsOfFile:path];
        if (data == nil) continue;
        id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![value isKindOfClass:NSDictionary.class]) continue;
        MPlayerPlaylist* playlist = [MPlayerPlaylist fromDictionary:value];
        if (playlist != nil) [self.playlists addObject:playlist];
    }
    NSArray<NSString*>* order =
        [[NSUserDefaults standardUserDefaults] stringArrayForKey:kDefaultsPlaylistOrder];
    if (order.count > 0) {
        [self.playlists sortUsingComparator:^NSComparisonResult(MPlayerPlaylist* left,
                                                                MPlayerPlaylist* right) {
            NSUInteger leftIndex = [order indexOfObject:left.identifier];
            NSUInteger rightIndex = [order indexOfObject:right.identifier];
            if (leftIndex == NSNotFound) leftIndex = NSUIntegerMax;
            if (rightIndex == NSNotFound) rightIndex = NSUIntegerMax;
            if (leftIndex < rightIndex) return NSOrderedAscending;
            if (leftIndex > rightIndex) return NSOrderedDescending;
            return [left.name localizedCaseInsensitiveCompare:right.name];
        }];
    }
}

- (void)savePlaylistOrder
{
    NSMutableArray<NSString*>* order = [NSMutableArray arrayWithCapacity:self.playlists.count];
    for (MPlayerPlaylist* playlist in self.playlists) [order addObject:playlist.identifier];
    [[NSUserDefaults standardUserDefaults] setObject:order forKey:kDefaultsPlaylistOrder];
}

- (void)savePlaylist:(MPlayerPlaylist*)playlist
{
    NSError* error = nil;
    if (![self writePlaylist:playlist error:&error] && error != nil) [self showError:error.localizedDescription];
}

- (BOOL)writePlaylist:(MPlayerPlaylist*)playlist error:(NSError**)outError
{
    if (playlist == nil) return YES;
    NSString* file = [playlist.identifier stringByAppendingString:@".playlist.json"];
    NSString* path = [libraryDirectory() stringByAppendingPathComponent:file];
    NSData* data = [NSJSONSerialization dataWithJSONObject:playlist.dictionary
                                                   options:NSJSONWritingPrettyPrinted error:nil];
    if (data == nil) return YES;
    NSString* temporary = [path stringByAppendingFormat:@".%@.tmp", NSUUID.UUID.UUIDString];
    NSError* error = nil;
    if ([data writeToFile:temporary options:NSDataWritingAtomic error:&error]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [[NSFileManager defaultManager] replaceItemAtURL:[NSURL fileURLWithPath:path]
                                               withItemAtURL:[NSURL fileURLWithPath:temporary]
                                              backupItemName:nil options:0
                                     resultingItemURL:nil error:&error];
        }
        else {
            [[NSFileManager defaultManager] moveItemAtPath:temporary toPath:path error:&error];
        }
    }
    [[NSFileManager defaultManager] removeItemAtPath:temporary error:nil];
    if (error != nil && outError != nullptr) *outError = error;
    return error == nil;
}

- (void)saveSettings
{
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:self.volumeSlider.doubleValue forKey:kDefaultsVolume];
    [defaults setInteger:self.modePopup.indexOfSelectedItem forKey:kDefaultsMode];
    if (self.selectedPlaylist != nil) {
        [defaults setObject:self.selectedPlaylist.identifier forKey:kDefaultsSelectedPlaylist];
    }
    [self savePlaylistOrder];
    if (self.playingPlaylist != nil && self.playingTrack != nil) {
        [defaults setObject:self.playingPlaylist.identifier forKey:kDefaultsLastPlaylist];
        [defaults setObject:self.playingTrack.identifier forKey:kDefaultsLastTrack];
    }
    [self rememberPlayingPosition];
    [defaults setObject:[self.playlistMemory copy] forKey:kDefaultsPlaylistMemory];
}

- (NSMutableArray<NSDictionary*>*)playlistMemory
{
    if (_playlistMemory != nil) return _playlistMemory;
    _playlistMemory = [NSMutableArray array];
    NSArray* stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kDefaultsPlaylistMemory];
    NSMutableSet<NSString*>* seen = [NSMutableSet set];
    for (id value in stored) {
        if (_playlistMemory.count >= kMaxPlaylistMemory) break;
        if (![value isKindOfClass:NSDictionary.class]) continue;
        NSDictionary* entry = value;
        id playlist = entry[@"Playlist"];
        id track = entry[@"Track"];
        id position = entry[@"Position"];
        if (![playlist isKindOfClass:NSString.class] || [playlist length] == 0 ||
            ![track isKindOfClass:NSString.class] || [track length] == 0 ||
            [seen containsObject:playlist]) continue;
        double seconds = [position isKindOfClass:NSNumber.class] ? [position doubleValue] : 0;
        if (!std::isfinite(seconds) || seconds < 0) seconds = 0;
        [seen addObject:playlist];
        [_playlistMemory addObject:@{@"Playlist": playlist, @"Track": track, @"Position": @(seconds)}];
    }
    return _playlistMemory;
}

- (NSUInteger)memoryIndexForPlaylist:(NSString*)playlistID
{
    if (playlistID.length == 0) return NSNotFound;
    return [self.playlistMemory indexOfObjectPassingTest:^BOOL(NSDictionary* entry, NSUInteger index, BOOL* stop) {
        (void)index;
        (void)stop;
        return [entry[@"Playlist"] isEqualToString:playlistID];
    }];
}

- (NSDictionary*)recallPlaylist:(NSString*)playlistID
{
    NSUInteger index = [self memoryIndexForPlaylist:playlistID];
    return index == NSNotFound ? nil : self.playlistMemory[index];
}

- (void)rememberPlaylist:(NSString*)playlistID track:(NSString*)trackID position:(NSTimeInterval)position
{
    if (playlistID.length == 0 || trackID.length == 0) return;
    if (!std::isfinite(position) || position < 0) position = 0;
    NSUInteger index = [self memoryIndexForPlaylist:playlistID];
    if (index != NSNotFound) [self.playlistMemory removeObjectAtIndex:index];
    [self.playlistMemory insertObject:@{@"Playlist": playlistID, @"Track": trackID, @"Position": @(position)}
                              atIndex:0];
    while (self.playlistMemory.count > kMaxPlaylistMemory) [self.playlistMemory removeLastObject];
}

- (void)forgetPlaylist:(NSString*)playlistID
{
    NSUInteger index = [self memoryIndexForPlaylist:playlistID];
    if (index != NSNotFound) [self.playlistMemory removeObjectAtIndex:index];
}

// The remembered file for a playlist, falling back to the last played file from older settings.
- (NSString*)rememberedTrackIDFor:(MPlayerPlaylist*)playlist
{
    NSString* trackID = [self recallPlaylist:playlist.identifier][@"Track"];
    if (trackID != nil) return trackID;
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    return [[defaults stringForKey:kDefaultsLastPlaylist] isEqualToString:playlist.identifier]
        ? [defaults stringForKey:kDefaultsLastTrack] : nil;
}

- (BOOL)isPlayingTrack:(MPlayerTrack*)track inPlaylist:(MPlayerPlaylist*)playlist
{
    return self.player != nil && track != nil && playlist != nil &&
        [track.identifier isEqualToString:self.playingTrack.identifier] &&
        [playlist.identifier isEqualToString:self.playingPlaylist.identifier];
}

- (void)rememberSelection
{
    MPlayerPlaylist* playlist = self.selectedPlaylist;
    MPlayerTrack* track = self.selectedTrack;
    if (playlist == nil || track == nil) return;
    NSTimeInterval position = 0;
    if ([self isPlayingTrack:track inPlaylist:playlist]) position = self.player.currentTime;
    else {
        NSDictionary* entry = [self recallPlaylist:playlist.identifier];
        if ([entry[@"Track"] isEqualToString:track.identifier]) position = [entry[@"Position"] doubleValue];
    }
    [self rememberPlaylist:playlist.identifier track:track.identifier position:position];
}

// Keeps the playing file's position current while it is still its playlist's remembered file.
- (void)rememberPlayingPosition
{
    if (self.player == nil || self.playingPlaylist == nil || self.playingTrack == nil) return;
    NSUInteger index = [self memoryIndexForPlaylist:self.playingPlaylist.identifier];
    if (index == NSNotFound) return;
    NSDictionary* entry = self.playlistMemory[index];
    if (![entry[@"Track"] isEqualToString:self.playingTrack.identifier]) return;
    NSTimeInterval position = self.player.currentTime;
    if (!std::isfinite(position) || position < 0) position = 0;
    if ([entry[@"Position"] doubleValue] == position) return;
    self.playlistMemory[index] = @{@"Playlist": entry[@"Playlist"], @"Track": entry[@"Track"],
                                   @"Position": @(position)};
}

- (void)buildMenus
{
    NSMenu* main = [[NSMenu alloc] initWithTitle:@"Main"];
    NSMenuItem* appRoot = [[NSMenuItem alloc] initWithTitle:@"MPlayer" action:nil keyEquivalent:@""];
    NSMenu* app = [[NSMenu alloc] initWithTitle:@"MPlayer"];
    [app addItemWithTitle:@"About MPlayer" action:@selector(showAbout:) keyEquivalent:@""].target = self;
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:@"Settings..." action:@selector(showSettings:) keyEquivalent:@","].target = self;
    [app addItemWithTitle:@"Detect Supported Formats" action:@selector(detectFormats:) keyEquivalent:@""].target = self;
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:@"Quit MPlayer" action:@selector(terminate:) keyEquivalent:@"q"];
    appRoot.submenu = app;
    [main addItem:appRoot];

    NSMenuItem* fileRoot = [[NSMenuItem alloc] initWithTitle:@"File" action:nil keyEquivalent:@""];
    NSMenu* file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"New Playlist..." action:@selector(newPlaylist:) keyEquivalent:@"n"].target = self;
    [file addItemWithTitle:@"Add Files..." action:@selector(addFiles:) keyEquivalent:@"o"].target = self;
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:@"Open Library Folder" action:@selector(openLibrary:) keyEquivalent:@""].target = self;
    fileRoot.submenu = file;
    [main addItem:fileRoot];

    NSMenuItem* viewRoot = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
    NSMenu* view = [[NSMenu alloc] initWithTitle:@"View"];
    self.showInfoMenuItem = [view addItemWithTitle:@"Show File Information"
        action:@selector(toggleFileInfo:) keyEquivalent:@""];
    self.showInfoMenuItem.target = self;
    self.showLyricsMenuItem = [view addItemWithTitle:@"Show Lyrics"
        action:@selector(toggleLyrics:) keyEquivalent:@""];
    self.showLyricsMenuItem.target = self;
    viewRoot.submenu = view;
    [main addItem:viewRoot];

    NSMenuItem* playbackRoot = [[NSMenuItem alloc] initWithTitle:@"Playback" action:nil keyEquivalent:@""];
    NSMenu* playback = [[NSMenu alloc] initWithTitle:@"Playback"];
    [playback addItemWithTitle:@"Play / Pause" action:@selector(playPause:) keyEquivalent:@" "].target = self;
    [playback addItemWithTitle:@"Stop" action:@selector(stop:) keyEquivalent:@"."].target = self;
    [playback addItem:[NSMenuItem separatorItem]];
    NSMenuItem* previous = [playback addItemWithTitle:@"Previous Track"
                                               action:@selector(previous:) keyEquivalent:@"["];
    previous.target = self;
    NSMenuItem* next = [playback addItemWithTitle:@"Next Track"
                                           action:@selector(next:) keyEquivalent:@"]"];
    next.target = self;
    playbackRoot.submenu = playback;
    [main addItem:playbackRoot];

    NSMenuItem* trackRoot = [[NSMenuItem alloc] initWithTitle:@"Track" action:nil keyEquivalent:@""];
    NSMenu* track = [[NSMenu alloc] initWithTitle:@"Track"];
    [track addItemWithTitle:@"Open in MSap" action:@selector(openInMSap:) keyEquivalent:@"m"].target = self;
    [track addItemWithTitle:@"Reveal in Finder" action:@selector(revealTrack:) keyEquivalent:@"r"].target = self;
    [track addItemWithTitle:@"Edit File Properties..." action:@selector(editTrackProperties:) keyEquivalent:@"e"].target = self;
    [track addItemWithTitle:@"Fetch Property..." action:@selector(fetchTrackProperties:) keyEquivalent:@"f"].target = self;
    [track addItemWithTitle:@"Fetch Confident Matches for Playlist..."
                     action:@selector(fetchPlaylistProperties:) keyEquivalent:@""].target = self;
    [track addItem:[NSMenuItem separatorItem]];
    [track addItemWithTitle:@"Move Up" action:@selector(moveTrackUp:) keyEquivalent:@""].target = self;
    [track addItemWithTitle:@"Move Down" action:@selector(moveTrackDown:) keyEquivalent:@""].target = self;
    [track addItemWithTitle:@"Remove from Playlist" action:@selector(removeTrack:) keyEquivalent:@"\177"].target = self;
    trackRoot.submenu = track;
    [main addItem:trackRoot];

    NSMenuItem* helpRoot = [[NSMenuItem alloc] initWithTitle:@"Help" action:nil keyEquivalent:@""];
    NSMenu* help = [[NSMenu alloc] initWithTitle:@"Help"];
    [help addItemWithTitle:@"MPlayer Help" action:@selector(showHelp:) keyEquivalent:@"?"].target = self;
    helpRoot.submenu = help;
    NSApp.helpMenu = help;
    [main addItem:helpRoot];
    NSApp.mainMenu = main;
}

- (void)buildWindow
{
    NSRect frame = NSMakeRect(0, 0, 1180, 780);
    self.window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"MPlayer";
    self.window.minSize = NSMakeSize(900, 620);
    self.window.delegate = self;
    self.window.tabbingMode = NSWindowTabbingModeDisallowed;
    [self.window center];
    [self.window setFrameAutosaveName:@"MPlayerMainWindow"];

    NSView* root = self.window.contentView;
    NSSplitView* horizontal = [[NSSplitView alloc] initWithFrame:root.bounds];
    horizontal.vertical = YES;
    horizontal.dividerStyle = NSSplitViewDividerStyleThin;
    horizontal.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [root addSubview:horizontal];

    NSView* playlistPanel = [self buildPlaylistPanel];
    NSSplitView* right = [[NSSplitView alloc] initWithFrame:NSZeroRect];
    self.infoSplitView = right;
    right.delegate = self;
    right.vertical = NO;
    right.dividerStyle = NSSplitViewDividerStyleThin;
    right.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(infoSplitViewDidResize:)
        name:NSViewFrameDidChangeNotification object:right];
    [right addSubview:[self buildTrackPanel]];
    [right addSubview:[self buildInfoPanel]];
    [horizontal addSubview:playlistPanel];
    [horizontal addSubview:right];
    [horizontal setHoldingPriority:NSLayoutPriorityDefaultHigh forSubviewAtIndex:0];
    [right.widthAnchor constraintGreaterThanOrEqualToConstant:560].active = YES;
    [horizontal setPosition:235 ofDividerAtIndex:0];
    [right setPosition:430 ofDividerAtIndex:0];

    self.statusLabel = label(@"Ready", 12, NSFontWeightRegular);
    self.rawStatusButton = [NSButton buttonWithTitle:@"" target:self action:@selector(showSettings:)];
    self.rawStatusButton.bordered = NO;
    self.rawStatusButton.font = [NSFont systemFontOfSize:12];
    self.rawStatusButton.toolTip = @"Raw PCM format - click to change settings";
    self.rawStatusButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.rawStatusButton setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                                forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self refreshRawStatus];
    NSVisualEffectView* status = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    status.material = NSVisualEffectMaterialHeaderView;
    status.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    status.translatesAutoresizingMaskIntoConstraints = NO;
    [status addSubview:self.statusLabel];
    [status addSubview:self.rawStatusButton];
    [root addSubview:status];
    horizontal.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [horizontal.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:8],
        [horizontal.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-8],
        [horizontal.topAnchor constraintEqualToAnchor:root.topAnchor constant:8],
        [horizontal.bottomAnchor constraintEqualToAnchor:status.topAnchor constant:-8],
        [status.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [status.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [status.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [status.heightAnchor constraintEqualToConstant:28],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:status.leadingAnchor constant:10],
        [self.statusLabel.centerYAnchor constraintEqualToAnchor:status.centerYAnchor],
        [self.statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:
            self.rawStatusButton.leadingAnchor constant:-12],
        [self.rawStatusButton.trailingAnchor constraintEqualToAnchor:status.trailingAnchor constant:-10],
        [self.rawStatusButton.centerYAnchor constraintEqualToAnchor:status.centerYAnchor]
    ]];
    [self applyAppearance];
    [root layoutSubtreeIfNeeded];
    [self updateInfoVisibility];
    [self resizeInfoPanel];
}

- (NSView*)buildPlaylistPanel
{
    NSView* panel = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 235, 700)];
    NSVisualEffectView* header = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    header.material = NSVisualEffectMaterialHeaderView;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    NSTextField* title = label(@"Playlists", 16, NSFontWeightSemibold);
    NSButton* add = symbolButton(@"plus", @"New playlist", self, @selector(newPlaylist:));
    [header addSubview:title];
    [header addSubview:add];

    self.playlistTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"playlist"];
    column.width = 220;
    [self.playlistTable addTableColumn:column];
    self.playlistTable.headerView = nil;
    self.playlistTable.delegate = self;
    self.playlistTable.dataSource = self;
    self.playlistTable.rowHeight = 46;
    self.playlistTable.target = self;
    self.playlistTable.doubleAction = @selector(renamePlaylist:);
    [self.playlistTable registerForDraggedTypes:@[kAudioPasteboardType]];
    self.playlistTable.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleGap;
    NSMenu* playlistMenu = [[NSMenu alloc] initWithTitle:@"Playlist"];
    [playlistMenu addItemWithTitle:@"Rename..." action:@selector(renamePlaylist:) keyEquivalent:@""].target = self;
    [playlistMenu addItemWithTitle:@"Move Up" action:@selector(movePlaylistUp:) keyEquivalent:@""].target = self;
    [playlistMenu addItemWithTitle:@"Move Down" action:@selector(movePlaylistDown:) keyEquivalent:@""].target = self;
    [playlistMenu addItemWithTitle:@"Delete" action:@selector(deletePlaylist:) keyEquivalent:@""].target = self;
    self.playlistTable.menu = playlistMenu;
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.documentView = self.playlistTable;
    scroll.hasVerticalScroller = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField* footer = label(@"Listening lists are saved automatically.\nRemoving an item never deletes its audio file.",
                                11, NSFontWeightRegular);
    footer.textColor = NSColor.secondaryLabelColor;
    footer.maximumNumberOfLines = 3;
    footer.lineBreakMode = NSLineBreakByWordWrapping;
    [panel addSubview:header];
    [panel addSubview:scroll];
    [panel addSubview:footer];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.heightAnchor constraintEqualToConstant:46],
        [title.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:12],
        [title.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [add.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-8],
        [add.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:footer.topAnchor constant:-8],
        [footer.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:12],
        [footer.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-10],
        [footer.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-10]
    ]];
    return panel;
}

- (NSView*)buildTrackPanel
{
    NSView* panel = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 900, 430)];
    NSVisualEffectView* header = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    header.material = NSVisualEffectMaterialHeaderView;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    self.playlistHeading = label(@"Select or create a playlist", 16, NSFontWeightSemibold);
    self.playlistSummary = label(@"", 12, NSFontWeightRegular);
    self.playlistSummary.textColor = NSColor.secondaryLabelColor;
    NSButton* add = symbolButton(@"plus", @"Add files", self, @selector(addFiles:));
    NSButton* edit = symbolButton(@"pencil", @"Edit selected file properties",
                                  self, @selector(editTrackProperties:));
    NSButton* fetch = symbolButton(@"arrow.clockwise", @"Fetch confident matches for this playlist",
                                   self, @selector(fetchPlaylistProperties:));
    NSButton* more = symbolButton(@"ellipsis.circle", @"Playlist options", self, @selector(showPlaylistMenu:));
    [header addSubview:self.playlistHeading];
    [header addSubview:self.playlistSummary];
    [header addSubview:add];
    [header addSubview:edit];
    [header addSubview:fetch];
    [header addSubview:more];

    self.trackTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSArray* columns = @[
        @[@"sequence", @"#", @44],
        @[@"file", @"File name", @210],
        @[@"title", @"Title", @160],
        @[@"artist", @"Artist", @130],
        @[@"duration", @"Length", @72],
        @[@"album", @"Album", @130],
        @[@"type", @"Type", @62]
    ];
    for (NSArray* definition in columns) {
        NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:definition[0]];
        column.title = definition[1];
        column.width = [definition[2] doubleValue];
        column.minWidth = [definition[0] isEqualToString:@"file"] ? 150 : 44;
        [self.trackTable addTableColumn:column];
    }
    self.trackTable.delegate = self;
    self.trackTable.dataSource = self;
    self.trackTable.allowsMultipleSelection = YES;
    self.trackTable.usesAlternatingRowBackgroundColors = YES;
    self.trackTable.target = self;
    self.trackTable.doubleAction = @selector(playSelected:);
    [self.trackTable registerForDraggedTypes:@[NSPasteboardTypeFileURL, kAudioPasteboardType]];
    self.trackTable.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleGap;
    NSMenu* trackMenu = [[NSMenu alloc] initWithTitle:@"Track"];
    [trackMenu addItemWithTitle:@"Play" action:@selector(playSelected:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Open in MSap" action:@selector(openInMSap:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Reveal in Finder" action:@selector(revealTrack:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Edit File Properties..." action:@selector(editTrackProperties:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Fetch Property..." action:@selector(fetchTrackProperties:) keyEquivalent:@""].target = self;
    [trackMenu addItem:[NSMenuItem separatorItem]];
    [trackMenu addItemWithTitle:@"Move Up" action:@selector(moveTrackUp:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Move Down" action:@selector(moveTrackDown:) keyEquivalent:@""].target = self;
    [trackMenu addItemWithTitle:@"Remove from Playlist" action:@selector(removeTrack:) keyEquivalent:@""].target = self;
    self.trackTable.menu = trackMenu;
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.documentView = self.trackTable;
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:header];
    [panel addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.heightAnchor constraintEqualToConstant:46],
        [self.playlistHeading.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:12],
        [self.playlistHeading.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [self.playlistSummary.trailingAnchor constraintEqualToAnchor:more.leadingAnchor constant:-10],
        [self.playlistSummary.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [fetch.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-8],
        [fetch.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [edit.trailingAnchor constraintEqualToAnchor:fetch.leadingAnchor constant:-5],
        [edit.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [add.trailingAnchor constraintEqualToAnchor:edit.leadingAnchor constant:-5],
        [add.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [more.trailingAnchor constraintEqualToAnchor:add.leadingAnchor constant:-5],
        [more.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor]
    ]];
    return panel;
}

- (NSView*)buildInfoPanel
{
    NSView* panel = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 900, 270)];
    NSView* details = [[NSView alloc] initWithFrame:NSZeroRect];
    self.infoDetails = details;
    details.translatesAutoresizingMaskIntoConstraints = NO;
    self.artworkView = [[NSImageView alloc] initWithFrame:NSZeroRect];
    self.artworkView.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.artworkView.translatesAutoresizingMaskIntoConstraints = NO;
    self.artworkView.wantsLayer = YES;
    self.artworkView.layer.backgroundColor = NSColor.quaternaryLabelColor.CGColor;
    self.infoTitle = label(@"Select an audio file", 19, NSFontWeightSemibold);
    self.infoArtistAlbum = label(@"Add files to a playlist, then double-click a row to listen.",
                                 13, NSFontWeightRegular);
    self.infoArtistAlbum.textColor = NSColor.secondaryLabelColor;
    self.infoFormat = label(@"RAW / PCM, WAV, MP3, M4A, AAC, AIFF, CAF, FLAC, WMA, Ogg, Opus and APE", 12, NSFontWeightRegular);
    self.infoPath = label(@"", 11, NSFontWeightRegular);
    self.infoPath.textColor = NSColor.secondaryLabelColor;
    for (NSView* view in @[self.artworkView, self.infoTitle, self.infoArtistAlbum,
                           self.infoFormat, self.infoPath]) {
        [view setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow - 1
                                      forOrientation:NSLayoutConstraintOrientationHorizontal];
        [details addSubview:view];
    }

    self.lyricsView = [[NSTextView alloc] initWithFrame:NSZeroRect];
    self.lyricsView.editable = NO;
    self.lyricsView.selectable = YES;
    self.lyricsView.drawsBackground = NO;
    self.lyricsView.textContainerInset = NSMakeSize(8, 8);
    self.lyricsView.font = [NSFont systemFontOfSize:13];
    self.lyricsView.minSize = NSZeroSize;
    self.lyricsView.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    self.lyricsView.verticallyResizable = YES;
    self.lyricsView.horizontallyResizable = NO;
    self.lyricsView.autoresizingMask = NSViewWidthSizable;
    self.lyricsView.textContainer.widthTracksTextView = YES;
    self.lyricsScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.lyricsScroll.documentView = self.lyricsView;
    self.lyricsScroll.hasVerticalScroller = YES;
    self.lyricsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.lyricsScroll.contentView.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(lyricsViewportDidChange:)
        name:NSViewFrameDidChangeNotification object:self.lyricsScroll.contentView];
    [details addSubview:self.lyricsScroll];

    NSVisualEffectView* controls = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    self.playbackControls = controls;
    controls.material = NSVisualEffectMaterialHeaderView;
    controls.translatesAutoresizingMaskIntoConstraints = NO;
    self.nowPlayingButton = [NSButton buttonWithTitle:@"No track playing"
        target:self action:@selector(showPlayingTrack:)];
    self.nowPlayingButton.bordered = NO;
    self.nowPlayingButton.alignment = NSTextAlignmentLeft;
    self.nowPlayingButton.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    self.nowPlayingButton.lineBreakMode = NSLineBreakByTruncatingTail;
    self.nowPlayingButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.nowPlayingButton.enabled = NO;
    self.nowPlayingButton.toolTip = @"Select the playing file and show its information and lyrics";
    [self.nowPlayingButton setAccessibilityLabel:@"Show playing file"];
    self.playbackStateLabel = label(@"Stopped", 12, NSFontWeightRegular);
    self.playbackStateLabel.textColor = NSColor.secondaryLabelColor;
    self.infoToggleButton = symbolButton(@"chevron.down", @"Hide file information",
        self, @selector(toggleFileInfo:));
    self.positionSlider = [NSSlider sliderWithValue:0 minValue:0 maxValue:1
                                            target:self action:@selector(positionChanged:)];
    self.positionSlider.cell = [[MPlayerSliderCell alloc] init];
    self.positionSlider.minValue = 0;
    self.positionSlider.maxValue = 1;
    self.positionSlider.target = self;
    self.positionSlider.action = @selector(positionChanged:);
    self.positionSlider.translatesAutoresizingMaskIntoConstraints = NO;
    self.positionSlider.continuous = YES;
    self.timeLabel = label(@"0:00 / 0:00", 12, NSFontWeightRegular);
    self.timeLabel.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    self.timeLabel.alignment = NSTextAlignmentRight;
    self.playButton = symbolButton(@"play.fill", @"Play / Pause", self, @selector(playPause:));
    NSButton* previous = symbolButton(@"backward.end.fill", @"Previous", self, @selector(previous:));
    NSButton* back = symbolButton(@"gobackward.5", @"Back 5 seconds", self, @selector(backFive:));
    NSButton* stop = symbolButton(@"stop.fill", @"Stop", self, @selector(stop:));
    NSButton* forward = symbolButton(@"goforward.5", @"Forward 5 seconds", self, @selector(forwardFive:));
    NSButton* next = symbolButton(@"forward.end.fill", @"Next", self, @selector(next:));
    double volume = std::round(std::clamp([NSUserDefaults.standardUserDefaults doubleForKey:kDefaultsVolume],
        0.0, 1.0) * 100) / 100;
    self.muteButton = symbolButton(volume == 0 ? @"speaker.slash.fill" : @"speaker.wave.2.fill",
        @"Mute", self, @selector(toggleMute:));
    self.volumeSlider = [MPlayerVolumeSlider sliderWithValue:volume minValue:0 maxValue:1
        target:self action:@selector(volumeChanged:)];
    self.volumeSlider.translatesAutoresizingMaskIntoConstraints = NO;
    self.volumeSlider.continuous = YES;
    self.volumeSlider.toolTip = @"Volume (1% steps)";
    [self.volumeSlider setAccessibilityLabel:@"Volume"];
    self.volumeLabel = label([NSString stringWithFormat:@"%ld%%", std::lround(volume * 100)],
        12, NSFontWeightRegular);
    self.volumeLabel.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    self.volumeLabel.alignment = NSTextAlignmentRight;
    self.unmutedVolume = self.volumeSlider.floatValue > 0 ? self.volumeSlider.floatValue : 0.75f;
    self.modePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.modePopup addItemsWithTitles:@[
        @"One file only", @"In order", @"List loop", @"Shuffle", @"Random", @"One file loop"
    ]];
    self.modePopup.translatesAutoresizingMaskIntoConstraints = NO;
    self.modePopup.target = self;
    self.modePopup.action = @selector(modeChanged:);
    NSInteger savedMode = [[NSUserDefaults standardUserDefaults] integerForKey:kDefaultsMode];
    [self.modePopup selectItemAtIndex:std::clamp<NSInteger>(savedMode, 0, 5)];
    for (NSView* view in @[self.nowPlayingButton, self.playbackStateLabel, self.infoToggleButton, self.positionSlider,
                           self.timeLabel, previous, back, stop, self.playButton, forward,
                           next, self.muteButton, self.volumeSlider, self.volumeLabel, self.modePopup]) {
        [controls addSubview:view];
    }
    [panel addSubview:details];
    [panel addSubview:controls];
    self.artworkWidth = [self.artworkView.widthAnchor constraintEqualToConstant:98];
    self.infoTextLeading = [self.infoTitle.leadingAnchor constraintEqualToAnchor:
        self.artworkView.trailingAnchor constant:14];
    self.infoTextTrailingWithLyrics = [self.infoTitle.trailingAnchor constraintEqualToAnchor:
        self.lyricsScroll.leadingAnchor constant:-14];
    self.infoTextTrailingWithoutLyrics = [self.infoTitle.trailingAnchor constraintEqualToAnchor:
        details.trailingAnchor constant:-14];
    self.lyricsTop = [self.lyricsScroll.topAnchor constraintEqualToAnchor:details.topAnchor constant:8];
    self.lyricsBottom = [self.lyricsScroll.bottomAnchor constraintEqualToAnchor:details.bottomAnchor constant:-8];
    NSLayoutConstraint* lyricsWidth = [self.lyricsScroll.widthAnchor
        constraintEqualToAnchor:details.widthAnchor multiplier:0.45];
    lyricsWidth.priority = NSLayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [details.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [details.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [details.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [details.bottomAnchor constraintEqualToAnchor:controls.topAnchor],
        [controls.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [controls.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [controls.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
        [controls.heightAnchor constraintEqualToConstant:104],

        [self.artworkView.leadingAnchor constraintEqualToAnchor:details.leadingAnchor constant:14],
        [self.artworkView.topAnchor constraintEqualToAnchor:details.topAnchor constant:14],
        self.artworkWidth,
        [self.artworkView.heightAnchor constraintEqualToConstant:98],
        self.infoTextLeading,
        self.infoTextTrailingWithLyrics,
        [self.infoTitle.topAnchor constraintEqualToAnchor:details.topAnchor constant:17],
        [self.infoArtistAlbum.leadingAnchor constraintEqualToAnchor:self.infoTitle.leadingAnchor],
        [self.infoArtistAlbum.trailingAnchor constraintEqualToAnchor:self.infoTitle.trailingAnchor],
        [self.infoArtistAlbum.topAnchor constraintEqualToAnchor:self.infoTitle.bottomAnchor constant:5],
        [self.infoFormat.leadingAnchor constraintEqualToAnchor:self.infoTitle.leadingAnchor],
        [self.infoFormat.trailingAnchor constraintEqualToAnchor:self.infoTitle.trailingAnchor],
        [self.infoFormat.topAnchor constraintEqualToAnchor:self.infoArtistAlbum.bottomAnchor constant:12],
        [self.infoPath.leadingAnchor constraintEqualToAnchor:self.infoTitle.leadingAnchor],
        [self.infoPath.trailingAnchor constraintEqualToAnchor:self.infoTitle.trailingAnchor],
        [self.infoPath.topAnchor constraintEqualToAnchor:self.infoFormat.bottomAnchor constant:7],
        [self.lyricsScroll.trailingAnchor constraintEqualToAnchor:details.trailingAnchor constant:-10],
        self.lyricsTop,
        self.lyricsBottom,
        [self.lyricsScroll.widthAnchor constraintGreaterThanOrEqualToConstant:280],
        lyricsWidth,

        [self.nowPlayingButton.leadingAnchor constraintEqualToAnchor:controls.leadingAnchor constant:12],
        [self.nowPlayingButton.topAnchor constraintEqualToAnchor:controls.topAnchor constant:9],
        [self.nowPlayingButton.trailingAnchor constraintLessThanOrEqualToAnchor:
            self.playbackStateLabel.leadingAnchor constant:-12],
        [self.infoToggleButton.trailingAnchor constraintEqualToAnchor:controls.trailingAnchor constant:-12],
        [self.infoToggleButton.centerYAnchor constraintEqualToAnchor:self.nowPlayingButton.centerYAnchor],
        [self.playbackStateLabel.trailingAnchor constraintEqualToAnchor:self.infoToggleButton.leadingAnchor constant:-10],
        [self.playbackStateLabel.centerYAnchor constraintEqualToAnchor:self.nowPlayingButton.centerYAnchor],
        [self.positionSlider.leadingAnchor constraintEqualToAnchor:controls.leadingAnchor constant:12],
        [self.positionSlider.trailingAnchor constraintEqualToAnchor:self.timeLabel.leadingAnchor constant:-10],
        [self.positionSlider.topAnchor constraintEqualToAnchor:self.nowPlayingButton.bottomAnchor constant:6],
        [self.timeLabel.trailingAnchor constraintEqualToAnchor:controls.trailingAnchor constant:-12],
        [self.timeLabel.centerYAnchor constraintEqualToAnchor:self.positionSlider.centerYAnchor],
        [self.timeLabel.widthAnchor constraintEqualToConstant:120],
        [previous.leadingAnchor constraintEqualToAnchor:controls.leadingAnchor constant:12],
        [previous.bottomAnchor constraintEqualToAnchor:controls.bottomAnchor constant:-8],
        [back.leadingAnchor constraintEqualToAnchor:previous.trailingAnchor constant:4],
        [back.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [stop.leadingAnchor constraintEqualToAnchor:back.trailingAnchor constant:4],
        [stop.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [self.playButton.leadingAnchor constraintEqualToAnchor:stop.trailingAnchor constant:4],
        [self.playButton.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [forward.leadingAnchor constraintEqualToAnchor:self.playButton.trailingAnchor constant:4],
        [forward.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [next.leadingAnchor constraintEqualToAnchor:forward.trailingAnchor constant:4],
        [next.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [self.modePopup.trailingAnchor constraintEqualToAnchor:controls.trailingAnchor constant:-12],
        [self.modePopup.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [self.modePopup.widthAnchor constraintEqualToConstant:138],
        [self.volumeLabel.trailingAnchor constraintEqualToAnchor:self.modePopup.leadingAnchor constant:-10],
        [self.volumeLabel.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [self.volumeLabel.widthAnchor constraintEqualToConstant:40],
        [self.volumeSlider.trailingAnchor constraintEqualToAnchor:self.volumeLabel.leadingAnchor constant:-6],
        [self.volumeSlider.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor],
        [self.volumeSlider.widthAnchor constraintEqualToConstant:90],
        [self.muteButton.trailingAnchor constraintEqualToAnchor:self.volumeSlider.leadingAnchor constant:-5],
        [self.muteButton.centerYAnchor constraintEqualToAnchor:previous.centerYAnchor]
    ]];
    return panel;
}

- (void)updateInfoVisibility
{
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    BOOL expanded = [defaults boolForKey:kDefaultsInfoExpanded];
    BOOL showLyrics = expanded && [defaults boolForKey:kDefaultsShowLyrics] && self.lyricLines.count > 0;
    self.infoDetails.hidden = !expanded;
    self.lyricsScroll.hidden = !showLyrics;
    self.lyricsTop.active = expanded;
    self.lyricsBottom.active = expanded;
    self.artworkView.hidden = self.artworkView.image == nil;
    self.artworkWidth.constant = self.artworkView.hidden ? 0 : 98;
    self.infoTextLeading.constant = self.artworkView.hidden ? 0 : 14;
    self.infoTextTrailingWithLyrics.active = NO;
    self.infoTextTrailingWithoutLyrics.active = NO;
    if (showLyrics) self.infoTextTrailingWithLyrics.active = YES;
    else self.infoTextTrailingWithoutLyrics.active = YES;
    NSString* action = expanded ? @"Hide file information" : @"Show file information";
    self.infoToggleButton.image = [NSImage imageWithSystemSymbolName:
        expanded ? @"chevron.down" : @"chevron.up" accessibilityDescription:action];
    self.infoToggleButton.toolTip = action;
    [self.infoToggleButton setAccessibilityLabel:action];
    self.showInfoMenuItem.state = expanded ? NSControlStateValueOn : NSControlStateValueOff;
    self.showLyricsMenuItem.state = [defaults boolForKey:kDefaultsShowLyrics]
        ? NSControlStateValueOn : NSControlStateValueOff;
    [self.window.contentView layoutSubtreeIfNeeded];
    [self centerCurrentLyric];
}

- (void)resizeInfoPanel
{
    CGFloat height = NSHeight(self.infoSplitView.bounds);
    if (height <= 104 + self.infoSplitView.dividerThickness) return;
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    CGFloat desired = [defaults boolForKey:kDefaultsInfoExpanded]
        ? std::max(230.0, [defaults doubleForKey:kDefaultsInfoPanelHeight]) : 104;
    CGFloat position = std::max(160.0, height - self.infoSplitView.dividerThickness - desired);
    [self.infoSplitView setPosition:position ofDividerAtIndex:0];
}

- (void)infoSplitViewDidResize:(NSNotification*)notification
{
    (void)notification;
    if (![NSUserDefaults.standardUserDefaults boolForKey:kDefaultsInfoExpanded]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![NSUserDefaults.standardUserDefaults boolForKey:kDefaultsInfoExpanded]) [self resizeInfoPanel];
        });
    }
}

- (CGFloat)splitView:(NSSplitView*)splitView constrainSplitPosition:(CGFloat)position
      ofSubviewAt:(NSInteger)dividerIndex
{
    (void)dividerIndex;
    if (splitView == self.infoSplitView &&
        ![NSUserDefaults.standardUserDefaults boolForKey:kDefaultsInfoExpanded]) {
        return std::max(0.0, NSHeight(splitView.bounds) - splitView.dividerThickness - 104);
    }
    return position;
}

- (void)toggleFileInfo:(id)sender
{
    (void)sender;
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    BOOL expanded = [defaults boolForKey:kDefaultsInfoExpanded];
    if (expanded) {
        [defaults setDouble:NSHeight(self.playbackControls.superview.frame) forKey:kDefaultsInfoPanelHeight];
    }
    [defaults setBool:!expanded forKey:kDefaultsInfoExpanded];
    [self updateInfoVisibility];
    [self resizeInfoPanel];
}

- (void)toggleLyrics:(id)sender
{
    (void)sender;
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:![defaults boolForKey:kDefaultsShowLyrics] forKey:kDefaultsShowLyrics];
    [self updateInfoVisibility];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView
{
    return tableView == self.playlistTable
        ? static_cast<NSInteger>(self.playlists.count)
        : static_cast<NSInteger>(self.selectedPlaylist.tracks.count);
}

- (NSTableRowView*)tableView:(NSTableView*)tableView rowViewForRow:(NSInteger)row
{
    (void)tableView;
    (void)row;
    return [[MPlayerTableRowView alloc] initWithFrame:NSZeroRect];
}

- (NSView*)tableView:(NSTableView*)tableView
   viewForTableColumn:(NSTableColumn*)tableColumn
                  row:(NSInteger)row
{
    if (tableView == self.playlistTable) {
        if (row < 0 || row >= static_cast<NSInteger>(self.playlists.count)) return nil;
        MPlayerPlaylist* playlist = self.playlists[row];
        NSTableCellView* cell = [tableView makeViewWithIdentifier:@"PlaylistCell" owner:self];
        if (cell == nil) {
            cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
            cell.identifier = @"PlaylistCell";
            NSTextField* name = label(@"", 13, NSFontWeightSemibold);
            name.identifier = @"name";
            cell.textField = name;
            NSTextField* summary = label(@"", 11, NSFontWeightRegular);
            summary.identifier = @"summary";
            summary.textColor = NSColor.secondaryLabelColor;
            [cell addSubview:name];
            [cell addSubview:summary];
            [NSLayoutConstraint activateConstraints:@[
                [name.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:8],
                [name.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-6],
                [name.topAnchor constraintEqualToAnchor:cell.topAnchor constant:6],
                [summary.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
                [summary.trailingAnchor constraintEqualToAnchor:name.trailingAnchor],
                [summary.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:3]
            ]];
        }
        NSTextField* name = cell.textField;
        NSTextField* summary = nil;
        for (NSView* subview in cell.subviews) {
            if ([subview.identifier isEqualToString:@"summary"]) {
                summary = (NSTextField*)subview;
                break;
            }
        }
        name.stringValue = playlist.name;
        summary.stringValue = [NSString stringWithFormat:@"%lu file%@",
            playlist.tracks.count, playlist.tracks.count == 1 ? @"" : @"s"];
        return cell;
    }

    if (row < 0 || row >= static_cast<NSInteger>(self.selectedPlaylist.tracks.count)) return nil;
    MPlayerTrack* track = self.selectedPlaylist.tracks[row];
    NSString* identifier = tableColumn.identifier;
    MPlayerTrackCellView* cell = [tableView makeViewWithIdentifier:identifier owner:self];
    if (cell == nil) {
        cell = [[MPlayerTrackCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = identifier;
        NSTextField* text = label(@"", 12, NSFontWeightRegular);
        cell.textField = text;
        [cell addSubview:text];
        [NSLayoutConstraint activateConstraints:@[
            [text.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [text.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [text.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }
    NSString* value = @"";
    if ([identifier isEqual:@"sequence"]) value = [NSString stringWithFormat:@"%ld", row + 1];
    else if ([identifier isEqual:@"file"]) value = track.filePath.lastPathComponent;
    else if ([identifier isEqual:@"title"]) value = track.title;
    else if ([identifier isEqual:@"artist"]) value = track.artist;
    else if ([identifier isEqual:@"duration"]) value = track.duration > 0 ? formatTime(track.duration) : @"--:--";
    else if ([identifier isEqual:@"album"]) value = track.album;
    else if ([identifier isEqual:@"type"]) value = track.filePath.pathExtension.uppercaseString;
    cell.textField.stringValue = value ?: @"";
    cell.textField.font = track == self.playingTrack
        ? [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]
        : [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
    cell.playing = track == self.playingTrack;
    cell.toolTip = track.issue.length > 0 ? track.issue : track.filePath;
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification
{
    if (notification.object == self.playlistTable) {
        [self showSelectedPlaylist];
    }
    else if (notification.object == self.trackTable) {
        NSInteger row = self.trackTable.selectedRow;
        self.selectedTrack = row >= 0 &&
            row < static_cast<NSInteger>(self.selectedPlaylist.tracks.count)
            ? self.selectedPlaylist.tracks[row] : nil;
        if (!self.restoringSelection) [self rememberSelection];
        [self refreshTrackInformation];
    }
}

// Shows the selected playlist row and reselects the file that playlist last had selected.
- (void)showSelectedPlaylist
{
    NSInteger row = self.playlistTable.selectedRow;
    self.selectedPlaylist = row >= 0 && row < static_cast<NSInteger>(self.playlists.count)
        ? self.playlists[row] : nil;
    self.selectedTrack = nil;
    self.playlistHeading.stringValue = self.selectedPlaylist.name ?: @"Select or create a playlist";
    self.playlistSummary.stringValue = self.selectedPlaylist == nil ? @"" :
        [NSString stringWithFormat:@"%lu file%@",
            self.selectedPlaylist.tracks.count,
            self.selectedPlaylist.tracks.count == 1 ? @"" : @"s"];
    self.restoringSelection = YES;
    [self.trackTable reloadData];
    if (self.selectedPlaylist.tracks.count > 0) {
        NSString* trackID = [self rememberedTrackIDFor:self.selectedPlaylist];
        NSUInteger trackRow = [self.selectedPlaylist.tracks indexOfObjectPassingTest:
            ^BOOL(MPlayerTrack* track, NSUInteger index, BOOL* stop) {
                (void)index;
                (void)stop;
                return trackID != nil && [track.identifier isEqualToString:trackID];
            }];
        if (trackRow == NSNotFound) trackRow = 0;
        [self.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:trackRow]
                     byExtendingSelection:NO];
        [self.trackTable scrollRowToVisible:trackRow];
        self.selectedTrack = self.selectedPlaylist.tracks[trackRow];
    }
    self.restoringSelection = NO;
    [self refreshTrackInformation];
    [self saveSettings];
}

- (NSDragOperation)tableView:(NSTableView*)tableView
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)dropOperation
{
    (void)dropOperation;
    if ([info.draggingPasteboard availableTypeFromArray:@[kAudioPasteboardType]] != nil) {
        NSDictionary* payload = [info.draggingPasteboard propertyListForType:kAudioPasteboardType];
        NSString* kind = payload[@"kind"];
        if (tableView == self.playlistTable && [kind isEqualToString:@"playlist"]) {
            [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
            return NSDragOperationMove;
        }
        if (tableView == self.trackTable && [kind isEqualToString:@"track"] &&
            [payload[@"playlist"] isEqualToString:self.selectedPlaylist.identifier]) {
            [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
            return NSDragOperationMove;
        }
        return NSDragOperationNone;
    }
    if (tableView != self.trackTable || self.selectedPlaylist == nil) return NSDragOperationNone;
    return [info.draggingPasteboard canReadObjectForClasses:@[NSURL.class]
                                                    options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]
        ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)tableView:(NSTableView*)tableView
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)dropOperation
{
    (void)dropOperation;
    NSDictionary* payload = [info.draggingPasteboard propertyListForType:kAudioPasteboardType];
    if ([payload isKindOfClass:NSDictionary.class]) {
        NSArray<NSNumber*>* sourceRows = payload[@"rows"];
        if (![sourceRows isKindOfClass:NSArray.class] || sourceRows.count == 0) return NO;
        NSMutableIndexSet* indexes = [NSMutableIndexSet indexSet];
        for (NSNumber* number in sourceRows) [indexes addIndex:number.unsignedIntegerValue];
        if (tableView == self.playlistTable && [payload[@"kind"] isEqualToString:@"playlist"]) {
            NSArray* moving = [self.playlists objectsAtIndexes:indexes];
            NSInteger adjusted = row - static_cast<NSInteger>([indexes countOfIndexesInRange:
                NSMakeRange(0, std::min<NSUInteger>(row, self.playlists.count))]);
            [self.playlists removeObjectsAtIndexes:indexes];
            adjusted = std::clamp<NSInteger>(adjusted, 0, self.playlists.count);
            NSIndexSet* destination = [NSIndexSet indexSetWithIndexesInRange:
                NSMakeRange(adjusted, moving.count)];
            [self.playlists insertObjects:moving atIndexes:destination];
            [self savePlaylistOrder];
            [self.playlistTable reloadData];
            [self.playlistTable selectRowIndexes:destination byExtendingSelection:NO];
            self.statusLabel.stringValue = @"Playlist order saved";
            return YES;
        }
        if (tableView == self.trackTable && [payload[@"kind"] isEqualToString:@"track"] &&
            [payload[@"playlist"] isEqualToString:self.selectedPlaylist.identifier]) {
            NSArray* moving = [self.selectedPlaylist.tracks objectsAtIndexes:indexes];
            NSInteger adjusted = row - static_cast<NSInteger>([indexes countOfIndexesInRange:
                NSMakeRange(0, std::min<NSUInteger>(row, self.selectedPlaylist.tracks.count))]);
            [self.selectedPlaylist.tracks removeObjectsAtIndexes:indexes];
            adjusted = std::clamp<NSInteger>(adjusted, 0, self.selectedPlaylist.tracks.count);
            NSIndexSet* destination = [NSIndexSet indexSetWithIndexesInRange:
                NSMakeRange(adjusted, moving.count)];
            [self.selectedPlaylist.tracks insertObjects:moving atIndexes:destination];
            [self savePlaylist:self.selectedPlaylist];
            [self.trackTable reloadData];
            [self.trackTable selectRowIndexes:destination byExtendingSelection:NO];
            self.statusLabel.stringValue = @"File order saved";
            return YES;
        }
        return NO;
    }
    if (tableView != self.trackTable) return NO;
    NSArray<NSURL*>* urls = [info.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                                                                   options:@{
        NSPasteboardURLReadingFileURLsOnlyKey: @YES
    }];
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSURL* url in urls) if (url.isFileURL) [paths addObject:url.path];
    [self addPaths:paths];
    return paths.count > 0;
}

- (BOOL)tableView:(NSTableView*)tableView
    writeRowsWithIndexes:(NSIndexSet*)rowIndexes
            toPasteboard:(NSPasteboard*)pasteboard
{
    if (rowIndexes.count == 0) return NO;
    NSMutableArray<NSNumber*>* rows = [NSMutableArray array];
    [rowIndexes enumerateIndexesUsingBlock:^(NSUInteger index, BOOL* stop) {
        (void)stop;
        [rows addObject:@(index)];
    }];
    NSDictionary* payload;
    if (tableView == self.playlistTable) {
        payload = @{@"kind": @"playlist", @"rows": rows};
    }
    else if (tableView == self.trackTable && self.selectedPlaylist != nil) {
        payload = @{@"kind": @"track", @"playlist": self.selectedPlaylist.identifier,
                    @"rows": rows};
    }
    else return NO;
    [pasteboard declareTypes:@[kAudioPasteboardType] owner:nil];
    [pasteboard setPropertyList:payload forType:kAudioPasteboardType];
    return YES;
}

- (NSDragOperation)tableView:(NSTableView*)tableView
  draggingSession:(NSDraggingSession*)session
sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    (void)tableView;
    (void)session;
    (void)context;
    return NSDragOperationMove;
}

- (void)restoreSelection
{
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSString* preferred = [defaults stringForKey:kDefaultsLastPlaylist] ?:
                          [defaults stringForKey:kDefaultsSelectedPlaylist];
    NSInteger playlistIndex = 0;
    for (NSUInteger index = 0; index < self.playlists.count; ++index) {
        if ([self.playlists[index].identifier isEqualToString:preferred]) {
            playlistIndex = static_cast<NSInteger>(index);
            break;
        }
    }
    if (self.playlists.count == 0) {
        self.playlistHeading.stringValue = @"Select or create a playlist";
        [self refreshTrackInformation];
        return;
    }
    [self.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:playlistIndex]
                    byExtendingSelection:NO];
    [self.playlistTable scrollRowToVisible:playlistIndex];
    // An unchanged row posts no selection notification, so show it directly.
    if (self.selectedPlaylist != self.playlists[playlistIndex]) [self showSelectedPlaylist];
}

- (void)refreshTrackInformation
{
    MPlayerTrack* track = self.selectedTrack;
    if (track == nil) {
        self.infoTitle.stringValue = @"Select an audio file";
        self.infoArtistAlbum.stringValue = @"Add files to a playlist, then double-click a row to listen.";
        self.infoFormat.stringValue = @"RAW / PCM, WAV, MP3, M4A, AAC, AIFF, CAF, FLAC, WMA, Ogg, Opus and APE";
        self.infoPath.stringValue = @"";
        self.artworkView.image = nil;
        self.lyricLines = @[];
        self.currentLyric = -1;
        self.lyricsView.string = @"";
        [self updateInfoVisibility];
        return;
    }
    if (!track.metadataLoaded) [self readMetadataForTrack:track];
    self.infoTitle.stringValue = track.title.length > 0 ? track.title : track.filePath.lastPathComponent;
    NSMutableArray* artistAlbum = [NSMutableArray array];
    if (track.artist.length > 0) [artistAlbum addObject:track.artist];
    if (track.album.length > 0) [artistAlbum addObject:track.album];
    self.infoArtistAlbum.stringValue = [artistAlbum componentsJoinedByString:@"  /  "];
    NSMutableArray* format = [NSMutableArray arrayWithObject:track.filePath.pathExtension.uppercaseString];
    if (track.sampleRate > 0) [format addObject:[NSString stringWithFormat:@"%ld Hz", track.sampleRate]];
    if (track.channels > 0) [format addObject:track.channels == 2 ? @"Stereo" : @"Mono"];
    if (track.bits > 0) [format addObject:[NSString stringWithFormat:@"%ld-bit", track.bits]];
    if (track.duration > 0) [format addObject:formatTime(track.duration)];
    [format addObject:[NSString stringWithFormat:@"%.2f MB", track.size / 1024.0 / 1024.0]];
    self.infoFormat.stringValue = [format componentsJoinedByString:@"   |   "];
    self.infoPath.stringValue = track.filePath;
    self.artworkView.image = track.artwork;
    [self loadLyricsForTrack:track];
}

- (void)readMetadataForTrack:(MPlayerTrack*)track
{
    track.metadataLoaded = YES;
    NSDictionary* attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:track.filePath error:nil];
    track.size = [attributes fileSize];
    if (isRawPath(track.filePath)) {
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        track.sampleRate = [defaults integerForKey:kDefaultsRawRate];
        track.channels = [defaults integerForKey:kDefaultsRawChannels];
        track.bits = [defaults integerForKey:kDefaultsRawBits];
        NSInteger bytesPerFrame = track.channels * track.bits / 8;
        track.duration = bytesPerFrame > 0
            ? track.size / static_cast<double>(track.sampleRate * bytesPerFrame) : 0;
        return;
    }

    TagLib::FileRef metadata(track.filePath.fileSystemRepresentation, true,
                             TagLib::AudioProperties::Fast);
    if (!metadata.isNull()) {
        if (metadata.tag() != nullptr) {
            track.title = nsString(metadata.tag()->title());
            track.artist = nsString(metadata.tag()->artist());
            track.album = nsString(metadata.tag()->album());
        }
        if (metadata.audioProperties() != nullptr) {
            track.duration = metadata.audioProperties()->lengthInMilliseconds() / 1000.0;
            track.sampleRate = metadata.audioProperties()->sampleRate();
            track.channels = metadata.audioProperties()->channels();
        }
        NSData* artwork = frontArtwork(metadata);
        if (artwork != nil) track.artwork = [[NSImage alloc] initWithData:artwork];
    }

    AVURLAsset* asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:track.filePath] options:nil];
    Float64 duration = CMTimeGetSeconds(asset.duration);
    if (track.duration <= 0 && std::isfinite(duration) && duration > 0) track.duration = duration;
    for (AVMetadataItem* item in asset.commonMetadata) {
        NSString* key = item.commonKey;
        id value = item.value;
        if ([key isEqual:AVMetadataCommonKeyTitle] && [value isKindOfClass:NSString.class]) {
            if (track.title.length == 0) track.title = value;
        }
        else if ([key isEqual:AVMetadataCommonKeyArtist] && [value isKindOfClass:NSString.class]) {
            if (track.artist.length == 0) track.artist = value;
        }
        else if ([key isEqual:AVMetadataCommonKeyAlbumName] && [value isKindOfClass:NSString.class]) {
            if (track.album.length == 0) track.album = value;
        }
        else if ([key isEqual:AVMetadataCommonKeyArtwork] && [value isKindOfClass:NSData.class]) {
            if (track.artwork == nil) track.artwork = [[NSImage alloc] initWithData:value];
        }
    }

    NSError* error = nil;
    AVAudioFile* audio = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:track.filePath]
                                                      error:&error];
    if (audio != nil) {
        AVAudioFormat* format = audio.fileFormat;
        track.sampleRate = static_cast<NSInteger>(format.sampleRate);
        track.channels = format.channelCount;
        AudioStreamBasicDescription description = *format.streamDescription;
        track.bits = description.mBitsPerChannel;
        if (track.duration <= 0 && format.sampleRate > 0) {
            track.duration = audio.length / format.sampleRate;
        }
    }
    else if (NSDictionary<NSString*, id>* probe = [FFPlayer probe:track.filePath]; probe[@"sampleRate"] != nil) {
        track.sampleRate = [probe[@"sampleRate"] integerValue];
        track.channels = [probe[@"channels"] integerValue];
        track.bits = [probe[@"bits"] integerValue];
        if (track.duration <= 0) track.duration = [probe[@"duration"] doubleValue];
    }
    else if (error != nil) {
        track.issue = error.localizedDescription;
    }
}

- (void)loadLyricsForTrack:(MPlayerTrack*)track
{
    NSString* warning = nil;
    self.lyricLines = loadLyricsForPath(track.filePath, &warning);
    self.currentLyric = -1;
    self.lyricsView.string = @"";
    if (warning != nil) self.statusLabel.stringValue = warning;
    [self updateInfoVisibility];
    if (self.lyricLines.count > 0) [self updateLyrics];
}

- (void)updateLyrics
{
    if (self.lyricLines.count == 0) return;
    BOOL timed = self.lyricLines.firstObject[@"time"] != nil;
    NSTimeInterval position = timed && self.player != nil &&
        [self.selectedTrack.identifier isEqualToString:self.playingTrack.identifier]
        ? self.player.currentTime : -1;
    NSInteger current = -1;
    for (NSUInteger index = 0; index < self.lyricLines.count; ++index) {
        if ([self.lyricLines[index][@"time"] doubleValue] <= position) {
            current = static_cast<NSInteger>(index);
        }
        else break;
    }
    if (current == self.currentLyric && self.lyricsView.string.length > 0) return;
    self.currentLyric = current;
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] init];
    for (NSUInteger index = 0; index < self.lyricLines.count; ++index) {
        NSString* line = [self.lyricLines[index][@"text"] stringByAppendingString:@"\n"];
        NSDictionary* attributes = @{
            NSFontAttributeName: [NSFont systemFontOfSize:13
                weight:index == static_cast<NSUInteger>(current)
                    ? NSFontWeightSemibold : NSFontWeightRegular],
            NSForegroundColorAttributeName:
                index == static_cast<NSUInteger>(current)
                    ? accentColor() : NSColor.labelColor
        };
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:line
                                                                     attributes:attributes]];
    }
    self.lyricsView.textStorage.attributedString = text;
    [self centerCurrentLyric];
}

- (void)lyricsViewportDidChange:(NSNotification*)notification
{
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self centerCurrentLyric];
    });
}

- (void)centerCurrentLyric
{
    if (self.lyricsScroll.hiddenOrHasHiddenAncestor) return;
    if (self.currentLyric < 0 || self.currentLyric >= static_cast<NSInteger>(self.lyricLines.count)) return;
    NSClipView* clip = self.lyricsScroll.contentView;
    if (NSHeight(clip.bounds) <= 0) return;
    NSUInteger location = 0;
    for (NSInteger index = 0; index < self.currentLyric; ++index) {
        location += [self.lyricLines[index][@"text"] length] + 1;
    }
    NSRange range = NSMakeRange(location, std::max<NSUInteger>(1,
        [self.lyricLines[self.currentLyric][@"text"] length]));
    if (NSMaxRange(range) > self.lyricsView.string.length) return;
    NSSize size = self.lyricsView.frame.size;
    size.width = NSWidth(clip.bounds);
    [self.lyricsView setFrameSize:size];
    NSLayoutManager* layout = self.lyricsView.layoutManager;
    [layout ensureLayoutForTextContainer:self.lyricsView.textContainer];
    [self.lyricsView sizeToFit];
    NSRange glyphs = [layout glyphRangeForCharacterRange:range actualCharacterRange:nullptr];
    NSRect line = [layout boundingRectForGlyphRange:glyphs inTextContainer:self.lyricsView.textContainer];
    CGFloat target = NSMidY(line) + self.lyricsView.textContainerOrigin.y - NSHeight(clip.bounds) / 2;
    CGFloat maximum = std::max(0.0, NSHeight(self.lyricsView.bounds) - NSHeight(clip.bounds));
    [clip scrollToPoint:NSMakePoint(NSMinX(clip.bounds), std::clamp(target, 0.0, maximum))];
    [self.lyricsScroll reflectScrolledClipView:clip];
}

- (void)newPlaylist:(id)sender
{
    (void)sender;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"New playlist";
    alert.informativeText = @"Enter a name for the listening list.";
    [alert addButtonWithTitle:@"Create Playlist"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
    field.placeholderString = @"Playlist name";
    alert.accessoryView = field;
    [alert.window setInitialFirstResponder:field];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString* name = [field.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (name.length == 0) return;
    [self createPlaylistNamed:name];
}

- (void)createPlaylistNamed:(NSString*)name
{
    MPlayerPlaylist* playlist = [[MPlayerPlaylist alloc] init];
    playlist.name = name;
    [self.playlists addObject:playlist];
    [self savePlaylist:playlist];
    [self.playlistTable reloadData];
    NSInteger row = static_cast<NSInteger>(self.playlists.count - 1);
    [self.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:row]
                    byExtendingSelection:NO];
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Created %@", name];
}

- (void)renamePlaylist:(id)sender
{
    (void)sender;
    if (self.selectedPlaylist == nil) return;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"Rename playlist";
    [alert addButtonWithTitle:@"Rename"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
    field.stringValue = self.selectedPlaylist.name;
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString* name = [field.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (name.length == 0) return;
    self.selectedPlaylist.name = name;
    [self savePlaylist:self.selectedPlaylist];
    [self.playlistTable reloadData];
    self.playlistHeading.stringValue = name;
}

- (void)deletePlaylist:(id)sender
{
    (void)sender;
    MPlayerPlaylist* playlist = self.selectedPlaylist;
    if (playlist == nil) return;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Delete “%@”?", playlist.name];
    alert.informativeText = @"The playlist is removed, but its audio files are kept.";
    alert.alertStyle = NSAlertStyleWarning;
    [alert addButtonWithTitle:@"Delete Playlist"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString* file = [playlist.identifier stringByAppendingString:@".playlist.json"];
    [[NSFileManager defaultManager] removeItemAtPath:
        [libraryDirectory() stringByAppendingPathComponent:file] error:nil];
    if (playlist == self.playingPlaylist) [self stop:nil];
    [self forgetPlaylist:playlist.identifier];
    [self.playlists removeObject:playlist];
    self.selectedPlaylist = nil;
    [self.playlistTable reloadData];
    [self.trackTable reloadData];
    [self restoreSelection];
}

- (void)showPlaylistMenu:(NSButton*)sender
{
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Playlist"];
    [menu addItemWithTitle:@"Rename..." action:@selector(renamePlaylist:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Move Up" action:@selector(movePlaylistUp:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Move Down" action:@selector(movePlaylistDown:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Delete" action:@selector(deletePlaylist:) keyEquivalent:@""].target = self;
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Fetch Confident Matches..." action:@selector(fetchPlaylistProperties:)
             keyEquivalent:@""].target = self;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height)
                           inView:sender];
}

- (void)movePlaylistUp:(id)sender
{
    (void)sender;
    [self moveSelectedPlaylistBy:-1];
}

- (void)movePlaylistDown:(id)sender
{
    (void)sender;
    [self moveSelectedPlaylistBy:1];
}

- (void)moveSelectedPlaylistBy:(NSInteger)offset
{
    NSInteger source = [self.playlists indexOfObject:self.selectedPlaylist];
    NSInteger destination = source + offset;
    if (source == NSNotFound || destination < 0 ||
        destination >= static_cast<NSInteger>(self.playlists.count)) return;
    MPlayerPlaylist* playlist = self.playlists[source];
    [self.playlists removeObjectAtIndex:source];
    [self.playlists insertObject:playlist atIndex:destination];
    [self savePlaylistOrder];
    [self.playlistTable reloadData];
    [self.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:destination]
                    byExtendingSelection:NO];
    [self.playlistTable scrollRowToVisible:destination];
    self.statusLabel.stringValue = @"Playlist order saved";
}

- (void)addFiles:(id)sender
{
    (void)sender;
    if (self.selectedPlaylist == nil) {
        [self newPlaylist:nil];
        if (self.selectedPlaylist == nil) return;
    }
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.title = @"Add files to playlist";
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = NO;
    NSMutableArray<UTType*>* types = [NSMutableArray array];
    for (NSString* extension in gAudioExtensions ?: formatProbeStaticExtensions()) {
        UTType* type = [UTType typeWithFilenameExtension:[extension substringFromIndex:1]];
        if (type != nil) [types addObject:type];
    }
    panel.allowedContentTypes = types;
    if ([panel runModal] != NSModalResponseOK) return;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSURL* url in panel.URLs) [paths addObject:url.path];
    [self addPaths:paths];
}

- (void)addPaths:(NSArray<NSString*>*)paths
{
    if (self.selectedPlaylist == nil) return;
    NSMutableSet<NSString*>* existing = [NSMutableSet set];
    for (MPlayerTrack* track in self.selectedPlaylist.tracks) {
        [existing addObject:track.filePath.stringByStandardizingPath.lowercaseString];
    }
    NSUInteger added = 0;
    NSMutableArray<NSString*>* warnings = [NSMutableArray array];
    for (NSString* input in paths) {
        NSString* path = input.stringByStandardizingPath;
        if (!isSupportedPath(path)) {
            [warnings addObject:[NSString stringWithFormat:@"%@: unsupported file type",
                path.lastPathComponent]];
            continue;
        }
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
            [warnings addObject:[NSString stringWithFormat:@"%@: file not found",
                path.lastPathComponent]];
            continue;
        }
        if ([existing containsObject:path.lowercaseString]) continue;
        MPlayerTrack* track = [[MPlayerTrack alloc] initWithPath:path];
        [self readMetadataForTrack:track];
        [self.selectedPlaylist.tracks addObject:track];
        [existing addObject:path.lowercaseString];
        ++added;
    }
    [self savePlaylist:self.selectedPlaylist];
    [self.trackTable reloadData];
    [self.playlistTable reloadData];
    self.playlistSummary.stringValue = [NSString stringWithFormat:@"%lu file%@",
        self.selectedPlaylist.tracks.count,
        self.selectedPlaylist.tracks.count == 1 ? @"" : @"s"];
    if (self.selectedTrack == nil && self.selectedPlaylist.tracks.count > 0) {
        [self.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                     byExtendingSelection:NO];
    }
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Added %lu file%@",
        added, added == 1 ? @"" : @"s"];
    if (warnings.count > 0) {
        NSAlert* alert = [[NSAlert alloc] init];
        alert.messageText = @"Some files were not added";
        alert.informativeText = [warnings componentsJoinedByString:@"\n"];
        [alert runModal];
    }
}

- (void)removeTrack:(id)sender
{
    (void)sender;
    NSIndexSet* indexes = self.trackTable.selectedRowIndexes;
    if (self.selectedPlaylist == nil || indexes.count == 0) return;
    NSMutableArray<MPlayerTrack*>* removed = [NSMutableArray array];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger index, BOOL* stop) {
        (void)stop;
        if (index < self.selectedPlaylist.tracks.count) {
            [removed addObject:self.selectedPlaylist.tracks[index]];
        }
    }];
    if ([removed containsObject:self.playingTrack]) [self stop:nil];
    [self.selectedPlaylist.tracks removeObjectsAtIndexes:indexes];
    [self savePlaylist:self.selectedPlaylist];
    [self.trackTable reloadData];
    [self.playlistTable reloadData];
    self.selectedTrack = nil;
    [self refreshTrackInformation];
    self.statusLabel.stringValue = [NSString stringWithFormat:
        @"Removed %lu file(s) from playlist; audio files kept", removed.count];
}

- (void)moveTrackUp:(id)sender
{
    (void)sender;
    [self moveSelectedTrackBy:-1];
}

- (void)moveTrackDown:(id)sender
{
    (void)sender;
    [self moveSelectedTrackBy:1];
}

- (void)moveSelectedTrackBy:(NSInteger)offset
{
    if (self.selectedPlaylist == nil || self.trackTable.selectedRowIndexes.count != 1) return;
    NSInteger source = self.trackTable.selectedRow;
    NSInteger destination = source + offset;
    if (source < 0 || destination < 0 ||
        destination >= static_cast<NSInteger>(self.selectedPlaylist.tracks.count)) return;
    MPlayerTrack* track = self.selectedPlaylist.tracks[source];
    [self.selectedPlaylist.tracks removeObjectAtIndex:source];
    [self.selectedPlaylist.tracks insertObject:track atIndex:destination];
    [self savePlaylist:self.selectedPlaylist];
    [self.trackTable reloadData];
    [self.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:destination]
                 byExtendingSelection:NO];
    [self.trackTable scrollRowToVisible:destination];
    self.statusLabel.stringValue = @"File order saved";
}

- (NSArray<MPlayerTrack*>*)selectedTracks
{
    NSMutableArray<MPlayerTrack*>* tracks = [NSMutableArray array];
    [self.trackTable.selectedRowIndexes enumerateIndexesUsingBlock:
        ^(NSUInteger index, BOOL* stop) {
        (void)stop;
        if (index < self.selectedPlaylist.tracks.count) {
            [tracks addObject:self.selectedPlaylist.tracks[index]];
        }
    }];
    return tracks;
}

- (id<MPlayerSongLookup>)songLookup
{
    if (_songLookup == nil) _songLookup = [[MPlayerOnlineSongLookup alloc] init];
    if ([_songLookup isKindOfClass:MPlayerOnlineSongLookup.class]) {
        ((MPlayerOnlineSongLookup*)_songLookup).netEase =
            [NSUserDefaults.standardUserDefaults boolForKey:kDefaultsNetEaseLyrics];
    }
    return _songLookup;
}

- (NSModalResponse)runDialog:(MPlayerDialog*)dialog
{
    self.activeDialog = dialog;
    NSModalResponse response = [dialog runModal];
    self.activeDialog = nil;
    return response;
}

- (void)closePlayback
{
    if ([self.player isKindOfClass:AVAudioPlayer.class]) ((AVAudioPlayer*)self.player).delegate = nil;
    [self.player stop];
    self.player = nil;
    [self.positionTimer invalidate];
    self.positionTimer = nil;
    self.playingTrack = nil;
    self.playingPlaylist = nil;
    [self updatePlaybackUI];
}

- (BOOL)playingTrackAffectedBy:(NSArray<NSString*>*)paths
{
    if (self.playingTrack == nil) return NO;
    for (NSString* path in paths) {
        if ([path.stringByStandardizingPath isEqualToString:self.playingTrack.filePath]) return YES;
    }
    return NO;
}

// Applies an edit transactionally and updates every playlist that references the edited files,
// keeping track identities. A playlist save failure restores the tracks and rolls the files back.
- (BOOL)applyMetadataEdit:(MPlayerMetadataEdit*)edit toPaths:(NSArray<NSString*>*)paths error:(NSError**)error
{
    if (self.editingFiles) {
        if (error != nullptr) *error = mplayerError(@"MPlayerMetadata", 20, @"Another file edit is already in progress.");
        return NO;
    }
    self.editingFiles = YES;
    if ([self playingTrackAffectedBy:paths]) [self closePlayback];
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Saving properties for %lu file(s)...", paths.count];
    NSArray<NSString*>* keys = @[@"filePath", @"title", @"artist", @"album", @"duration", @"sampleRate", @"channels",
                                 @"bits", @"size", @"issue", @"metadataLoaded"];
    BOOL (^saveReferences)(NSArray<MPlayerEditedFile*>*, NSError**) =
        ^BOOL(NSArray<MPlayerEditedFile*>* files, NSError** saveError) {
        NSMutableArray<NSArray*>* snapshots = [NSMutableArray array];
        NSMutableArray<MPlayerPlaylist*>* changed = [NSMutableArray array];
        for (MPlayerEditedFile* file in files) {
            for (MPlayerPlaylist* playlist in self.playlists) {
                for (MPlayerTrack* track in playlist.tracks) {
                    if (![track.filePath isEqualToString:file.originalPath]) continue;
                    NSMutableDictionary* values = [[track dictionaryWithValuesForKeys:keys] mutableCopy];
                    values[@"artwork"] = track.artwork ?: NSNull.null;
                    [snapshots addObject:@[track, values]];
                    track.filePath = file.filePath;
                    track.title = @"";
                    track.artist = @"";
                    track.album = @"";
                    track.artwork = nil;
                    track.issue = @"";
                    [self readMetadataForTrack:track];
                    if (![changed containsObject:playlist]) [changed addObject:playlist];
                }
            }
        }
        for (MPlayerPlaylist* playlist in changed) {
            if ([self writePlaylist:playlist error:saveError]) continue;
            for (NSArray* snapshot in snapshots) {
                MPlayerTrack* track = snapshot[0];
                NSDictionary* values = snapshot[1];
                [track setValuesForKeysWithDictionary:[values dictionaryWithValuesForKeys:keys]];
                track.artwork = values[@"artwork"] == NSNull.null ? nil : values[@"artwork"];
            }
            for (MPlayerPlaylist* restored in changed) [self writePlaylist:restored error:nil];
            return NO;
        }
        return YES;
    };
    NSArray<NSString*>* warnings = nil;
    NSError* failure = nil;
    NSArray<MPlayerEditedFile*>* files = applyFileEdit(paths, edit, saveReferences, &warnings, &failure);
    self.editingFiles = NO;
    [self.playlistTable reloadData];
    [self.trackTable reloadData];
    [self refreshTrackInformation];
    [self updatePlaybackUI];
    if (files == nil) {
        self.statusLabel.stringValue = [@"File editing failed: " stringByAppendingString:
            failure.localizedDescription ?: @"unknown error"];
        if (error != nullptr) *error = failure;
        return NO;
    }
    self.statusLabel.stringValue = warnings.count > 0
        ? [NSString stringWithFormat:@"Updated %lu audio file(s). %@", files.count, warnings.firstObject]
        : [NSString stringWithFormat:@"Updated %lu audio file(s)", files.count];
    return YES;
}

- (void)editTrackProperties:(id)sender
{
    (void)sender;
    NSArray<MPlayerTrack*>* tracks = self.selectedTracks;
    if (tracks.count == 0 && self.selectedTrack != nil) tracks = @[self.selectedTrack];
    if (tracks.count == 0 || self.editingFiles) return;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (MPlayerTrack* track in tracks) {
        if (!track.metadataLoaded) [self readMetadataForTrack:track];
        if (![paths containsObject:track.filePath]) [paths addObject:track.filePath];
    }
    MPlayerFilePropertiesDialog* dialog = [[MPlayerFilePropertiesDialog alloc] initWithTracks:tracks
        playingAffected:[self playingTrackAffectedBy:paths]
        apply:^BOOL(MPlayerMetadataEdit* edit, NSError** error) {
        return [self applyMetadataEdit:edit toPaths:paths error:error];
    }];
    [self runDialog:dialog];
}

- (void)fetchTrackProperties:(id)sender
{
    (void)sender;
    MPlayerTrack* track = self.selectedTrack;
    if (track == nil || self.editingFiles) return;
    if (!track.metadataLoaded) [self readMetadataForTrack:track];
    NSString* path = track.filePath;
    MPlayerFetchPropertiesDialog* dialog = [[MPlayerFetchPropertiesDialog alloc] initWithTrack:track
        lookup:self.songLookup apply:^BOOL(MPlayerMetadataEdit* edit, NSError** error) {
        return [self applyMetadataEdit:edit toPaths:@[path] error:error];
    }];
    [self runDialog:dialog];
}

- (void)fetchPlaylistProperties:(id)sender
{
    (void)sender;
    MPlayerPlaylist* playlist = self.selectedPlaylist;
    if (self.editingFiles) return;
    if (playlist.tracks.count == 0) {
        self.statusLabel.stringValue = @"Add files to the playlist before fetching properties.";
        return;
    }
    NSArray<MPlayerTrack*>* tracks = [playlist.tracks copy];
    for (MPlayerTrack* track in tracks) {
        if (!track.metadataLoaded) [self readMetadataForTrack:track];
    }
    MPlayerPlaylistFetchDialog* dialog = [[MPlayerPlaylistFetchDialog alloc] initWithTracks:tracks
        lookup:self.songLookup apply:^BOOL(NSString* path, MPlayerMetadataEdit* edit, NSError** error) {
        return [self applyMetadataEdit:edit toPaths:@[path] error:error];
    }];
    [self runDialog:dialog];
}

- (void)playSelected:(id)sender
{
    (void)sender;
    if (self.selectedTrack != nil) [self playTrack:self.selectedTrack playlist:self.selectedPlaylist];
}

- (void)showPlayingTrack:(id)sender
{
    (void)sender;
    if (self.playingTrack == nil || self.playingPlaylist == nil) return;
    NSUInteger playlistRow = [self.playlists indexOfObject:self.playingPlaylist];
    NSUInteger trackRow = [self.playingPlaylist.tracks indexOfObject:self.playingTrack];
    if (playlistRow == NSNotFound || trackRow == NSNotFound) return;
    [self.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:playlistRow]
                    byExtendingSelection:NO];
    [self.playlistTable scrollRowToVisible:playlistRow];
    [self.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:trackRow]
                 byExtendingSelection:NO];
    [self.trackTable scrollRowToVisible:trackRow];
    [self refreshTrackInformation];
    [self.window makeFirstResponder:self.trackTable];
}

- (void)playPause:(id)sender
{
    (void)sender;
    if (self.player != nil) {
        if (self.player.isPlaying) {
            [self.player pause];
            [self saveSettings];
        }
        else [self.player play];
        [self updatePlaybackUI];
        return;
    }
    MPlayerTrack* track = self.selectedTrack ?: self.selectedPlaylist.tracks.firstObject;
    if (track != nil) [self playTrack:track playlist:self.selectedPlaylist];
}

- (void)playTrack:(MPlayerTrack*)track playlist:(MPlayerPlaylist*)playlist
{
    [self playTrack:track playlist:playlist resume:YES];
}

// Plays a file; with resume, the playlist's remembered file continues from its saved position.
- (void)playTrack:(MPlayerTrack*)track playlist:(MPlayerPlaylist*)playlist resume:(BOOL)resume
{
    if (track == nil || playlist == nil) return;
    NSError* error = nil;
    id<MPlayerPlayback> player = nil;
    if (isRawPath(track.filePath)) {
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        NSData* wave = waveDataForRaw(track.filePath,
            [defaults integerForKey:kDefaultsRawRate],
            [defaults integerForKey:kDefaultsRawChannels],
            [defaults integerForKey:kDefaultsRawBits], &error);
        if (wave != nil) player = [[AVAudioPlayer alloc] initWithData:wave error:&error];
    }
    else {
        if (!needsFFmpeg(track.filePath)) {
            player = [[AVAudioPlayer alloc] initWithContentsOfURL:
                [NSURL fileURLWithPath:track.filePath] error:&error];
        }
        if (player == nil) {
            NSError* ffmpegError = nil;
            FFPlayer* ffplayer = [[FFPlayer alloc] initWithPath:track.filePath video:NO error:&ffmpegError];
            if (ffplayer != nil) {
                __weak MPlayerAppDelegate* weakSelf = self;
                __weak FFPlayer* weakPlayer = ffplayer;
                ffplayer.onEnd = ^{
                    MPlayerAppDelegate* strongSelf = weakSelf;
                    FFPlayer* finished = weakPlayer;
                    if (strongSelf != nil && finished != nil && strongSelf.player == finished) [strongSelf advanceAfterEnd:YES];
                };
                player = ffplayer;
            }
            else if (error == nil) error = ffmpegError;
        }
    }
    if (player == nil) {
        [self showError:error.localizedDescription ?: @"The file could not be played."];
        return;
    }
    NSDictionary* remembered = [self recallPlaylist:playlist.identifier];
    NSTimeInterval start = 0;
    if (resume && ![self isPlayingTrack:track inPlaylist:playlist] &&
        [remembered[@"Track"] isEqualToString:track.identifier]) {
        start = [remembered[@"Position"] doubleValue];
        if (!std::isfinite(start) || start < 0 || start >= player.duration - 0.5) start = 0;
    }
    [self rememberPlayingPosition];
    [self.player stop];
    self.player = player;
    if ([player isKindOfClass:AVAudioPlayer.class]) ((AVAudioPlayer*)player).delegate = self;
    self.player.volume = self.volumeSlider.floatValue;
    [self.player prepareToPlay];
    if (start > 0) self.player.currentTime = start;
    [self.player play];
    self.playingTrack = track;
    self.playingPlaylist = playlist;
    [self rememberPlaylist:playlist.identifier track:track.identifier position:start];
    [self.playbackHistory removeObject:track.identifier];
    [self.playbackHistory addObject:track.identifier];
    track.duration = self.player.duration;
    self.positionSlider.maxValue = std::max(1.0, self.player.duration);
    self.positionTimer = [NSTimer scheduledTimerWithTimeInterval:0.1
        target:self selector:@selector(positionTick:) userInfo:nil repeats:YES];
    [self updatePlaybackUI];
    [self.trackTable reloadData];
    [self saveSettings];
    self.statusLabel.stringValue = start > 0
        ? [NSString stringWithFormat:@"Resuming %@ at %@", track.filePath.lastPathComponent, formatTime(start)]
        : [NSString stringWithFormat:@"Playing %@", track.filePath.lastPathComponent];
}

- (void)stop:(id)sender
{
    (void)sender;
    // FFPlayer's -stop releases the decoder, so it is paused and rewound instead to stay playable.
    if ([self.player isKindOfClass:FFPlayer.class]) [self.player pause];
    else [self.player stop];
    self.player.currentTime = 0;
    [self.positionTimer invalidate];
    self.positionTimer = nil;
    [self updatePlaybackUI];
    [self saveSettings];
}

- (void)previous:(id)sender
{
    (void)sender;
    if (self.playingPlaylist == nil) self.playingPlaylist = self.selectedPlaylist;
    if (self.playingPlaylist.tracks.count == 0) return;
    NSInteger index = [self.playingPlaylist.tracks indexOfObject:self.playingTrack];
    if (index == NSNotFound) index = 0;
    index = (index - 1 + self.playingPlaylist.tracks.count) % self.playingPlaylist.tracks.count;
    [self selectAndPlayIndex:index];
}

- (void)next:(id)sender
{
    (void)sender;
    [self advanceAfterEnd:NO];
}

- (void)advanceAfterEnd:(BOOL)ended
{
    MPlayerPlaylist* playlist = self.playingPlaylist ?: self.selectedPlaylist;
    if (playlist.tracks.count == 0) return;
    NSInteger mode = self.modePopup.indexOfSelectedItem;
    NSInteger current = [playlist.tracks indexOfObject:self.playingTrack];
    if (current == NSNotFound) current = -1;
    NSInteger next = current + 1;
    if (mode == 0 && ended) {
        [self stop:nil];
        self.statusLabel.stringValue = @"End of file";
        return;
    }
    if (mode == 5 && self.playingTrack != nil) {
        next = current;
    }
    else if (mode == 3 || mode == 4) {
        if (playlist.tracks.count == 1) next = 0;
        else {
            static std::mt19937 generator(std::random_device{}());
            std::uniform_int_distribution<NSInteger> distribution(0, playlist.tracks.count - 1);
            do next = distribution(generator); while (next == current);
        }
    }
    else if (next >= static_cast<NSInteger>(playlist.tracks.count)) {
        if (mode == 1 && ended) {
            [self stop:nil];
            self.statusLabel.stringValue = @"End of playlist";
            return;
        }
        next = 0;
    }
    [self selectAndPlayIndex:next];
}

- (void)selectAndPlayIndex:(NSInteger)index
{
    MPlayerPlaylist* playlist = self.playingPlaylist ?: self.selectedPlaylist;
    if (index < 0 || index >= static_cast<NSInteger>(playlist.tracks.count)) return;
    MPlayerTrack* track = playlist.tracks[index];
    NSInteger playlistRow = [self.playlists indexOfObject:playlist];
    if (playlistRow != NSNotFound) {
        [self.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:playlistRow]
                        byExtendingSelection:NO];
        [self.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:index]
                     byExtendingSelection:NO];
        [self.trackTable scrollRowToVisible:index];
    }
    [self playTrack:track playlist:playlist resume:NO];
}

- (void)backFive:(id)sender
{
    (void)sender;
    self.player.currentTime = std::max(0.0, self.player.currentTime - 5.0);
    [self positionTick:nil];
}

- (void)forwardFive:(id)sender
{
    (void)sender;
    self.player.currentTime = std::min(self.player.duration, self.player.currentTime + 5.0);
    [self positionTick:nil];
}

- (void)positionChanged:(NSSlider*)sender
{
    if (self.player == nil) return;
    self.player.currentTime = sender.doubleValue;
    [self positionTick:nil];
}

- (void)positionTick:(NSTimer*)timer
{
    (void)timer;
    if (!self.draggingPosition) self.positionSlider.doubleValue = self.player.currentTime;
    self.timeLabel.stringValue = [NSString stringWithFormat:@"%@ / %@",
        formatTime(self.player.currentTime), formatTime(self.player.duration)];
    [self rememberPlayingPosition];
    [self updateLyrics];
}

- (void)volumeChanged:(NSSlider*)sender
{
    NSInteger percent = static_cast<NSInteger>(std::lround(std::clamp(sender.doubleValue, 0.0, 1.0) * 100));
    sender.doubleValue = percent / 100.0;
    self.volumeLabel.stringValue = [NSString stringWithFormat:@"%ld%%", percent];
    self.player.volume = sender.floatValue;
    if (sender.floatValue > 0) self.unmutedVolume = sender.floatValue;
    self.muteButton.image = [NSImage imageWithSystemSymbolName:
        sender.floatValue == 0 ? @"speaker.slash.fill" : @"speaker.wave.2.fill"
        accessibilityDescription:@"Mute"];
    [self saveSettings];
}

- (void)toggleMute:(id)sender
{
    (void)sender;
    self.volumeSlider.floatValue = self.volumeSlider.floatValue > 0 ? 0 : self.unmutedVolume;
    [self volumeChanged:self.volumeSlider];
}

- (void)modeChanged:(id)sender
{
    (void)sender;
    [self saveSettings];
}

- (void)updatePlaybackUI
{
    BOOL playing = self.player.isPlaying;
    self.playButton.image = [NSImage imageWithSystemSymbolName:
        playing ? @"pause.fill" : @"play.fill" accessibilityDescription:@"Play / Pause"];
    self.playbackStateLabel.stringValue = playing ? @"Playing" :
        self.player != nil && self.player.currentTime > 0 ? @"Paused" : @"Stopped";
    self.nowPlayingButton.title = self.playingTrack == nil ? @"No track playing" :
        [NSString stringWithFormat:@"%@  /  %@", self.playingPlaylist.name,
            self.playingTrack.filePath.lastPathComponent];
    self.nowPlayingButton.enabled = self.playingTrack != nil && self.playingPlaylist != nil;
    [self positionTick:nil];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer*)player successfully:(BOOL)flag
{
    if (player != self.player) return;
    if (!flag) {
        [self showError:@"Playback ended because the audio decoder failed."];
        return;
    }
    [self advanceAfterEnd:YES];
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer*)player error:(NSError*)error
{
    if (player == self.player) [self showError:error.localizedDescription];
}

- (void)openInMSap:(id)sender
{
    (void)sender;
    if (self.selectedTrack == nil) return;
    NSString* path = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsMSapPath];
    NSMutableArray<NSString*>* candidates = [NSMutableArray array];
    if (path.length > 0) [candidates addObject:path];
    NSString* sibling = [[NSBundle.mainBundle.bundlePath stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"../../msap/build/msap.app"].stringByStandardizingPath;
    [candidates addObject:sibling];
    [candidates addObject:@"/Applications/MSap.app"];
    NSString* found = nil;
    for (NSString* candidate in candidates) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
            found = candidate;
            break;
        }
    }
    if (found == nil) {
        NSOpenPanel* panel = [NSOpenPanel openPanel];
        panel.title = @"Locate MSap";
        panel.allowedContentTypes = @[UTTypeApplicationBundle];
        panel.canChooseDirectories = YES;
        if ([panel runModal] != NSModalResponseOK) return;
        found = panel.URL.path;
        [[NSUserDefaults standardUserDefaults] setObject:found forKey:kDefaultsMSapPath];
    }
    NSWorkspaceOpenConfiguration* configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.arguments = @[self.selectedTrack.filePath];
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:found]
                                         configuration:configuration
                                     completionHandler:^(NSRunningApplication* application,
                                                         NSError* error) {
        (void)application;
        if (error != nil) dispatch_async(dispatch_get_main_queue(), ^{
            [self showError:error.localizedDescription];
        });
    }];
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Sent original file to MSap: %@",
        self.selectedTrack.filePath.lastPathComponent];
}

- (void)revealTrack:(id)sender
{
    (void)sender;
    if (self.selectedTrack != nil) {
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:
            @[[NSURL fileURLWithPath:self.selectedTrack.filePath]]];
    }
}

- (void)openLibrary:(id)sender
{
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:libraryDirectory()]];
}

- (void)showSettings:(id)sender
{
    (void)sender;
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"MPlayer settings";
    alert.informativeText = @"Raw PCM format applies to all .raw and .pcm files.\n\nNetEase lyrics search is off by "
        @"default. Better coverage for Chinese songs. Uses NetEase's unofficial, undocumented web API, which may "
        @"change or stop working at any time. Only song title and artist are sent.";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    NSGridView* grid = [NSGridView gridViewWithNumberOfColumns:2 rows:7];
    grid.frame = NSMakeRect(0, 0, 410, 222);
    NSTextField* rate = [[NSTextField alloc] initWithFrame:NSZeroRect];
    rate.stringValue = [NSString stringWithFormat:@"%ld", [defaults integerForKey:kDefaultsRawRate]];
    NSPopUpButton* channels = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [channels addItemsWithTitles:@[@"Mono (1)", @"Stereo (2)"]];
    [channels selectItemAtIndex:std::clamp<NSInteger>(
        [defaults integerForKey:kDefaultsRawChannels] - 1, 0, 1)];
    NSPopUpButton* bits = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [bits addItemsWithTitles:@[@"8-bit", @"16-bit", @"24-bit", @"32-bit"]];
    NSArray* bitValues = @[@8, @16, @24, @32];
    NSInteger currentBits = [defaults integerForKey:kDefaultsRawBits];
    NSInteger bitIndex = [bitValues indexOfObject:@(currentBits)];
    [bits selectItemAtIndex:bitIndex == NSNotFound ? 1 : bitIndex];
    NSTextField* msap = [[NSTextField alloc] initWithFrame:NSZeroRect];
    msap.stringValue = [defaults stringForKey:kDefaultsMSapPath] ?: @"";
    NSPopUpButton* theme = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [theme addItemsWithTitles:@[@"Follow system", @"Light", @"Dark"]];
    NSUInteger themeIndex = [themeNames() indexOfObject:[defaults stringForKey:kDefaultsTheme]];
    [theme selectItemAtIndex:themeIndex == NSNotFound ? 0 : themeIndex];
    NSPopUpButton* accent = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [accent addItemsWithTitles:accentNames()];
    NSUInteger accentIndex = [accentNames() indexOfObject:[defaults stringForKey:kDefaultsAccent]];
    [accent selectItemAtIndex:accentIndex == NSNotFound ? 0 : accentIndex];
    NSButton* netEase = [NSButton checkboxWithTitle:@"Also search NetEase Cloud Music for lyrics" target:nil action:nil];
    netEase.state = [defaults boolForKey:kDefaultsNetEaseLyrics] ? NSControlStateValueOn : NSControlStateValueOff;
    NSArray* captions = @[@"Sample rate (Hz)", @"Channels", @"Bit depth", @"MSap application",
                           @"Theme", @"Color scheme", @"Online lookup"];
    NSArray* controls = @[rate, channels, bits, msap, theme, accent, netEase];
    for (NSUInteger row = 0; row < controls.count; ++row) {
        NSTextField* caption = [NSTextField labelWithString:captions[row]];
        [grid cellAtColumnIndex:0 rowIndex:row].contentView = caption;
        [grid cellAtColumnIndex:1 rowIndex:row].contentView = controls[row];
    }
    grid.columnSpacing = 10;
    grid.rowSpacing = 8;
    alert.accessoryView = grid;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    if (rate.integerValue < 8000 || rate.integerValue > 384000) {
        [self showError:@"Enter a raw PCM sample rate from 8000 through 384000 Hz."];
        return;
    }
    [defaults setInteger:rate.integerValue forKey:kDefaultsRawRate];
    [defaults setInteger:channels.indexOfSelectedItem + 1 forKey:kDefaultsRawChannels];
    [defaults setInteger:[bitValues[bits.indexOfSelectedItem] integerValue] forKey:kDefaultsRawBits];
    [defaults setObject:msap.stringValue forKey:kDefaultsMSapPath];
    [defaults setObject:themeNames()[theme.indexOfSelectedItem] forKey:kDefaultsTheme];
    [defaults setObject:accentNames()[accent.indexOfSelectedItem] forKey:kDefaultsAccent];
    [defaults setBool:netEase.state == NSControlStateValueOn forKey:kDefaultsNetEaseLyrics];
    [self applyAppearance];
    [self refreshRawStatus];
    for (MPlayerPlaylist* playlist in self.playlists) {
        for (MPlayerTrack* track in playlist.tracks) {
            if (isRawPath(track.filePath)) [self readMetadataForTrack:track];
        }
        [self savePlaylist:playlist];
    }
    [self.trackTable reloadData];
    [self refreshTrackInformation];
    self.statusLabel.stringValue = @"Settings saved";
}

- (void)detectFormats:(id)sender
{
    (void)sender;
    NSArray<NSString*>* ffmpegRouted = nil;
    gAudioExtensions = formatProbeLoad(NSUserDefaults.standardUserDefaults, @MPLAYER_VERSION, YES, &ffmpegRouted);
    gFFmpegExtensions = ffmpegRouted;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"%lu supported file types", gAudioExtensions.count];
    alert.informativeText = [gAudioExtensions componentsJoinedByString:@"  "];
    if (gFFmpegExtensions.count > 0) {
        alert.informativeText = [alert.informativeText stringByAppendingFormat:@"\n\nPlayed through FFmpeg (%lu): %@",
            gFFmpegExtensions.count, [gFFmpegExtensions componentsJoinedByString:@"  "]];
    }
    [alert runModal];
}

// WPlayer's Help Topics: the page follows the chosen appearance, with the
// colour scheme for its headings.
- (void)showHelp:(id)sender
{
    (void)sender;
    wavedsp::HelpTheme theme;
    theme.title = accentColor();
    theme.heading = accentColor();
    wavedsp::ShowHelp(self.window, @"MPlayer Help", helpMarkup(), theme);
}

- (void)showAbout:(id)sender
{
    (void)sender;
    [NSApp orderFrontStandardAboutPanelWithOptions:@{
        NSAboutPanelOptionApplicationName: @"MPlayer",
        NSAboutPanelOptionApplicationVersion: @MPLAYER_VERSION,
        NSAboutPanelOptionVersion: @"Playlist-focused audio listening for macOS",
        NSAboutPanelOptionCredits:
            [[NSAttributedString alloc] initWithString:
                [NSString stringWithFormat:@"Native AppKit port of WPlayer\nLibrary: %@", libraryDirectory()]]
    }];
}

- (BOOL)validateMenuItem:(NSMenuItem*)menuItem
{
    SEL action = menuItem.action;
    if (action == @selector(addFiles:)) return self.selectedPlaylist != nil || self.playlists.count == 0;
    if (action == @selector(openInMSap:) || action == @selector(revealTrack:) ||
        action == @selector(removeTrack:) || action == @selector(editTrackProperties:) ||
        action == @selector(fetchTrackProperties:) || action == @selector(moveTrackUp:) ||
        action == @selector(moveTrackDown:)) return self.selectedTrack != nil;
    if (action == @selector(fetchPlaylistProperties:)) return self.selectedPlaylist.tracks.count > 0;
    if (action == @selector(playPause:)) return self.player != nil || self.selectedTrack != nil;
    return YES;
}

- (void)showError:(NSString*)message
{
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"MPlayer";
    alert.informativeText = message ?: @"An unknown error occurred.";
    alert.alertStyle = NSAlertStyleCritical;
    [alert runModal];
    self.statusLabel.stringValue = message ?: @"Error";
}

@end
