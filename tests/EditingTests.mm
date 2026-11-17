#import "../src/MPlayerApp.mm"

static void check(BOOL condition, NSString* message)
{
    if (!condition) {
        NSLog(@"FAIL: %@", message);
        std::exit(1);
    }
}

static NSString* gFixtures;

@interface FakeSongLookup : NSObject <MPlayerSongLookup>
@property(nonatomic, strong) NSDictionary<NSString*, NSString*>* responses;
@property(nonatomic, strong) NSMutableArray<MPlayerSongQuery*>* queries;
@property(nonatomic, strong) NSMutableArray<MPlayerSongCandidate*>* coverRequests;
@property(nonatomic, strong) NSSet<NSString*>* coverlessAlbums;
@property(nonatomic, strong) NSData* cover;
@end

@implementation FakeSongLookup

- (instancetype)init
{
    self = [super init];
    if (self) {
        _queries = [NSMutableArray array];
        _coverRequests = [NSMutableArray array];
        _coverlessAlbums = [NSSet set];
    }
    return self;
}

- (NSArray<MPlayerSongMatch*>*)searchSongs:(MPlayerSongQuery*)query
                              cancellation:(MPlayerCancellation*)cancellation
                                     error:(NSError**)error
{
    (void)cancellation;
    @synchronized (self) {
        [self.queries addObject:query];
    }
    NSString* json = self.responses[normalizeSongText(query.title)] ?: @"[]";
    if ([json isEqualToString:@"FAIL"]) {
        if (error != nullptr) *error = mplayerError(@"Fake", 1, @"Service unavailable.");
        return nil;
    }
    NSArray<MPlayerSongCandidate*>* songs = parseLrclib([json dataUsingEncoding:NSUTF8StringEncoding], error);
    return songs == nil ? nil : rankSongs(query, songs);
}

- (NSData*)coverForSong:(MPlayerSongCandidate*)song
           cancellation:(MPlayerCancellation*)cancellation
                  error:(NSError**)error
{
    (void)cancellation;
    if (error != nullptr) *error = nil;
    @synchronized (self) {
        [self.coverRequests addObject:song];
    }
    return [self.coverlessAlbums containsObject:song.album] ? nil : self.cover;
}

@end

