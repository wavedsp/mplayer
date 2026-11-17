#import "FormatProbe.h"
#import "FFPlayer.h"

#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString* const kFormatCapabilitiesKey = @"FormatCapabilities";
const NSInteger kFormatProbeVersion = 1;

namespace {

// Decoded by the app itself (RAW/PCM are wrapped as WAV for AVAudioPlayer), so always accepted.
NSArray<NSString*>* baselineExtensions()
{
    return @[@".raw", @".pcm", @".wav"];
}

// Played by AVAudioPlayer (FFmpeg takes over if it refuses a file). TagLib reads tags and artwork for all of them
// except AC-3, E-AC-3, AMR and Sun audio, whose metadata comes from AVFoundation instead.
NSArray<NSString*>* avFoundationCandidates()
{
    return @[@".mp3", @".m4a", @".m4b", @".aac", @".aiff", @".aif", @".aifc", @".caf", @".flac",
             @".ac3", @".eac3", @".amr", @".snd", @".au"];
}

// The extensions needsFFmpeg routes to FFPlayer, with the demuxers and decoders each needs.
NSDictionary<NSString*, NSArray<NSArray<NSString*>*>*>* ffmpegCandidates()
{
    return @{
        @".wma": @[@[@"asf"], @[@"wmav2", @"wmav1", @"wmapro"]],
        @".ogg": @[@[@"ogg"], @[@"vorbis", @"opus", @"flac"]],
        @".oga": @[@[@"ogg"], @[@"vorbis", @"opus", @"flac"]],
        @".opus": @[@[@"ogg"], @[@"opus"]],
        @".ape": @[@[@"ape"], @[@"ape"]],
        @".wv": @[@[@"wv"], @[@"wavpack"]],
        @".mpc": @[@[@"mpc", @"mpc8"], @[@"mpc7", @"mpc8"]]
    };
}

// The AVFoundation-routed entries of the static list with the FFmpeg demuxers and decoders that also play them, so
// a format accepted before detection is never lost when AVFoundation leaves it out.
NSDictionary<NSString*, NSArray<NSArray<NSString*>*>*>* staticFFmpegFallbacks()
{
    return @{
        @".mp3": @[@[@"mp3"], @[@"mp3float", @"mp3"]],
        @".m4a": @[@[@"mov"], @[@"aac", @"alac"]],
        @".aac": @[@[@"aac"], @[@"aac"]],
        @".aiff": @[@[@"aiff"], @[@"pcm_s16be", @"pcm_s24be"]],
        @".aif": @[@[@"aiff"], @[@"pcm_s16be", @"pcm_s24be"]],
        @".caf": @[@[@"caf"], @[@"pcm_s16le", @"alac", @"aac"]],
        @".flac": @[@[@"flac"], @[@"flac"]]
    };
}

NSArray<NSString*>* ffmpegAvailable(NSDictionary<NSString*, NSArray<NSArray<NSString*>*>*>* candidates,
                                    NSSet<NSString*>* skip)
{
    NSMutableArray<NSString*>* found = [NSMutableArray array];
    for (NSString* extension in candidates) {
        NSArray<NSArray<NSString*>*>* needs = candidates[extension];
        if (![skip containsObject:extension] && [FFPlayer canDemux:needs[0] decode:needs[1]]) {
            [found addObject:extension];
        }
    }
    return formatProbeNormalize(found);
}

BOOL isStringArray(id value)
{
    if (![value isKindOfClass:NSArray.class]) return NO;
    for (id item in (NSArray*)value) {
        if (![item isKindOfClass:NSString.class]) return NO;
    }
    return YES;
}

BOOL isJSONBoolean(id value)
{
    return value == (id)kCFBooleanTrue || value == (id)kCFBooleanFalse;
}

}

NSArray<NSString*>* formatProbeStaticExtensions(void)
{
    return @[@".raw", @".pcm", @".wav", @".mp3", @".m4a", @".aac", @".aiff", @".aif", @".caf", @".wma",
             @".flac", @".ogg", @".oga", @".opus", @".ape", @".wv", @".mpc"];
}

NSArray<NSString*>* formatProbeCandidateExtensions(void)
{
    return formatProbeMerge(@[formatProbeStaticExtensions(), baselineExtensions(), avFoundationCandidates(),
                              ffmpegCandidates().allKeys]);
}