static NSData* pngData(NSColor* color)
{
    NSImage* image = [NSImage imageWithSize:NSMakeSize(32, 32) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [color setFill];
        NSRectFill(rect);
        return YES;
    }];
    return [[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation]
        representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

static NSString* fixtureFolder(NSString* name)
{
    NSString* path = [gFixtures stringByAppendingPathComponent:name];
    check([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES
                                                   attributes:nil error:nil], @"Create fixture folder");
    return path;
}

static NSString* makeRaw(NSString* folder, NSString* name, NSUInteger seconds = 1)
{
    NSString* path = [folder stringByAppendingPathComponent:name];
    check([[NSMutableData dataWithLength:32000 * seconds] writeToFile:path atomically:YES], @"Create RAW fixture");
    return path;
}

static NSString* makeWave(NSString* folder, NSString* name, NSString* title = nil, NSString* artist = nil,
                          NSString* album = nil)
{
    NSString* raw = makeRaw(folder, [name stringByAppendingString:@".source.raw"]);
    NSError* error = nil;
    NSData* wave = waveDataForRaw(raw, 16000, 1, 16, &error);
    [NSFileManager.defaultManager removeItemAtPath:raw error:nil];
    NSString* path = [folder stringByAppendingPathComponent:name];
    check([wave writeToFile:path atomically:YES], @"Create WAV fixture");
    if (title != nil || artist != nil || album != nil) {
        check(writeTags(path, title, artist, album, nil, &error), @"Tag WAV fixture");
    }
    return path;
}

static NSString* makeMp3(NSString* folder, NSString* name)
{
    NSMutableData* data = [NSMutableData data];
    for (int frame = 0; frame < 40; ++frame) {
        const uint8_t header[] = {0xff, 0xfb, 0x90, 0x64};
        [data appendBytes:header length:sizeof(header)];
        [data increaseLengthBy:413];
    }
    NSString* path = [folder stringByAppendingPathComponent:name];
    check([data writeToFile:path atomically:YES], @"Create MP3 fixture");
    return path;
}

static NSDictionary<NSString*, NSString*>* tagsAt(NSString* path)
{
    TagLib::FileRef file(path.fileSystemRepresentation, false);
    if (file.isNull() || file.tag() == nullptr) return @{};
    return @{@"title": nsString(file.tag()->title()), @"artist": nsString(file.tag()->artist()),
             @"album": nsString(file.tag()->album())};
}

static NSString* textAt(NSString* path)
{
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

static BOOL exists(NSString* path)
{
    return [NSFileManager.defaultManager fileExistsAtPath:path];
}

static NSArray<NSString*>* hiddenLeftovers(NSString* folder)
{
    NSMutableArray<NSString*>* leftovers = [NSMutableArray array];
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        if ([name containsString:@".mplayer-"]) [leftovers addObject:name];
    }
    return leftovers;
}

static MPlayerSongCandidate* song(NSString* title, NSString* artist, NSString* album, double duration,
                                  NSString* synced = @"", long long identifier = 0)
{
    static long long next = 1000;
    MPlayerSongCandidate* candidate = [[MPlayerSongCandidate alloc] init];
    candidate.identifier = identifier > 0 ? identifier : ++next;
    candidate.title = title;
    candidate.artist = artist;
    candidate.album = album;
    candidate.duration = duration;
    candidate.syncedLyrics = synced;
    return candidate;
}

static NSArray<MPlayerSongMatch*>* matchesFor(MPlayerSongQuery* query, NSArray<MPlayerSongCandidate*>* songs)
{
    return rankSongs(query, songs);
}

static void checkMatching()
{
    check([normalizeSongText(@"Ｈｅｌｌｏ, World! ２") isEqualToString:@"helloworld2"],
          @"Normalization folds width/case and drops punctuation");
    check([normalizeSongText(@"Cafe\u0301 (Live)") isEqualToString:@"caf\u00e9live"],
          @"Normalization composes accents and keeps letters");
    check([normalizeSongText(@"周杰伦 - 晴天") isEqualToString:@"周杰伦晴天"], @"Normalization keeps CJK letters");
    check([normalizedArtists(@"Beta & alpha") isEqualToString:@"alpha|beta"] &&
          [normalizedArtists(@"ALPHA / Beta") isEqualToString:normalizedArtists(@"beta;alpha")],
          @"Artist lists are order-insensitive");
    check(songSimilarity(@"Hello", @"hello!") == 1 && songSimilarity(@"abcd", @"abce") == 0.75,
          @"Similarity is normalized Levenshtein");

    MPlayerSongQuery* query = songQueryFor(@"/music/03 - Some Artist - Song Title.mp3", @"", @"", @"", 200);
    check([query.title isEqualToString:@"Song Title"] && [query.artist isEqualToString:@"Some Artist"],
          @"Filename hint splits Artist - Title after a track number");
    query = songQueryFor(@"/music/07. Night Drive.wav", @"  ", @"", @"", 0);
    check([query.title isEqualToString:@"Night Drive"] && query.artist.length == 0, @"Track-number prefix stripped");
    query = songQueryFor(@"/music/012 Morning.wav", @"", @"", @"", 0);
    check([query.title isEqualToString:@"Morning"], @"Zero-padded track number stripped");
    query = songQueryFor(@"/music/Someone - Tune.wav", @"", @"Known", @"", 0);
    check([query.title isEqualToString:@"Someone - Tune"] && [query.artist isEqualToString:@"Known"],
          @"Filename is not split when the artist is known");
    query = songQueryFor(@"/music/01 - Ignored.wav", @" Real Title ", @" Real Artist ", @" Album ", 10);
    check([query.title isEqualToString:@"Real Title"] && [query.artist isEqualToString:@"Real Artist"] &&
          [query.album isEqualToString:@"Album"], @"Tags win over filename hints and are trimmed");

    query = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"Adele" album:@"" duration:295];
    NSArray<MPlayerSongMatch*>* ranked = matchesFor(query, @[
        song(@"Hello (Live)", @"Adele", @"Live", 310),
        song(@"Hello", @"Lionel Richie", @"Can't Slow Down", 245),
        song(@"Hello", @"Adele", @"25", 300),
        song(@"Hello", @"Adele", @"25", 295, @"[00:01.00]Hello")
    ]);
    check([ranked[0].song.syncedLyrics isEqualToString:@"[00:01.00]Hello"] && ranked[0].score == 1 &&
          ranked[1].song.duration == 300 && [ranked[2].song.artist isEqualToString:@"Lionel Richie"],
          @"Ranking weighs title, artist and duration");
    ranked = matchesFor(query, @[song(@"Hello", @"Adele", @"25", 295), song(@"Hello", @"Adele", @"25", 295, @"[00:01]x")]);
    check(ranked[0].song.syncedLyrics.length > 0, @"Timed lyrics win score ties");

    MPlayerSongCandidate* exact = song(@"Hello", @"Adele", @"25", 296, @"[00:01]x");
    check(automaticMatch(query, matchesFor(query, @[exact, song(@"Hello", @"Adele", @"25", 299.5)])) == exact,
          @"Confident match picks the closest duration in one album group");
    check(automaticMatch(query, matchesFor(query, @[song(@"Hello", @"Adele", @"25", 298.5)])) == nil,
          @"Duration must be within 3 seconds");
    check(automaticMatch(query, matchesFor(query, @[exact, song(@"Hello", @"Adele", @"Live at Home", 295)])) == nil,
          @"Conflicting albums are ambiguous");
    MPlayerSongQuery* withAlbum = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"Adele" album:@"25" duration:295];
    check(automaticMatch(withAlbum, matchesFor(withAlbum, @[exact, song(@"Hello", @"Adele", @"Live at Home", 295)])) == exact,
          @"A known album disambiguates candidates");
    MPlayerSongQuery* otherAlbum = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"Adele" album:@"21" duration:295];
    check(automaticMatch(otherAlbum, matchesFor(otherAlbum, @[exact])) == nil, @"A known album must match exactly");
    MPlayerSongQuery* noArtist = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"" album:@"" duration:295];
    check(automaticMatch(noArtist, matchesFor(noArtist, @[exact])) == nil, @"Unknown artists need review");
    MPlayerSongQuery* noDuration = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"Adele" album:@"" duration:0];
    check(automaticMatch(noDuration, matchesFor(noDuration, @[exact])) == nil, @"Unknown duration needs review");
    check(automaticMatch(query, matchesFor(query, @[song(@"Hello!", @"Adele", @"25", 0)])) == nil,
          @"Candidates without duration are not confident");
    check(automaticMatch(query, matchesFor(query, @[song(@"Hello Again", @"Adele", @"25", 295)])) == nil,
          @"Titles must match exactly after normalization");
    MPlayerSongQuery* duet = [MPlayerSongQuery queryWithTitle:@"Duet" artist:@"B & A" album:@"" duration:100];
    MPlayerSongCandidate* duetSong = song(@"DUET", @"a, b", @"X", 101);
    check(automaticMatch(duet, matchesFor(duet, @[duetSong])) == duetSong, @"Artist order and separators are ignored");
    MPlayerSongQuery* shortTitle = [MPlayerSongQuery queryWithTitle:@"A" artist:@"B" album:@"" duration:100];
    check(automaticMatch(shortTitle, matchesFor(shortTitle, @[song(@"A", @"B", @"", 100)])) == nil,
          @"One-character titles are too ambiguous");

    NSString* json = @"[{\"id\":1,\"trackName\":\"Hello\",\"artistName\":\"Adele\",\"albumName\":\"25\","
        @"\"duration\":295.0,\"instrumental\":false,\"plainLyrics\":\"Hello\",\"syncedLyrics\":\"[00:01.00]Hello\"},"
        @"{\"id\":1,\"trackName\":\"Duplicate\"},{\"id\":true,\"trackName\":\"Bool id\"},"
        @"{\"id\":2.5,\"trackName\":\"Float id\"},{\"id\":3,\"trackName\":\"\"},"
        @"{\"id\":4,\"trackName\":\"No lyrics\",\"artistName\":null,\"duration\":\"x\",\"instrumental\":true}]";
    NSError* error = nil;
    NSArray<MPlayerSongCandidate*>* parsed = parseLrclib([json dataUsingEncoding:NSUTF8StringEncoding], &error);
    check(parsed.count == 2 && parsed[0].identifier == 1 && parsed[0].duration == 295 &&
          [parsed[0].lyricsText isEqualToString:@"[00:01.00]Hello"] && parsed[1].identifier == 4 &&
          parsed[1].artist.length == 0 && parsed[1].duration == 0 && parsed[1].instrumental,
          @"LRCLIB parsing validates and deduplicates candidates");
    check(parseLrclib([@"{\"error\":1}" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil &&
          [error.localizedDescription containsString:@"invalid"], @"Non-array LRCLIB response is an error");
    check(parseLrclib([@"[{\"id\":0,\"trackName\":\"x\"}]" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil &&
          [error.localizedDescription containsString:@"no valid candidates"],
          @"Service errors are not treated as no matches");
    check(parseLrclib([@"[]" dataUsingEncoding:NSUTF8StringEncoding], &error).count == 0, @"Empty result is valid");

    NSString* releases = @"{\"releases\":[{\"id\":\"not-a-guid\",\"title\":\"25\",\"artist-credit\":[{\"name\":\"Adele\"}]},"
        @"{\"id\":\"11111111-2222-3333-4444-555555555555\",\"title\":\"21\",\"artist-credit\":[{\"name\":\"Adele\"}]},"
        @"{\"id\":\"AAAAAAAA-2222-3333-4444-555555555555\",\"title\":\"25!\",\"artist-credit\":[{\"name\":\"Adele\"}]},"
        @"{\"id\":\"bbbbbbbb-2222-3333-4444-555555555555\",\"title\":\"25\",\"artist-credit\":[{\"name\":\"Other\"}]}]}";
    NSArray<NSString*>* ids = parseMusicBrainzReleases([releases dataUsingEncoding:NSUTF8StringEncoding],
                                                       @"25", @"Adele", &error);
    check(ids.count == 1 && [ids[0] isEqualToString:@"aaaaaaaa-2222-3333-4444-555555555555"],
          @"MusicBrainz releases need exact album/artist and a GUID");
    check(parseMusicBrainzReleases([@"[]" dataUsingEncoding:NSUTF8StringEncoding], @"a", @"b", &error) == nil,
          @"Invalid MusicBrainz response is an error");
    check(validateArtwork(pngData(NSColor.redColor), &error), @"PNG artwork accepted");
    check(!validateArtwork([@"GIF89a......" dataUsingEncoding:NSUTF8StringEncoding], &error),
          @"Non JPEG/PNG artwork rejected");
    check(allowedOnlineURL([NSURL URLWithString:@"https://lrclib.net/api/search"], NO) &&
          !allowedOnlineURL([NSURL URLWithString:@"http://lrclib.net/api/search"], NO) &&
          !allowedOnlineURL([NSURL URLWithString:@"https://lrclib.net:8443/api"], NO) &&
          !allowedOnlineURL([NSURL URLWithString:@"https://ia800.archive.org/x.jpg"], NO) &&
          allowedOnlineURL([NSURL URLWithString:@"https://ia800.archive.org/x.jpg"], YES) &&
          !allowedOnlineURL([NSURL URLWithString:@"https://example.com/"], YES), @"Online requests are HTTPS-allowlisted");
    check(allowedOnlineURL([NSURL URLWithString:@"https://music.163.com/api/song/lyric?id=1"], NO) &&
          !allowedOnlineURL([NSURL URLWithString:@"https://music.163.com/x.jpg"], YES), @"NetEase is a lyrics-only host");
    MPlayerSongQuery* neteaseQuery = [MPlayerSongQuery queryWithTitle:@" Song Name " artist:@" A & B " album:@"Secret"
                                                             duration:200];
    check([netEaseSearchAddress(neteaseQuery) isEqualToString:
              @"https://music.163.com/api/cloudsearch/pc?type=1&offset=0&limit=20&s=Song%20Name%20A%20%26%20B"] &&
          [netEaseLyricAddress(42) isEqualToString:@"https://music.163.com/api/song/lyric?id=42&lv=1"],
          @"NetEase URLs send only title and artist");
    NSString* neteaseJSON = @"{\"code\":200,\"result\":{\"songs\":["
        @"{\"id\":11,\"name\":\"Song Name\",\"ar\":[{\"name\":\"Some Artist\"},{\"name\":\"Guest\"}],"
        @"\"al\":{\"name\":\"Hits\"},\"dt\":201000},"
        @"{\"id\":11,\"name\":\"Duplicate\"},{\"id\":0,\"name\":\"Zero\"},{\"id\":12.5,\"name\":\"Fractional\"},"
        @"{\"id\":true,\"name\":\"Bool id\"},{\"id\":13,\"name\":\"\"},\"bad\",{\"id\":14,\"name\":\"Other\",\"dt\":0}]}}";
    NSArray<MPlayerSongCandidate*>* netEase = parseNetEaseSearch([neteaseJSON dataUsingEncoding:NSUTF8StringEncoding], &error);
    check(netEase.count == 2 && netEase[0].identifier == 11 && [netEase[0].artist isEqualToString:@"Some Artist / Guest"] &&
          [netEase[0].album isEqualToString:@"Hits"] && netEase[0].duration == 201 && netEase[0].netEase &&
          netEase[1].duration == 0, @"NetEase search parsing");
    check(parseNetEaseSearch([@"{\"code\":200,\"result\":{}}" dataUsingEncoding:NSUTF8StringEncoding], &error).count == 0,
          @"Empty NetEase result");
    check(parseNetEaseSearch([@"{\"code\":400}" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil &&
          parseNetEaseSearch([@"[]" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil, @"Invalid NetEase response");
    MPlayerSongCandidate* lyric = [[MPlayerSongCandidate alloc] init];
    check(parseNetEaseLyric([@"{\"code\":200,\"lrc\":{\"lyric\":\"{\\\"t\\\":0,\\\"c\\\":[]}\\r\\n[00:01.00]a\\r\\n[00:02.50]b\\n\"}}"
                                dataUsingEncoding:NSUTF8StringEncoding], lyric, &error) &&
          [lyric.syncedLyrics isEqualToString:@"[00:01.00]a\n[00:02.50]b"] && lyric.plainLyrics.length == 0,
          @"NetEase timed lyric, credits dropped");
    MPlayerSongCandidate* plain = [[MPlayerSongCandidate alloc] init];
    check(parseNetEaseLyric([@"{\"code\":200,\"lrc\":{\"lyric\":\"line one\\nline two\"}}"
                                dataUsingEncoding:NSUTF8StringEncoding], plain, &error) &&
          [plain.plainLyrics isEqualToString:@"line one\nline two"] && plain.syncedLyrics.length == 0, @"NetEase plain lyric");
    MPlayerSongCandidate* none = [[MPlayerSongCandidate alloc] init];
    check(parseNetEaseLyric([@"{\"code\":200,\"nolyric\":true}" dataUsingEncoding:NSUTF8StringEncoding], none, &error) &&
          none.instrumental && none.lyricsText.length == 0, @"NetEase instrumental");
    check(!parseNetEaseLyric([@"{\"code\":404}" dataUsingEncoding:NSUTF8StringEncoding], none, &error),
          @"NetEase lyric error");
    MPlayerOnlineSongLookup* online = [[MPlayerOnlineSongLookup alloc] init];
    check([lookupProviders(online) isEqualToString:@"LRCLIB"] && [lookupSentTo(online) isEqualToString:@"LRCLIB"],
          @"LRCLIB only by default");
    online.netEase = YES;
    check([lookupProviders(online) isEqualToString:@"LRCLIB and NetEase Cloud Music"] &&
          [lookupSentTo(online) isEqualToString:@"LRCLIB (title and artist also to NetEase Cloud Music)"],
          @"NetEase named in the privacy notes");

    // LRCLIB decides; NetEase is used only when LRCLIB has no exact match, and lends lyrics.
    MPlayerSongQuery* mixedQuery = [MPlayerSongQuery queryWithTitle:@"Song Name" artist:@"Some Artist" album:@""
                                                           duration:200];
    MPlayerSongCandidate* lrclibSong = song(@"Song Name", @"Some Artist", @"First", 199);
    MPlayerSongCandidate* neteaseSong = song(@"Song Name", @"Some Artist", @"Compilation", 200, @"[00:01.00]n");
    neteaseSong.netEase = YES;
    MPlayerSongCandidate* chosen = automaticMatch(mixedQuery, matchesFor(mixedQuery, @[lrclibSong, neteaseSong]));
    check(chosen.identifier == lrclibSong.identifier && !chosen.netEase &&
          [chosen.syncedLyrics isEqualToString:@"[00:01.00]n"] && lrclibSong.syncedLyrics.length == 0,
          @"LRCLIB match borrows NetEase lyrics despite another album");
    check(automaticMatch(mixedQuery, matchesFor(mixedQuery, @[neteaseSong])) == neteaseSong,
          @"NetEase match used when LRCLIB has none");
    MPlayerSongCandidate* liveAlbum = song(@"Song Name", @"Some Artist", @"Live", 200);
    liveAlbum.netEase = YES;
    check(automaticMatch(mixedQuery, matchesFor(mixedQuery, @[neteaseSong, liveAlbum])) == nil,
          @"Different NetEase albums are ambiguous");
    MPlayerSongCandidate* lrclibLyrics = song(@"Song Name", @"Some Artist", @"First", 202, @"[00:01.00]x");
    check(automaticMatch(mixedQuery, matchesFor(mixedQuery, @[lrclibSong, lrclibLyrics])) == lrclibSong,
          @"LRCLIB songs never lend lyrics");    check([escapeQueryValue(@"a b&c=d/é") isEqualToString:@"a%20b%26c%3Dd%2F%C3%A9"], @"Query values are escaped");
}

static void checkLyricsParsing()
{
    NSError* error = nil;
    NSArray<NSDictionary*>* lines = parseLyricsText(
        @"[ti:Song]\n[offset:+500]\n[00:02.00][00:01.50]Twice <00:01.60>word\n[00:00.20]First\n", &error);
    check(lines.count == 3 && [lines[0][@"time"] doubleValue] == 0 && [lines[0][@"text"] isEqualToString:@"First"] &&
          std::abs([lines[1][@"time"] doubleValue] - 1.0) < 0.0001 &&
          [lines[1][@"text"] isEqualToString:@"Twice word"], @"LRC offset, repeated tags and word tags");
    lines = parseLyricsText(@"Plain line\n\nSecond line", &error);
    check(lines.count == 2 && lines[0][@"time"] == nil, @"Plain lyrics have no timing");
    check(parseLyricsText(@"[0x:00]broken", &error) == nil, @"Malformed timestamps are reported");
    check(parseLyricsText(@"[offset:abc]\n[00:01]x", &error) == nil, @"Malformed offset is reported");

    const uint8_t le[] = {0xff, 0xfe, '[', 0, '0', 0, '0', 0, ':', 0, '0', 0, '1', 0, ']', 0, 'A', 0};
    check([decodeLyricsData([NSData dataWithBytes:le length:sizeof(le)], &error) isEqualToString:@"[00:01]A"],
          @"UTF-16LE BOM decoded");
    const uint8_t be[] = {0xfe, 0xff, 0, 'B'};
    check([decodeLyricsData([NSData dataWithBytes:be length:sizeof(be)], &error) isEqualToString:@"B"],
          @"UTF-16BE BOM decoded");
    const uint8_t utf8[] = {0xef, 0xbb, 0xbf, 'C'};
    check([decodeLyricsData([NSData dataWithBytes:utf8 length:sizeof(utf8)], &error) isEqualToString:@"C"],
          @"UTF-8 BOM decoded");
    const uint8_t invalid[] = {'a', 0xff, 0xfe, 0xfd};
    check(decodeLyricsData([NSData dataWithBytes:invalid length:sizeof(invalid)], &error) == nil,
          @"Invalid UTF-8 rejected");
    const uint8_t odd[] = {0xff, 0xfe, 'a'};
    check(decodeLyricsData([NSData dataWithBytes:odd length:sizeof(odd)], &error) == nil, @"Truncated UTF-16 rejected");
}

static MPlayerPlaylist* showPlaylist(MPlayerAppDelegate* delegate, NSString* name, NSArray<NSString*>* paths)
{
    MPlayerPlaylist* playlist = [[MPlayerPlaylist alloc] init];
    playlist.name = name;
    for (NSString* path in paths) [playlist.tracks addObject:[[MPlayerTrack alloc] initWithPath:path]];
    [delegate.playlists addObject:playlist];
    delegate.selectedPlaylist = playlist;
    [delegate.trackTable reloadData];
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    for (MPlayerTrack* track in playlist.tracks) {
        if (!track.metadataLoaded) [delegate readMetadataForTrack:track];
    }
    return playlist;
}

static void selectRows(MPlayerAppDelegate* delegate, NSIndexSet* rows)
{
    [delegate.trackTable deselectAll:nil];
    [delegate.trackTable selectRowIndexes:rows byExtendingSelection:NO];
}

static void checkLyricsLoading(MPlayerAppDelegate* delegate)
{
    NSString* folder = fixtureFolder(@"lyrics");
    NSString* little = makeWave(folder, @"little.wav");
    NSString* big = makeWave(folder, @"big.wav");
    NSString* embedded = makeMp3(folder, @"embedded.mp3");
    NSString* broken = makeWave(folder, @"broken.wav");
    NSString* plain = makeWave(folder, @"plain.wav");
    NSMutableData* data = [NSMutableData dataWithBytes:"\xff\xfe" length:2];
    [data appendData:[@"[00:00.00]Little one\n[00:00.50]Little two" dataUsingEncoding:NSUTF16LittleEndianStringEncoding]];
    check([data writeToFile:lyricsSidecarPath(little) atomically:YES], @"Write UTF-16LE sidecar");
    data = [NSMutableData dataWithBytes:"\xfe\xff" length:2];
    [data appendData:[@"[00:00.00]Big \u266b one" dataUsingEncoding:NSUTF16BigEndianStringEncoding]];
    check([data writeToFile:lyricsSidecarPath(big) atomically:YES], @"Write UTF-16BE sidecar");
    check([@"[00:xx.00] bad" writeToFile:lyricsSidecarPath(broken) atomically:YES encoding:NSUTF8StringEncoding
                                    error:nil], @"Write malformed sidecar");
    check([@"First plain\nSecond plain" writeToFile:lyricsSidecarPath(plain) atomically:YES
                                           encoding:NSUTF8StringEncoding error:nil], @"Write plain sidecar");
    {
        TagLib::FileRef file(embedded.fileSystemRepresentation, false);
        check(!file.isNull(), @"TagLib opens MP3 fixture");
        TagLib::PropertyMap properties = file.properties();
        properties.replace("LYRICS", TagLib::StringList(tagString(@"[00:00.00]Embedded line\n[00:00.40]Next")));
        file.setProperties(properties);
        check(file.save(), @"Save embedded lyrics");
    }
    NSData* bytes = [NSData dataWithContentsOfFile:embedded];
    check([bytes rangeOfData:[@"USLT" dataUsingEncoding:NSASCIIStringEncoding] options:0
                       range:NSMakeRange(0, bytes.length)].location != NSNotFound, @"Lyrics stored as ID3v2 USLT");

    showPlaylist(delegate, @"Lyrics", @[little, big, embedded, broken, plain]);
    selectRows(delegate, [NSIndexSet indexSetWithIndex:0]);
    check(delegate.lyricLines.count == 2 && [delegate.lyricLines[1][@"text"] isEqualToString:@"Little two"] &&
          [delegate.lyricsView.string containsString:@"Little one"], @"UTF-16LE sidecar lyrics load");
    selectRows(delegate, [NSIndexSet indexSetWithIndex:1]);
    check(delegate.lyricLines.count == 1 && [delegate.lyricLines[0][@"text"] isEqualToString:@"Big \u266b one"],
          @"UTF-16BE sidecar lyrics load");
    selectRows(delegate, [NSIndexSet indexSetWithIndex:2]);
    check(delegate.lyricLines.count == 2 && [delegate.lyricLines[0][@"text"] isEqualToString:@"Embedded line"],
          @"Embedded USLT lyrics load when there is no sidecar");
    delegate.statusLabel.stringValue = @"";
    selectRows(delegate, [NSIndexSet indexSetWithIndex:3]);
    check(delegate.lyricLines.count == 0 &&
          [delegate.statusLabel.stringValue hasPrefix:@"Lyrics could not be loaded:"], @"Malformed lyrics reported");
    selectRows(delegate, [NSIndexSet indexSetWithIndex:4]);
    check(delegate.lyricLines.count == 2 && delegate.currentLyric == -1 &&
          [delegate.lyricsView.string containsString:@"Second plain"], @"Plain lyrics display without highlighting");
    [delegate.playlists removeAllObjects];
}

static void checkFileEditor()
{
    NSString* folder = fixtureFolder(@"editor");
    NSString* original = makeWave(folder, @"a.wav", @"Old", @"Artist", @"Album");
    check([@"[00:01]Lyrics A" writeToFile:lyricsSidecarPath(original) atomically:YES encoding:NSUTF8StringEncoding
                                    error:nil], @"Write source lyrics");
    MPlayerMetadataEdit* edit = [[MPlayerMetadataEdit alloc] init];
    edit.fileName = @"b";
    edit.title = @"New";
    NSError* error = nil;
    NSArray<NSString*>* warnings = nil;
    NSArray<MPlayerEditedFile*>* files = applyFileEdit(@[original], edit, nil, &warnings, &error);
    NSString* renamed = [folder stringByAppendingPathComponent:@"b.wav"];
    check(files.count == 1 && [files[0].filePath isEqualToString:renamed.stringByStandardizingPath] &&
          exists(renamed) && !exists(original), error.localizedDescription ?: @"Rename edit");
    check([textAt(lyricsSidecarPath(renamed)) isEqualToString:@"[00:01]Lyrics A"] &&
          exists(lyricsSidecarPath(original)), @"Rename copies the matching .lrc and keeps the original");
    check([tagsAt(renamed)[@"title"] isEqualToString:@"New"] && [tagsAt(renamed)[@"artist"] isEqualToString:@"Artist"],
          @"Only checked tags change");
    check(hiddenLeftovers(folder).count == 0, @"No staging files remain");

    NSString* blocked = makeWave(folder, @"c.wav");
    check([@"c" writeToFile:lyricsSidecarPath(blocked) atomically:YES encoding:NSUTF8StringEncoding error:nil] &&
          [@"existing d" writeToFile:[folder stringByAppendingPathComponent:@"d.lrc"] atomically:YES
                            encoding:NSUTF8StringEncoding error:nil], @"Write blocking lyrics");
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.fileName = @"d";
    check(applyFileEdit(@[blocked], edit, nil, &warnings, &error) == nil &&
          [error.localizedDescription hasPrefix:@"A lyrics file already uses the new name"] && exists(blocked) &&
          !exists([folder stringByAppendingPathComponent:@"d.wav"]) &&
          [textAt([folder stringByAppendingPathComponent:@"d.lrc"]) isEqualToString:@"existing d"],
          @"Existing destination .lrc blocks rename");
    edit.fileName = @"b";
    check(applyFileEdit(@[blocked], edit, nil, &warnings, &error) == nil &&
          [error.localizedDescription hasPrefix:@"The name is already in use"] && exists(blocked),
          @"Existing destination file blocks rename");
    for (NSString* name in @[@"", @"x/y", @"bad:name", @"..", @"trailing.", @" padded"]) {
        edit.fileName = name;
        check(applyFileEdit(@[blocked], edit, nil, &warnings, &error) == nil && exists(blocked),
              [@"Invalid file name rejected: " stringByAppendingString:name]);
    }

    NSString* second = makeWave(folder, @"e.wav", @"E", @"Artist", @"Album");
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.title = @"Same";
    check(applyFileEdit(@[renamed, second], edit, nil, &warnings, &error) == nil &&
          [error.localizedDescription containsString:@"single file"], @"Multi-file edits cannot set Title");
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.fileName = @"x";
    check(applyFileEdit(@[renamed, second], edit, nil, &warnings, &error) == nil, @"Multi-file edits cannot rename");
    NSString* raw = makeRaw(folder, @"tone.raw");
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.artist = @"x";
    check(applyFileEdit(@[raw], edit, nil, &warnings, &error) == nil &&
          [error.localizedDescription containsString:@"RAW/PCM"], @"RAW files reject tag edits");
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.lyrics = @"[00:00.10]Raw words";
    check(applyFileEdit(@[raw], edit, nil, &warnings, &error).count == 1 &&
          [textAt(lyricsSidecarPath(raw)) isEqualToString:@"[00:00.10]Raw words"], @"RAW files accept lyrics");
    check(applyFileEdit(@[raw], edit, nil, &warnings, &error) == nil &&
          [error.localizedDescription containsString:@"explicit replacement"], @"Existing .lrc needs explicit replace");
    edit.replaceLyrics = YES;
    edit.lyrics = @"[00:00.20]Replaced";
    check(applyFileEdit(@[raw], edit, nil, &warnings, &error).count == 1 &&
          [textAt(lyricsSidecarPath(raw)) isEqualToString:@"[00:00.20]Replaced"], @"Explicit .lrc replacement");

    NSData* red = pngData(NSColor.redColor);
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.artwork = red;
    check(applyFileEdit(@[second], edit, nil, &warnings, &error).count == 1 && hasEmbeddedPicture(second),
          @"Artwork is embedded");
    edit.artwork = pngData(NSColor.blueColor);
    check(applyFileEdit(@[second], edit, nil, &warnings, &error) == nil, @"Existing artwork needs explicit replace");
    edit.replaceArtwork = YES;
    check(applyFileEdit(@[second], edit, nil, &warnings, &error).count == 1, @"Explicit artwork replacement");
    {
        TagLib::FileRef file(second.fileSystemRepresentation, false);
        NSData* front = frontArtwork(file);
        check([front isEqualToData:edit.artwork] && file.complexProperties("PICTURE").size() == 1,
              @"Front cover replaced, not duplicated");
    }

    edit = [[MPlayerMetadataEdit alloc] init];
    edit.artist = @"Rolled back";
    __block NSUInteger committed = 0;
    files = applyFileEdit(@[renamed, second], edit, ^BOOL(NSArray<MPlayerEditedFile*>* edited, NSError** saveError) {
        committed = edited.count;
        for (MPlayerEditedFile* file in edited) {
            if (![tagsAt(file.filePath)[@"artist"] isEqualToString:@"Rolled back"]) return YES;
        }
        *saveError = mplayerError(@"Test", 1, @"Playlist save failed.");
        return NO;
    }, &warnings, &error);
    check(files == nil && committed == 2 && [error.localizedDescription hasPrefix:@"No file edits were kept."] &&
          [tagsAt(renamed)[@"artist"] isEqualToString:@"Artist"] && [tagsAt(second)[@"artist"] isEqualToString:@"Artist"] &&
          hasEmbeddedPicture(second) && hiddenLeftovers(folder).count == 0,
          @"Reference save failure rolls back every committed file");

    NSString* corrupt = [folder stringByAppendingPathComponent:@"corrupt.wav"];
    check([[@"not audio" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:corrupt atomically:YES],
          @"Write corrupt WAV");
    files = applyFileEdit(@[renamed, corrupt], edit, nil, &warnings, &error);
    check(files == nil && [tagsAt(renamed)[@"artist"] isEqualToString:@"Artist"] &&
          hiddenLeftovers(folder).count == 0, @"Staging failure leaves every file unchanged");
}

// The step block returns YES once it has clicked the button that should close the dialog.
static void driveDialog(MPlayerAppDelegate* delegate, void (^open)(void), BOOL (^step)(MPlayerDialog* dialog))
{
    NSDate* start = NSDate.date;
    __block BOOL done = NO;
    NSTimer* timer = [NSTimer timerWithTimeInterval:0.02 repeats:YES block:^(NSTimer* t) {
        (void)t;
        check(-start.timeIntervalSinceNow < 30, @"Dialog test timed out");
        MPlayerDialog* dialog = delegate.activeDialog;
        if (!done && dialog != nil && NSApp.modalWindow == dialog.window) done = step(dialog);
    }];
    [NSRunLoop.currentRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
    open();
    [timer invalidate];
    check(delegate.activeDialog == nil && NSApp.modalWindow == nil, @"Dialog closed");
}

static void checkDelegateEditing(MPlayerAppDelegate* delegate)
{
    NSString* folder = fixtureFolder(@"delegate");
    NSString* first = makeWave(folder, @"one.wav", @"One", @"Solo", @"First album");
    NSString* second = makeWave(folder, @"two.wav", @"Two", @"Solo", @"First album");
    NSString* raw = makeRaw(folder, @"three.raw");
    check([@"[00:00.10]One" writeToFile:lyricsSidecarPath(first) atomically:YES encoding:NSUTF8StringEncoding
                                 error:nil], @"Write delegate lyrics");
    MPlayerPlaylist* other = showPlaylist(delegate, @"Other", @[first]);
    MPlayerPlaylist* playlist = showPlaylist(delegate, @"Edit", @[first, second, raw]);
    NSString* firstIdentifier = playlist.tracks[0].identifier;

    selectRows(delegate, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)]);
    driveDialog(delegate, ^{ [delegate editTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFilePropertiesDialog* dialog = (MPlayerFilePropertiesDialog*)base;
        check([dialog isKindOfClass:MPlayerFilePropertiesDialog.class], @"Edit dialog opened");
        check(!dialog.checks[0].enabled && !dialog.checks[1].enabled && !dialog.fields[0].enabled &&
              !dialog.fields[1].enabled && dialog.checks[2].enabled && dialog.checks[3].enabled &&
              !dialog.saveButton.enabled, @"Multi-file edit disables File name and Title");
        check([dialog.fields[2].stringValue isEqualToString:@"Solo"] &&
              [dialog.fields[3].stringValue isEqualToString:@"First album"], @"Common Artist/Album are shown");
        [dialog.checks[2] performClick:nil];
        check(dialog.fields[2].enabled && !dialog.fields[3].enabled && dialog.saveButton.enabled,
              @"Checking a field enables it and Save");
        [dialog.window makeFirstResponder:nil];
        dialog.fields[2].stringValue = @"Duo";
        [dialog.saveButton performClick:nil];
        return YES;
    });
    check([tagsAt(first)[@"artist"] isEqualToString:@"Duo"] && [tagsAt(second)[@"artist"] isEqualToString:@"Duo"] &&
          [tagsAt(first)[@"title"] isEqualToString:@"One"] && [tagsAt(second)[@"album"] isEqualToString:@"First album"],
          @"Multi-file Artist applies to all selected files only");
    check([playlist.tracks[0].artist isEqualToString:@"Duo"] && [other.tracks[0].artist isEqualToString:@"Duo"],
          @"Every playlist referencing the file is refreshed");

    selectRows(delegate, [NSIndexSet indexSetWithIndex:2]);
    driveDialog(delegate, ^{ [delegate editTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFilePropertiesDialog* dialog = (MPlayerFilePropertiesDialog*)base;
        check(dialog.checks[0].enabled && !dialog.checks[1].enabled && !dialog.checks[2].enabled &&
              !dialog.checks[3].enabled, @"RAW edit only allows the file name");
        [dialog.cancelButton performClick:nil];
        return YES;
    });

    selectRows(delegate, [NSIndexSet indexSetWithIndex:0]);
    __block NSInteger state = 0;
    driveDialog(delegate, ^{ [delegate editTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFilePropertiesDialog* dialog = (MPlayerFilePropertiesDialog*)base;
        if (state == 0) {
            check(dialog.checks[0].enabled && dialog.checks[1].enabled, @"Single-file edit enables every field");
            [dialog.checks[0] performClick:nil];
            [dialog.window makeFirstResponder:nil];
            dialog.fields[0].stringValue = @"two";
            [dialog.saveButton performClick:nil];
            check(NSApp.modalWindow == dialog.window && [dialog.statusLabel.stringValue containsString:@"already in use"],
                  @"Rename conflict is shown inline and the dialog stays open");
            dialog.fields[0].stringValue = @"renamed one";
            state = 1;
            [dialog.saveButton performClick:nil];
            return YES;
        }
        return NO;
    });
    NSString* renamed = [folder stringByAppendingPathComponent:@"renamed one.wav"].stringByStandardizingPath;
    check(exists(renamed) && !exists(first) && exists(lyricsSidecarPath(first)) &&
          [textAt(lyricsSidecarPath(renamed)) isEqualToString:@"[00:00.10]One"], @"Dialog rename copies lyrics");
    check([playlist.tracks[0].filePath isEqualToString:renamed] && [other.tracks[0].filePath isEqualToString:renamed] &&
          [playlist.tracks[0].identifier isEqualToString:firstIdentifier], @"Rename keeps track identity everywhere");
    NSString* saved = [libraryDirectory() stringByAppendingPathComponent:
        [other.identifier stringByAppendingString:@".playlist.json"]];
    check([textAt(saved) containsString:@"renamed one.wav"], @"Referencing playlists are saved");

    NSError* error = nil;
    delegate.player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:second] error:&error];
    delegate.playingTrack = playlist.tracks[1];
    delegate.playingPlaylist = playlist;
    MPlayerMetadataEdit* edit = [[MPlayerMetadataEdit alloc] init];
    edit.album = @"Second album";
    check([delegate applyMetadataEdit:edit toPaths:@[second] error:&error] && delegate.player == nil &&
          delegate.playingTrack == nil && [playlist.tracks[1].album isEqualToString:@"Second album"],
          @"Editing the playing file stops playback first");

    NSString* library = libraryDirectory();
    chmod(library.fileSystemRepresentation, 0555);
    edit = [[MPlayerMetadataEdit alloc] init];
    edit.artist = @"Never saved";
    BOOL applied = [delegate applyMetadataEdit:edit toPaths:@[renamed, second] error:&error];
    chmod(library.fileSystemRepresentation, 0755);
    check(!applied && [tagsAt(renamed)[@"artist"] isEqualToString:@"Duo"] &&
          [tagsAt(second)[@"artist"] isEqualToString:@"Duo"] && [playlist.tracks[0].artist isEqualToString:@"Duo"] &&
          [playlist.tracks[0].filePath isEqualToString:renamed] && hiddenLeftovers(folder).count == 0 &&
          [delegate.statusLabel.stringValue hasPrefix:@"File editing failed:"],
          @"Playlist save failure rolls back files and tracks");
    [delegate.playlists removeAllObjects];
}

static NSString* lrclibJSON(NSArray<NSDictionary*>* items)
{
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:items options:0 error:nil]
                                 encoding:NSUTF8StringEncoding];
}

static void checkFetchDialog(MPlayerAppDelegate* delegate, FakeSongLookup* lookup)
{
    NSString* folder = fixtureFolder(@"fetch");
    NSString* path = makeWave(folder, @"04 - Band - Fixture Song.wav");
    NSString* raw = makeRaw(folder, @"Band - Raw Song.raw");
    lookup.responses = @{
        @"fixturesong": lrclibJSON(@[
            @{@"id": @10, @"trackName": @"Fixture Song", @"artistName": @"Band", @"albumName": @"Fixtures",
              @"duration": @1, @"syncedLyrics": @"[00:00.10]Fetched words", @"plainLyrics": @"Fetched words"},
            @{@"id": @11, @"trackName": @"Fixture Song (Live)", @"artistName": @"Band", @"albumName": @"Live",
              @"duration": @200, @"plainLyrics": @"Live words"},
            @{@"id": @12, @"trackName": @"Other", @"artistName": @"Someone", @"albumName": @"",
              @"duration": @1}]),
        @"rawsong": lrclibJSON(@[@{@"id": @20, @"trackName": @"Raw Song", @"artistName": @"Band",
                                  @"duration": @1, @"syncedLyrics": @"[00:00.20]Raw fetched"}])
    };
    showPlaylist(delegate, @"Fetch", @[path, raw]);
    MPlayerTrack* track = delegate.selectedPlaylist.tracks[0];
    NSString* identifier = track.identifier;

    selectRows(delegate, [NSIndexSet indexSetWithIndex:0]);
    driveDialog(delegate, ^{ [delegate fetchTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFetchPropertiesDialog* dialog = (MPlayerFetchPropertiesDialog*)base;
        if (dialog.busy) return NO;
        check(dialog.matches.count == 3 && [dialog.matches[0].song.title isEqualToString:@"Fixture Song"],
              @"Fetch dialog lists ranked candidates");
        [dialog.candidatesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        check([dialog.fields[2].stringValue isEqualToString:@"Band"] && dialog.lyricsTable.selectedRow == 0 &&
              [dialog.previewView.string isEqualToString:@"[00:00.10]Fetched words"], @"Candidate selection fills fields");
        [dialog.cancelButton performClick:nil];
        return YES;
    });
    check([lookup.queries.lastObject.title isEqualToString:@"Fixture Song"] &&
          [lookup.queries.lastObject.artist isEqualToString:@"Band"], @"Filename hint drives the first search");
    check(tagsAt(path)[@"title"].length == 0 && !exists(lyricsSidecarPath(path)) && !hasEmbeddedPicture(path),
          @"Cancel makes no changes");

    __block NSInteger state = 0;
    driveDialog(delegate, ^{ [delegate fetchTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFetchPropertiesDialog* dialog = (MPlayerFetchPropertiesDialog*)base;
        if (dialog.busy) return NO;
        if (state == 0) {
            [dialog.candidatesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            [dialog.window makeFirstResponder:nil];
            dialog.fields[3].stringValue = @"Edited Album";
            [dialog controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                       object:dialog.fields[3]]];
            check(dialog.candidatesTable.selectedRow == -1 && dialog.lyricMatches.count == 0 &&
                  dialog.previewView.string.length == 0 &&
                  [dialog.statusLabel.stringValue containsString:@"Refresh lyrics list"],
                  @"Editing a search field clears stale lyric selection");
            [dialog.searchButton performClick:nil];
            state = 1;
            return NO;
        }
        else if (state == 1) {
            check([lookup.queries.lastObject.album isEqualToString:@"Edited Album"], @"Refresh searches edited values");
            [dialog.candidatesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            [dialog.window makeFirstResponder:nil];
            [dialog.checks[0] performClick:nil];
            dialog.fields[0].stringValue = @"Band - Fixture Song";
            [dialog.checks[3] performClick:nil];
            [dialog.coverCheck performClick:nil];
            state = 2;
            [dialog.saveButton performClick:nil];
            return YES;
        }
        return NO;
    });
    NSString* renamed = [folder stringByAppendingPathComponent:@"Band - Fixture Song.wav"].stringByStandardizingPath;
    NSDictionary* tags = tagsAt(renamed);
    check(exists(renamed) && !exists(path) && [tags[@"title"] isEqualToString:@"Fixture Song"] &&
          [tags[@"artist"] isEqualToString:@"Band"] && [tags[@"album"] length] == 0,
          @"Fetch saves only checked fields and renames with the extension kept");
    check([textAt(lyricsSidecarPath(renamed)) isEqualToString:@"[00:00.10]Fetched words"] && hasEmbeddedPicture(renamed),
          @"Fetch saves selected lyrics and the album picture");
    check([lookup.coverRequests.lastObject.album isEqualToString:@"Fixtures"],
          @"Picture lookup uses the edited fields");
    check([delegate.selectedPlaylist.tracks[0].filePath isEqualToString:renamed] &&
          [delegate.selectedPlaylist.tracks[0].identifier isEqualToString:identifier], @"Fetched rename keeps identity");

    selectRows(delegate, [NSIndexSet indexSetWithIndex:1]);
    driveDialog(delegate, ^{ [delegate fetchTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerFetchPropertiesDialog* dialog = (MPlayerFetchPropertiesDialog*)base;
        if (dialog.busy) return NO;
        check(!dialog.checks[1].enabled && !dialog.checks[2].enabled && !dialog.checks[3].enabled &&
              !dialog.coverCheck.enabled && dialog.checks[0].enabled, @"RAW fetch only allows rename and lyrics");
        [dialog.candidatesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [dialog.saveButton performClick:nil];
        return YES;
    });
    check([textAt(lyricsSidecarPath(raw)) isEqualToString:@"[00:00.20]Raw fetched"], @"RAW fetch saves .lrc only");

    lookup.responses = @{@"fixturesong": @"FAIL"};
    selectRows(delegate, [NSIndexSet indexSetWithIndex:0]);
    driveDialog(delegate, ^{ [delegate fetchTrackProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        if (base.busy) return NO;
        check([base.statusLabel.stringValue isEqualToString:@"Lookup failed: Service unavailable."],
              @"Service errors are reported, not shown as no matches");
        [base.cancelButton performClick:nil];
        return YES;
    });
    [delegate.playlists removeAllObjects];
}

static void checkPlaylistFetch(MPlayerAppDelegate* delegate, FakeSongLookup* lookup)
{
    NSString* folder = fixtureFolder(@"playlist");
    NSString* confident = makeWave(folder, @"confident.wav", @"Alpha", @"Band", @"");
    NSString* ambiguous = makeWave(folder, @"ambiguous.wav", @"Beta", @"Band", @"");
    NSString* existing = makeWave(folder, @"existing.wav", @"Gamma", @"Band", @"");
    NSString* raw = makeRaw(folder, @"Band - Delta.raw");
    NSString* failing = makeWave(folder, @"failing.wav", @"Epsilon", @"Band", @"");
    NSString* coverless = makeWave(folder, @"coverless.wav", @"Zeta", @"Band", @"");
    check([@"[00:00.00]Keep me" writeToFile:lyricsSidecarPath(existing) atomically:YES
                                   encoding:NSUTF8StringEncoding error:nil], @"Write existing lyrics");
    NSError* error = nil;
    check(writeTags(existing, nil, nil, nil, pngData(NSColor.greenColor), &error), @"Existing picture");
    NSDictionary* (^item)(NSInteger, NSString*, NSString*) = ^NSDictionary*(NSInteger identifier, NSString* title,
                                                                           NSString* album) {
        return @{@"id": @(identifier), @"trackName": title, @"artistName": @"Band", @"albumName": album,
                 @"duration": @1, @"syncedLyrics": [NSString stringWithFormat:@"[00:00.10]%@ online", title]};
    };
    lookup.responses = @{
        @"alpha": lrclibJSON(@[item(1, @"Alpha", @"Album A")]),
        @"beta": lrclibJSON(@[item(2, @"Beta", @"Album A"), item(3, @"Beta", @"Album B")]),
        @"gamma": lrclibJSON(@[item(4, @"Gamma", @"Album G")]),
        @"zeta": lrclibJSON(@[item(6, @"Zeta", @"No Cover")]),
        @"delta": lrclibJSON(@[item(5, @"Delta", @"")]),
        @"epsilon": @"FAIL"
    };
    lookup.coverlessAlbums = [NSSet setWithObject:@"No Cover"];
    [lookup.coverRequests removeAllObjects];
    MPlayerPlaylist* playlist = showPlaylist(delegate, @"Batch", @[confident, ambiguous, existing, raw, failing, coverless, confident]);
    check([delegate validateMenuItem:[[NSMenuItem alloc] initWithTitle:@"" action:@selector(fetchPlaylistProperties:)
                                                         keyEquivalent:@""]], @"Playlist fetch menu item enabled");
    __block NSInteger state = 0;
    __block NSArray<NSString*>* results = nil;
    __block NSString* summary = nil;
    driveDialog(delegate, ^{ [delegate fetchPlaylistProperties:nil]; }, ^BOOL(MPlayerDialog* base) {
        MPlayerPlaylistFetchDialog* dialog = (MPlayerPlaylistFetchDialog*)base;
        if (state == 0) {
            check([dialog isKindOfClass:MPlayerPlaylistFetchDialog.class] && dialog.startButton.enabled,
                  @"Playlist fetch opens a confirmation window");
            dialog.delay = 0;
            [lookup.queries removeAllObjects];
            [dialog.startButton performClick:nil];
            state = 1;
        }
        else if (state == 1 && !dialog.busy) {
            results = [dialog.results copy];
            summary = dialog.statusLabel.stringValue;
            [dialog.cancelButton performClick:nil];
            return YES;
        }
        return NO;
    });
    check([summary isEqualToString:@"4 updated, 1 skipped, 1 failed; 1 picture warning(s). No files were renamed."],
          summary ?: @"Playlist fetch summary");
    check(results.count == 6 && lookup.queries.count == 6, @"Each unique file is processed once");
    check([tagsAt(confident)[@"album"] isEqualToString:@"Album A"] &&
          [textAt(lyricsSidecarPath(confident)) isEqualToString:@"[00:00.10]Alpha online"] &&
          hasEmbeddedPicture(confident), @"Confident match updates tags, lyrics and missing picture");
    check([tagsAt(ambiguous)[@"album"] length] == 0 && !exists(lyricsSidecarPath(ambiguous)) &&
          [results[1] containsString:@"skipped"], @"Ambiguous match is skipped");
    check([tagsAt(existing)[@"album"] isEqualToString:@"Album G"] &&
          [textAt(lyricsSidecarPath(existing)) isEqualToString:@"[00:00.00]Keep me"], @"Existing lyrics are preserved");
    {
        TagLib::FileRef file(existing.fileSystemRepresentation, false);
        check([frontArtwork(file) isEqualToData:pngData(NSColor.greenColor)], @"Existing picture is preserved");
    }
    check([textAt(lyricsSidecarPath(raw)) isEqualToString:@"[00:00.10]Delta online"] &&
          [results[3] isEqualToString:@"Band - Delta.raw: updated"], @"RAW playlist fetch saves lyrics only");
    check([results[4] hasPrefix:@"failing.wav: failed - Service unavailable."], @"Lookup failures are reported");
    check([results[5] isEqualToString:@"coverless.wav: updated; no exact cover available"] &&
          [tagsAt(coverless)[@"album"] isEqualToString:@"No Cover"] && !hasEmbeddedPicture(coverless),
          @"Missing covers are reported as picture warnings");
    check(exists(confident) && exists(raw) && playlist.tracks.count == 7, @"Playlist fetch never renames");
    for (MPlayerSongCandidate* candidate in lookup.coverRequests) {
        check(![candidate.album isEqualToString:@"Album B"], @"No picture lookup for skipped files");
    }
    [delegate.playlists removeAllObjects];
}

static void checkLiveServices()
{
    MPlayerOnlineSongLookup* lookup = [[MPlayerOnlineSongLookup alloc] init];
    MPlayerCancellation* cancellation = [[MPlayerCancellation alloc] init];
    NSError* error = nil;
    MPlayerSongQuery* query = [MPlayerSongQuery queryWithTitle:@"Hello" artist:@"Adele" album:@"25" duration:295];
    NSArray<MPlayerSongMatch*>* matches = [lookup searchSongs:query cancellation:cancellation error:&error];
    check(matches.count > 0, error.localizedDescription ?: @"Live LRCLIB search");
    NSData* cover = [lookup coverForSong:matches[0].song cancellation:cancellation error:&error];
    check(error == nil, error.localizedDescription ?: @"Live cover lookup");
    NSLog(@"Live services: %lu candidates, cover %lu bytes", matches.count, cover.length);
    lookup.netEase = YES;
    MPlayerSongQuery* chinese = [MPlayerSongQuery queryWithTitle:@"晴天" artist:@"周杰伦" album:@"" duration:269];
    NSArray<MPlayerSongMatch*>* found = [lookup searchSongs:chinese cancellation:cancellation error:&error];
    NSUInteger timed = [found indexesOfObjectsPassingTest:^BOOL(MPlayerSongMatch* match, NSUInteger index, BOOL* stop) {
        (void)index;
        (void)stop;
        return match.song.netEase && match.song.syncedLyrics.length > 0;
    }].count;
    check(timed > 0, error.localizedDescription ?: @"Live NetEase search");
}

static void runFor(NSTimeInterval seconds)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// MPLAYER_FFMPEG_FIXTURES names a folder of formats AVFoundation cannot decode (FFmpeg is decode-only, so the
// tests cannot create them). Each file must be at least 3 seconds long.
static void checkFFmpegPlayback(MPlayerAppDelegate* delegate, NSString* folder)
{
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        NSString* path = [folder stringByAppendingPathComponent:name];
        if (needsFFmpeg(path)) [paths addObject:path];
    }
    [paths sortUsingSelector:@selector(compare:)];
    check(paths.count > 0, @"FFmpeg fixtures exist");
    MPlayerPlaylist* playlist = showPlaylist(delegate, @"FFmpeg", paths);
    [delegate.modePopup selectItemAtIndex:0];
    for (MPlayerTrack* track in playlist.tracks) {
        NSString* name = track.filePath.lastPathComponent;
        check(track.issue.length == 0 && track.sampleRate > 0 && track.channels > 0 && track.duration > 3,
              [name stringByAppendingString:@": FFmpeg probe fills in the stream details"]);
        [delegate playTrack:track playlist:playlist];
        check([(id)delegate.player isKindOfClass:FFPlayer.class] && delegate.player.isPlaying,
              [name stringByAppendingString:@": FFmpeg plays the file"]);
        runFor(1.5);
        check(delegate.player.currentTime > 0.8, [name stringByAppendingString:@": playback advances"]);
        delegate.positionSlider.doubleValue = 2;
        [delegate positionChanged:delegate.positionSlider];
        runFor(0.3);
        check(std::fabs(delegate.player.currentTime - 2.3) < 0.4, [name stringByAppendingString:@": seeking"]);
        [delegate stop:nil];
        check(!delegate.player.isPlaying && delegate.player.currentTime == 0 &&
              [delegate.playbackStateLabel.stringValue isEqualToString:@"Stopped"],
              [name stringByAppendingString:@": stop rewinds"]);
        [delegate playPause:nil];
        runFor(0.5);
        check(delegate.player.isPlaying && delegate.player.currentTime > 0.1, [name stringByAppendingString:@": play after stop"]);
        delegate.player.currentTime = delegate.player.duration - 0.3;
        runFor(1.2);
        check(!delegate.player.isPlaying && [delegate.statusLabel.stringValue isEqualToString:@"End of file"],
              [name stringByAppendingString:@": the end of the file stops playback"]);
    }
    [delegate closePlayback];
    NSLog(@"PASS: FFmpeg playback of %@", [paths valueForKey:@"lastPathComponent"]);
}

static void checkFormatProbe()
{
    check([formatProbeNormalize(@[@"MP3", @".wav", @"..Flac", @" ogg ", @"", @".", @3, @"mp3"])
              isEqualToArray:@[@".flac", @".mp3", @".ogg", @".wav"]], @"Extensions are normalised");
    check([formatProbeMerge(@[@[@".mp3", @"AIF"], @[@"WAV", @"mp3"], @[]])
              isEqualToArray:@[@".aif", @".mp3", @".wav"]], @"Extension lists merge");

    NSDictionary* valid = formatProbeCapabilities(@[@"MP3", @".flac"], @[@"FLAC"], @"1.0");
    NSArray* expected = @[@".flac", @".mp3", @".pcm", @".raw", @".wav"];
    NSArray<NSString*>* routed = nil;
    check([formatProbeSavedExtensions(valid, @"1.0", &routed) isEqualToArray:expected] &&
          [routed isEqualToArray:@[@".flac"]], @"Valid capabilities are used");
    check(formatProbeSavedExtensions(nil, @"1.0", nil) == nil, @"Missing capabilities re-probe");
    check(formatProbeSavedExtensions(@"text", @"1.0", nil) == nil, @"Malformed capabilities re-probe");
    check(formatProbeSavedExtensions(valid, @"1.1", nil) == nil, @"An app upgrade re-probes");
    NSMutableDictionary* changed = [valid mutableCopy];
    changed[@"ProbeVersion"] = @(kFormatProbeVersion + 1);
    check(formatProbeSavedExtensions(changed, @"1.0", nil) == nil, @"A new probe version re-probes");
    changed[@"ProbeVersion"] = @YES;
    check(formatProbeSavedExtensions(changed, @"1.0", nil) == nil, @"A boolean probe version is malformed");
    changed = [valid mutableCopy];
    [changed removeObjectForKey:@"FfmpegExtensions"];
    check(formatProbeSavedExtensions(changed, @"1.0", nil) == nil, @"Missing FFmpeg routing re-probes");
    changed = [valid mutableCopy];
    changed[@"AudioExtensions"] = @[@".mp3", @7];
    check(formatProbeSavedExtensions(changed, @"1.0", nil) == nil, @"A non-string extension is malformed");
    changed[@"AudioExtensions"] = @[@".exe"];
    check(formatProbeSavedExtensions(changed, @"1.0", nil) == nil, @"No known extensions re-probes");
    changed[@"AudioExtensions"] = @[@".exe", @"MP3", @".flac"];
    changed[@"FfmpegExtensions"] = @[@".flac", @".ogg", @".m4a", @".exe"];
    check([formatProbeSavedExtensions(changed, @"1.0", &routed) isEqualToArray:expected] &&
          [routed isEqualToArray:@[@".flac"]], @"Saved extensions outside the candidates are ignored");

    NSArray<NSString*>* everyAVFoundationEntry = @[@".mp3", @".m4a", @".aac", @".aiff", @".aif", @".caf", @".flac"];
    check([formatProbeFFmpegFallbackExtensions(@[]) isEqualToArray:formatProbeNormalize(everyAVFoundationEntry)],
          @"FFmpeg can stand in for every AVFoundation entry of the static list");
    check([formatProbeFFmpegFallbackExtensions(@[@".mp3", @".m4a", @".aac", @".aiff", @".aif", @".caf"])
              isEqualToArray:@[@".flac"]], @"Only formats AVFoundation omits fall back to FFmpeg");

    NSArray<NSString*>* detectedRouted = nil;
    NSArray<NSString*>* detected = formatProbeDetect(&detectedRouted);
    for (NSString* extension in formatProbeStaticExtensions()) {
        check([detected containsObject:extension], [extension stringByAppendingString:@" is still accepted"]);
    }
    check([detected isEqualToArray:formatProbeNormalize(detected)], @"Detected list is normalised");
    NSSet* candidates = [NSSet setWithArray:formatProbeCandidateExtensions()];
    check([[NSSet setWithArray:detected] isSubsetOfSet:candidates], @"Only candidates are detected");
    check([[NSSet setWithArray:detectedRouted] isSubsetOfSet:[NSSet setWithArray:detected]] &&
          ![[NSSet setWithArray:detectedRouted] intersectsSet:[NSSet setWithArray:formatProbeAVFoundationExtensions()]],
          @"Only formats AVFoundation does not list are routed to FFmpeg");

    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:kFormatCapabilitiesKey];
    check([formatProbeLoad(defaults, @"1.0", NO, &routed) isEqualToArray:detected] &&
          [routed isEqualToArray:detectedRouted], @"First run probes");
    id saved = [defaults objectForKey:kFormatCapabilitiesKey];
    check([formatProbeSavedExtensions(saved, @"1.0", &routed) isEqualToArray:detected] &&
          [routed isEqualToArray:detectedRouted], @"Capabilities round-trip");
    NSData* json = [NSJSONSerialization dataWithJSONObject:saved options:0 error:nil];
    id parsed = json == nil ? nil : [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    check([formatProbeSavedExtensions(parsed, @"1.0", nil) isEqualToArray:detected], @"Capabilities are JSON");
    NSMutableDictionary* edited = [saved mutableCopy];
    edited[@"AudioExtensions"] = @[@".mp3"];
    edited[@"Note"] = @"kept";
    [defaults setObject:edited forKey:kFormatCapabilitiesKey];
    check([formatProbeLoad(defaults, @"1.0", NO, nil) isEqualToArray:@[@".mp3", @".pcm", @".raw", @".wav"]],
          @"A valid saved list is used without probing");
    check([formatProbeLoad(defaults, @"2.0", NO, nil) isEqualToArray:detected], @"An upgrade re-probes");
    saved = [defaults objectForKey:kFormatCapabilitiesKey];
    check([saved[@"AppVersion"] isEqualToString:@"2.0"] && [saved[@"Note"] isEqualToString:@"kept"],
          @"Re-probing saves the version and keeps extra keys");
    check([formatProbeLoad(defaults, @"2.0", YES, nil) isEqualToArray:detected], @"A forced probe re-detects");

    gAudioExtensions = @[@".wav"];
    check(isSupportedPath(@"/music/a.WAV") && !isSupportedPath(@"/music/a.mp3") && !isSupportedPath(@"/music/a"),
          @"The detected list gates adding files");
    check(isKnownAudioPath(@"/music/a.mp3") && !isKnownAudioPath(@"/music/a.txt"),
          @"Saved playlists do not depend on the detected list");
    gAudioExtensions = nil;
    check(isSupportedPath(@"/music/a.mp3"), @"The built-in list applies before detection");
    check(!needsFFmpeg(@"/music/a.flac") && needsFFmpeg(@"/music/a.ogg"), @"AVFoundation formats use AVAudioPlayer");
    gFFmpegExtensions = @[@".flac"];
    check(needsFFmpeg(@"/music/a.FLAC") && !needsFFmpeg(@"/music/a.mp3"), @"FFmpeg-only formats are routed to FFmpeg");
    gFFmpegExtensions = nil;
    [defaults removeObjectForKey:kFormatCapabilitiesKey];
    NSLog(@"PASS: format detection %@ (FFmpeg only: %@)", [detected componentsJoinedByString:@" "],
          [detectedRouted componentsJoinedByString:@" "]);
}

int main(int argc, const char* argv[])
{
    @autoreleasepool {
        check(argc == 2, @"Usage: mplayer-editing-tests <fixture-folder>");
        gFixtures = [@(argv[1]) stringByAppendingPathComponent:NSUUID.UUID.UUIDString].stringByStandardizingPath;
        gLibraryDirectoryOverride = [gFixtures stringByAppendingPathComponent:@"library"];
        check([NSFileManager.defaultManager createDirectoryAtPath:gLibraryDirectoryOverride
            withIntermediateDirectories:YES attributes:nil error:nil], @"Create test library");
        NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
        NSString* domain = NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
        check(![domain isEqualToString:@"org.tianwang.mplayer"], @"Tests use their own preferences domain");
        [defaults removePersistentDomainForName:domain];

        checkMatching();
        checkLyricsParsing();
        checkFormatProbe();
        checkFileEditor();

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        MPlayerAppDelegate* delegate = [[MPlayerAppDelegate alloc] init];
        delegate.playlists = [NSMutableArray array];
        delegate.playbackHistory = [NSMutableArray array];
        [delegate registerDefaults];
        [delegate buildMenus];
        [delegate buildWindow];
        [delegate.window makeKeyAndOrderFront:nil];
        FakeSongLookup* lookup = [[FakeSongLookup alloc] init];
        lookup.cover = pngData(NSColor.orangeColor);
        delegate.songLookup = lookup;

        checkLyricsLoading(delegate);
        checkDelegateEditing(delegate);
        checkFetchDialog(delegate, lookup);
        checkPlaylistFetch(delegate, lookup);
        if ([NSProcessInfo.processInfo.environment[@"MPLAYER_LIVE_TESTS"] isEqualToString:@"1"]) checkLiveServices();
        NSString* ffmpegFixtures = NSProcessInfo.processInfo.environment[@"MPLAYER_FFMPEG_FIXTURES"];
        if (ffmpegFixtures.length > 0) checkFFmpegPlayback(delegate, ffmpegFixtures);

        [delegate.window orderOut:nil];
        [defaults removePersistentDomainForName:domain];
        [NSFileManager.defaultManager removeItemAtPath:gFixtures error:nil];
        NSLog(@"PASS: matching/ranking, confident-match rules, lyrics decoding/loading, transactional edits, "
              @"lrc copy-on-rename, rollback, edit/fetch/playlist-fetch dialogs");
    }
    return 0;
}