NSArray<NSString*>* formatProbeNormalize(NSArray* extensions)
{
    NSMutableSet<NSString*>* unique = [NSMutableSet set];
    for (id item in extensions) {
        if (![item isKindOfClass:NSString.class]) continue;
        NSString* extension = [(NSString*)item stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
        while ([extension hasPrefix:@"."]) extension = [extension substringFromIndex:1];
        if (extension.length > 0) [unique addObject:[@"." stringByAppendingString:extension]];
    }
    return [unique.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString*>* formatProbeMerge(NSArray<NSArray*>* lists)
{
    NSMutableArray* all = [NSMutableArray array];
    for (id list in lists) {
        if ([list isKindOfClass:NSArray.class]) [all addObjectsFromArray:list];
    }
    return formatProbeNormalize(all);
}

NSArray<NSString*>* formatProbeFFmpegExtensions(void)
{
    return ffmpegAvailable(ffmpegCandidates(), [NSSet set]);
}

NSArray<NSString*>* formatProbeFFmpegFallbackExtensions(NSArray<NSString*>* avfoundation)
{
    return ffmpegAvailable(staticFFmpegFallbacks(), [NSSet setWithArray:formatProbeNormalize(avfoundation)]);
}

NSArray<NSString*>* formatProbeAVFoundationExtensions(void)
{
    NSMutableArray<NSString*>* reported = [NSMutableArray array];
    for (AVFileType identifier in [AVURLAsset audiovisualTypes]) {
        UTType* type = [UTType typeWithIdentifier:identifier];
        if (type == nil || ![type conformsToType:UTTypeAudio]) continue;
        NSArray<NSString*>* extensions = type.tags[UTTagClassFilenameExtension];
        if (extensions != nil) [reported addObjectsFromArray:extensions];
    }
    NSSet<NSString*>* candidates = [NSSet setWithArray:avFoundationCandidates()];
    NSMutableArray<NSString*>* found = [NSMutableArray array];
    for (NSString* extension in formatProbeNormalize(reported)) {
        if ([candidates containsObject:extension]) [found addObject:extension];
    }
    return found;
}

NSArray<NSString*>* formatProbeDetect(NSArray<NSString*>** ffmpegRouted)
{
    if (ffmpegRouted != nullptr) *ffmpegRouted = @[];
    @try {
        NSArray<NSString*>* avfoundation = formatProbeAVFoundationExtensions();
        // AVFoundation always plays MP3 and AAC; reporting nothing means the query failed.
        if (avfoundation.count > 0) {
            NSArray<NSString*>* fallbacks = formatProbeFFmpegFallbackExtensions(avfoundation);
            if (ffmpegRouted != nullptr) *ffmpegRouted = fallbacks;
            return formatProbeMerge(@[baselineExtensions(), formatProbeFFmpegExtensions(), avfoundation, fallbacks]);
        }
        NSLog(@"Format detection found no AVFoundation audio types; using the built-in list");
    }
    @catch (NSException* exception) {
        NSLog(@"Format detection failed (%@); using the built-in list", exception.reason);
    }
    return formatProbeNormalize(formatProbeStaticExtensions());
}

NSArray<NSString*>* formatProbeSavedExtensions(id capabilities, NSString* appVersion,
                                               NSArray<NSString*>** ffmpegRouted)
{
    if (![capabilities isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary* object = capabilities;
    id version = object[@"ProbeVersion"];
    id app = object[@"AppVersion"];
    id list = object[@"AudioExtensions"];
    id routed = object[@"FfmpegExtensions"];
    if (![version isKindOfClass:NSNumber.class] || isJSONBoolean(version) ||
        ![version isEqualToNumber:@(kFormatProbeVersion)]) return nil;
    if (![app isKindOfClass:NSString.class] || ![app isEqualToString:appVersion]) return nil;
    if (!isStringArray(list) || !isStringArray(routed)) return nil;
    NSSet<NSString*>* candidates = [NSSet setWithArray:formatProbeCandidateExtensions()];
    NSMutableArray<NSString*>* accepted = [NSMutableArray array];
    for (NSString* extension in formatProbeNormalize(list)) {
        if ([candidates containsObject:extension]) [accepted addObject:extension];
    }
    if (accepted.count == 0) return nil;
    if (ffmpegRouted != nullptr) {
        NSSet<NSString*>* fallbacks = [NSSet setWithArray:staticFFmpegFallbacks().allKeys];
        NSMutableArray<NSString*>* kept = [NSMutableArray array];
        for (NSString* extension in formatProbeNormalize(routed)) {
            if ([fallbacks containsObject:extension] && [accepted containsObject:extension]) [kept addObject:extension];
        }
        *ffmpegRouted = kept;
    }
    return formatProbeMerge(@[baselineExtensions(), accepted]);
}

NSDictionary<NSString*, id>* formatProbeCapabilities(NSArray<NSString*>* extensions, NSArray<NSString*>* ffmpegRouted,
                                                     NSString* appVersion)
{
    return @{
        @"ProbeVersion": @(kFormatProbeVersion),
        @"AppVersion": appVersion,
        @"AudioExtensions": formatProbeNormalize(extensions),
        @"FfmpegExtensions": formatProbeNormalize(ffmpegRouted)
    };
}

NSArray<NSString*>* formatProbeLoad(NSUserDefaults* defaults, NSString* appVersion, BOOL force,
                                    NSArray<NSString*>** ffmpegRouted)
{
    id saved = [defaults objectForKey:kFormatCapabilitiesKey];
    NSArray<NSString*>* routed = nil;
    NSArray<NSString*>* extensions = force ? nil : formatProbeSavedExtensions(saved, appVersion, &routed);
    if (extensions == nil) {
        extensions = formatProbeDetect(&routed);
        NSMutableDictionary<NSString*, id>* object = [saved isKindOfClass:NSDictionary.class]
            ? [(NSDictionary*)saved mutableCopy] : [NSMutableDictionary dictionary];
        [object addEntriesFromDictionary:formatProbeCapabilities(extensions, routed, appVersion)];
        [defaults setObject:object forKey:kFormatCapabilitiesKey];
    }
    if (ffmpegRouted != nullptr) *ffmpegRouted = routed;
    return extensions;
}
